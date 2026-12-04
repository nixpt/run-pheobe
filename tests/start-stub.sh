#!/usr/bin/env bash
# Start the stub endpoint in the background: start-stub.sh <state-dir>
# Writes <state-dir>/port and <state-dir>/stub.log; prints the base URL on stdout.
set -euo pipefail
state="${1:?usage: start-stub.sh <state-dir>}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
mkdir -p "$state"
rm -f "$state/port" "$state/stub.log"
STUB_LOG="$state/stub.log" STUB_API_KEY="${STUB_API_KEY:-}" \
    nohup python3 "$here/stub_server.py" "$state/port" > "$state/stub.out" 2>&1 < /dev/null &
echo $! > "$state/pid"
for _ in $(seq 1 50); do
    [ -s "$state/port" ] && break
    sleep 0.1
done
[ -s "$state/port" ] || { echo "stub did not start" >&2; cat "$state/stub.out" >&2; exit 1; }
echo "http://127.0.0.1:$(cat "$state/port")/v1"
