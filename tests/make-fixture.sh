#!/usr/bin/env bash
# Build a throwaway git repo for the self-test: make-fixture.sh <dir>
set -euo pipefail
dir="${1:?usage: make-fixture.sh <dir>}"
rm -rf "$dir"
mkdir -p "$dir"
git -C "$dir" init -q -b main
git -C "$dir" config user.name tester
git -C "$dir" config user.email tester@example.invalid
echo "seed" > "$dir/README.md"
git -C "$dir" add -A
git -C "$dir" commit -q -m "seed"
