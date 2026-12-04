#!/usr/bin/env bash
# Run the action's scripts end to end without GitHub:
#
#   tests/local.sh <path-to-pheobe-binary> [version]
#
# Packs the binary into pheobe-<version>-x86_64-unknown-linux-gnu.tar.gz (binary
# at the archive root) with a SHA256SUMS, serves them from a local HTTP server
# laid out like a GitHub release, and drives install.sh and run.sh against the
# stub endpoint. Needs python3, jq and git.
set -euo pipefail

BIN="${1:?usage: local.sh <pheobe-binary> [version]}"
VERSION="${2:-1.2.2}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/.." && pwd)"
TARGET="x86_64-unknown-linux-gnu"
NAME="pheobe-$VERSION-$TARGET"

T="$(mktemp -d)"
pids=()
cleanup() {
    for p in "${pids[@]}"; do kill "$p" 2> /dev/null || true; done
    rm -rf "$T"
}
trap cleanup EXIT

pass=0
check() { # description, command...
    local what="$1"
    shift
    if "$@"; then
        echo "ok   - $what"
        pass=$((pass + 1))
    else
        echo "FAIL - $what" >&2
        exit 1
    fi
}
refuses() { # description, command...  (must exit non-zero)
    local what="$1"
    shift
    if "$@" > "$T/refuse.out" 2>&1; then
        echo "FAIL - $what (it succeeded)" >&2
        exit 1
    fi
    echo "ok   - $what: $(grep -h 'run-pheobe' "$T/refuse.out" | tail -n 1)"
    pass=$((pass + 1))
}

# 1. a release in the contract layout, served over http
rel="$T/site/v$VERSION"
mkdir -p "$rel" "$T/pack"
cp "$BIN" "$T/pack/pheobe"
cp "$root/LICENSE-MIT" "$root/LICENSE-APACHE" "$T/pack/"
tar -czf "$rel/$NAME.tar.gz" -C "$T/pack" pheobe LICENSE-MIT LICENSE-APACHE
(cd "$rel" && sha256sum "$NAME.tar.gz" > SHA256SUMS)
GOOD="$(cut -d' ' -f1 "$rel/SHA256SUMS")"
python3 -u -m http.server 0 --bind 127.0.0.1 --directory "$T/site" > "$T/http.out" 2>&1 &
pids+=($!)
for _ in $(seq 1 50); do
    grep -q 'port' "$T/http.out" && break
    sleep 0.1
done
PORT="$(grep -o 'port [0-9]*' "$T/http.out" | head -n 1 | cut -d' ' -f2)"
export PHEOBE_RELEASE_BASE="http://127.0.0.1:$PORT"

# 2. install: good pin, bad pin, wrong checksum list, bad version, cache
inst="$T/tools"
b="$("$root/install.sh" "$VERSION" "$inst" "$GOOD" | tail -n 1)"
check "install with the right sha256 pin" test -x "$b/pheobe"
check "installed binary runs" "$b/pheobe" --version
b2="$("$root/install.sh" "$VERSION" "$inst" | tail -n 1)"
check "second install is a no-op from the cache" test "$b2" = "$b"
refuses "a bad sha256 pin is refused" "$root/install.sh" "$VERSION" "$T/tools-bad" "$(printf '0%.0s' $(seq 64))"
check "nothing installed after a bad pin" test ! -e "$T/tools-bad/$VERSION/bin/pheobe"
refuses "a malformed sha256 is refused" "$root/install.sh" "$VERSION" "$T/tools-bad2" "abc"
refuses "a malformed version is refused" "$root/install.sh" "1.2" "$T/tools-bad3"
refuses "a version with no release is refused" "$root/install.sh" "9.9.9" "$T/tools-bad4"
cp "$rel/SHA256SUMS" "$T/SUMS.keep"
echo "$(printf '1%.0s' $(seq 64))  $NAME.tar.gz" > "$rel/SHA256SUMS"
refuses "a tarball that disagrees with SHA256SUMS is refused" "$root/install.sh" "$VERSION" "$T/tools-bad5"
cp "$T/SUMS.keep" "$rel/SHA256SUMS"

# 3. the stub endpoint and a fixture repo
export STUB_API_KEY="sk-local-test-key-123456"
URL="$("$here/start-stub.sh" "$T/stub")"
pids+=("$(cat "$T/stub/pid")")
"$here/make-fixture.sh" "$T/fixture"
# a minimal PATH, like a fresh runner: no polydex, buckets or other siblings
export PATH="$b:/usr/bin:/bin"
export RUNNER_TEMP="$T/runner"
mkdir -p "$RUNNER_TEMP"

run() { # env... : run.sh against the stub; GITHUB_OUTPUT collects outputs
    : > "$T/out"
    GITHUB_OUTPUT="$T/out" \
        RUN_PHEOBE_BASE_URL="$URL" RUN_PHEOBE_MODEL=stub-model \
        RUN_PHEOBE_WORKING_DIRECTORY="$T/fixture" RUN_PHEOBE_SANDBOX=free \
        PHEOBE_API_KEY="$STUB_API_KEY" \
        "$@"
}
output() { sed -n "s/^$1=//p" "$T/out" | head -n 1; }

# 4. input refusals (run.sh --validate and the full run)
refuses "no base-url" env -u RUN_PHEOBE_BASE_URL RUN_PHEOBE_TASK=x RUN_PHEOBE_DONE_WHEN=true RUN_PHEOBE_MODEL=m "$root/run.sh" --validate
refuses "both task and task-file" env RUN_PHEOBE_TASK=x RUN_PHEOBE_TASK_FILE=t.json RUN_PHEOBE_DONE_WHEN=true RUN_PHEOBE_BASE_URL=http://h/v1 RUN_PHEOBE_MODEL=m "$root/run.sh" --validate
refuses "neither task nor task-file" env RUN_PHEOBE_BASE_URL=http://h/v1 RUN_PHEOBE_MODEL=m "$root/run.sh" --validate
refuses "inline task without done-when" env RUN_PHEOBE_TASK=x RUN_PHEOBE_BASE_URL=http://h/v1 RUN_PHEOBE_MODEL=m "$root/run.sh" --validate
refuses "base-url without a scheme" env RUN_PHEOBE_TASK=x RUN_PHEOBE_DONE_WHEN=true RUN_PHEOBE_BASE_URL=example.com RUN_PHEOBE_MODEL=m "$root/run.sh" --validate
refuses "missing model" env RUN_PHEOBE_TASK=x RUN_PHEOBE_DONE_WHEN=true RUN_PHEOBE_BASE_URL=http://h/v1 "$root/run.sh" --validate
refuses "task-file that does not exist" env RUN_PHEOBE_TASK_FILE=nope.json RUN_PHEOBE_BASE_URL=http://h/v1 RUN_PHEOBE_MODEL=m "$root/run.sh" --validate

# 5. a successful inline run
run env RUN_PHEOBE_TASK="Create hello.txt" RUN_PHEOBE_DONE_WHEN="test -f hello.txt" \
    RUN_PHEOBE_PATHS_ALLOW="hello.txt" RUN_PHEOBE_MAX_ITERATIONS=5 \
    "$root/run.sh" 2> "$T/run.err"
check "output ok=true" test "$(output ok)" = "true"
check "output status=success" test "$(output status)" = "success"
branch="$(output branch)"
check "output branch is pheobe/..." test "${branch#pheobe/}" != "$branch"
report="$(output report)"
check "report file is JSON with ok:true" jq -e '.ok == true' "$report"
check "report branch matches the output" test "$(jq -r .branch "$report")" = "$branch"
check "the worktree has hello.txt" test "$(cat "$(output worktree)/hello.txt")" = "hello from the stub"
check "the source checkout is untouched" test ! -e "$T/fixture/hello.txt"
check "the stub accepted the key" grep -qx ok "$T/stub/stub.log"
check "no unauthorized request reached the stub" test -z "$(grep unauthorized "$T/stub/stub.log" || true)"
check "the key is nowhere in the report" test -z "$(grep -F "$STUB_API_KEY" "$report" || true)"
check "the key is nowhere in the run log" test -z "$(grep -F "$STUB_API_KEY" "$T/run.err" || true)"

# 6. a task file, with --branch
jq -n --arg repo "$T/fixture" \
    '{task: "Create hello.txt", done_when: {type: "command", run: "test -f hello.txt"}, repo: $repo, sandbox: "free"}' > "$T/task.json"
run env RUN_PHEOBE_TASK_FILE="$T/task.json" RUN_PHEOBE_BRANCH=pheobe/from-file "$root/run.sh" 2> /dev/null
check "task-file run: status success" test "$(output status)" = "success"
check "task-file run: --branch honoured" test "$(output branch)" = "pheobe/from-file"

# 7. gate not met: ok=false; fail-on-error false keeps going, true fails
run env RUN_PHEOBE_TASK="Create hello.txt" RUN_PHEOBE_DONE_WHEN="test -f never.txt" \
    RUN_PHEOBE_FAIL_ON_ERROR=false "$root/run.sh" 2> /dev/null
check "gate not met: ok=false" test "$(output ok)" = "false"
check "gate not met: status=failed" test "$(output status)" = "failed"
check "gate not met: report says ok:false" jq -e '.ok == false' "$(output report)"
check "gate not met: the report names the blocker" jq -e ".blocked == \"done_when failed\"" "$(output report)"
refuses "gate not met with fail-on-error true fails the step" \
    env GITHUB_OUTPUT="$T/out" RUN_PHEOBE_BASE_URL="$URL" RUN_PHEOBE_MODEL=stub-model \
    RUN_PHEOBE_WORKING_DIRECTORY="$T/fixture" RUN_PHEOBE_SANDBOX=free PHEOBE_API_KEY="$STUB_API_KEY" \
    RUN_PHEOBE_TASK="Create hello.txt" RUN_PHEOBE_DONE_WHEN="test -f never.txt" "$root/run.sh"

# 8. a wrong key: the stub answers 401, the run does not succeed
run env PHEOBE_API_KEY=wrong RUN_PHEOBE_TASK="Create hello.txt" RUN_PHEOBE_DONE_WHEN="test -f hello.txt" \
    RUN_PHEOBE_FAIL_ON_ERROR=false "$root/run.sh" 2> /dev/null
check "wrong api key: ok=false" test "$(output ok)" = "false"

# 9. open-pr: push to origin and call gh (a shim stands in for GitHub)
git init -q --bare "$T/origin.git"
git -C "$T/fixture" remote add origin "$T/origin.git"
mkdir -p "$T/shim"
cat > "$T/shim/gh" << 'SHIM'
#!/usr/bin/env bash
echo "$*" >> "$GH_LOG"
echo "https://github.com/example/repo/pull/1"
SHIM
chmod +x "$T/shim/gh"
export GH_LOG="$T/gh.log"
refuses "open-pr without a token is refused" \
    env PATH="$T/shim:$PATH" GITHUB_OUTPUT="$T/out" RUN_PHEOBE_BASE_URL="$URL" RUN_PHEOBE_MODEL=stub-model \
    RUN_PHEOBE_WORKING_DIRECTORY="$T/fixture" RUN_PHEOBE_SANDBOX=free PHEOBE_API_KEY="$STUB_API_KEY" \
    RUN_PHEOBE_TASK="Create hello.txt" RUN_PHEOBE_DONE_WHEN="test -f hello.txt" RUN_PHEOBE_OPEN_PR=true "$root/run.sh"
run env PATH="$T/shim:$PATH" GH_TOKEN=fake RUN_PHEOBE_BRANCH=pheobe/pr-test RUN_PHEOBE_OPEN_PR=true \
    RUN_PHEOBE_TASK="Create hello.txt" RUN_PHEOBE_DONE_WHEN="test -f hello.txt" "$root/run.sh" 2> /dev/null
check "open-pr: pr-url output" test "$(output pr-url)" = "https://github.com/example/repo/pull/1"
check "open-pr: the branch reached origin" git -C "$T/origin.git" rev-parse --verify -q refs/heads/pheobe/pr-test
check "open-pr: gh pr create got the branch" grep -q -- '--head pheobe/pr-test' "$GH_LOG"
run env PATH="$T/shim:$PATH" GH_TOKEN=fake RUN_PHEOBE_OPEN_PR=true RUN_PHEOBE_FAIL_ON_ERROR=false \
    RUN_PHEOBE_TASK="Create hello.txt" RUN_PHEOBE_DONE_WHEN="test -f never.txt" "$root/run.sh" 2> /dev/null
check "open-pr: a failed run opens no PR" test -z "$(output pr-url)"

echo "all $pass checks passed"
