#!/usr/bin/env bash
# run-pheobe: install a pinned pheobe release.
#
#   install.sh <version> <install-root> [sha256]
#
# Downloads pheobe-<version>-<target>.tar.gz and SHA256SUMS from the
# nixpt/pheobe release v<version>, verifies the tarball against SHA256SUMS (and
# against <sha256> when given) and unpacks the `pheobe` binary to
# <install-root>/<version>/bin. Prints the bin directory on the last line of
# stdout. Re-running with an already-installed version only re-checks the binary.
set -euo pipefail

VERSION="${1:?usage: install.sh <version> <install-root> [sha256]}"
ROOT="${2:?usage: install.sh <version> <install-root> [sha256]}"
PIN_SHA="${3:-}"
REPO="${PHEOBE_RELEASE_REPO:-nixpt/pheobe}"
DEFAULT_BASE="https://github.com/$REPO/releases/download"
BASE="${PHEOBE_RELEASE_BASE:-$DEFAULT_BASE}"

VERSION="${VERSION#v}"
if ! [[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+([-+][0-9A-Za-z.-]+)?$ ]]; then
    echo "run-pheobe: version must look like 1.2.2, got '$VERSION'" >&2
    exit 2
fi
if [ -n "$PIN_SHA" ] && ! [[ "$PIN_SHA" =~ ^[0-9a-fA-F]{64}$ ]]; then
    echo "run-pheobe: sha256 must be 64 hex characters, got '$PIN_SHA'" >&2
    exit 2
fi
PIN_SHA="$(printf '%s' "$PIN_SHA" | tr 'A-F' 'a-f')"

case "$(uname -s)-$(uname -m)" in
    Linux-x86_64) TARGET="x86_64-unknown-linux-gnu" ;;
    *)
        echo "run-pheobe: pheobe $VERSION has no prebuilt binary for $(uname -s)-$(uname -m); releases ship x86_64-unknown-linux-gnu only" >&2
        exit 2
        ;;
esac

NAME="pheobe-$VERSION-$TARGET"
DEST="$ROOT/$VERSION"
BIN="$DEST/bin"

if [ -x "$BIN/pheobe" ]; then
    echo "run-pheobe: pheobe $VERSION already installed in $BIN" >&2
    echo "$BIN"
    exit 0
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

fetch() { # url out
    if [ "$BASE" = "$DEFAULT_BASE" ]; then
        curl --fail --silent --show-error --location --retry 3 --retry-delay 2 \
            --proto '=https' --tlsv1.2 -o "$2" "$1"
    else
        # a caller-chosen mirror (tests, internal artifact store)
        curl --fail --silent --show-error --location --retry 3 --retry-delay 2 \
            -o "$2" "$1"
    fi
}

echo "run-pheobe: downloading $NAME.tar.gz from $BASE/v$VERSION" >&2
if ! fetch "$BASE/v$VERSION/$NAME.tar.gz" "$WORK/$NAME.tar.gz"; then
    echo "run-pheobe: no release asset $NAME.tar.gz for v$VERSION in $REPO" >&2
    exit 1
fi
fetch "$BASE/v$VERSION/SHA256SUMS" "$WORK/SHA256SUMS"

(
    cd "$WORK"
    if ! grep -E "  $NAME\.tar\.gz\$" SHA256SUMS > want.sha256; then
        echo "run-pheobe: SHA256SUMS of v$VERSION has no entry for $NAME.tar.gz" >&2
        exit 1
    fi
    if ! sha256sum --check --status want.sha256; then
        echo "run-pheobe: checksum mismatch for $NAME.tar.gz (SHA256SUMS)" >&2
        exit 1
    fi
)

GOT="$(sha256sum "$WORK/$NAME.tar.gz" | cut -d' ' -f1)"
if [ -n "$PIN_SHA" ] && [ "$GOT" != "$PIN_SHA" ]; then
    echo "run-pheobe: checksum mismatch for $NAME.tar.gz: pinned $PIN_SHA, got $GOT" >&2
    exit 1
fi

mkdir "$WORK/unpack"
tar -xzf "$WORK/$NAME.tar.gz" -C "$WORK/unpack"
# the binary sits at the archive root; tolerate one wrapping directory
FOUND="$(find "$WORK/unpack" -maxdepth 2 -name pheobe -type f | head -n 1)"
if [ -z "$FOUND" ]; then
    echo "run-pheobe: $NAME.tar.gz did not contain a pheobe binary" >&2
    exit 1
fi
mkdir -p "$BIN"
cp "$FOUND" "$BIN/pheobe"
chmod +x "$BIN/pheobe"
for f in "$WORK"/unpack/LICENSE-* "$WORK"/unpack/*/LICENSE-* "$WORK"/unpack/README.md; do
    [ -f "$f" ] && cp "$f" "$DEST/"
done

if ! "$BIN/pheobe" --version > /dev/null; then
    echo "run-pheobe: the pheobe binary from $NAME.tar.gz does not run on this machine" >&2
    rm -rf "$DEST"
    exit 1
fi
echo "run-pheobe: installed pheobe $VERSION ($GOT) to $BIN" >&2
echo "$BIN"
