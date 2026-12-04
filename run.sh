#!/usr/bin/env bash
# run-pheobe: validate the action's inputs, run `pheobe run`, publish outputs.
#
#   run.sh --validate     check the inputs only (no secrets are read)
#   run.sh                run pheobe and write the outputs
#
# Everything arrives through RUN_PHEOBE_* environment variables set by
# action.yml; nothing is ever passed on an argv. The api key is read by pheobe
# itself from PHEOBE_API_KEY.
set -euo pipefail

TASK="${RUN_PHEOBE_TASK:-}"
TASK_FILE="${RUN_PHEOBE_TASK_FILE:-}"
DONE_WHEN="${RUN_PHEOBE_DONE_WHEN:-}"
PATHS_ALLOW="${RUN_PHEOBE_PATHS_ALLOW:-}"
TTL="${RUN_PHEOBE_TTL:-}"
MAX_ITER="${RUN_PHEOBE_MAX_ITERATIONS:-}"
SANDBOX="${RUN_PHEOBE_SANDBOX:-}"
BRANCH="${RUN_PHEOBE_BRANCH:-}"
BASE_URL="${RUN_PHEOBE_BASE_URL:-}"
MODEL="${RUN_PHEOBE_MODEL:-}"
WORKDIR="${RUN_PHEOBE_WORKING_DIRECTORY:-.}"
FAIL_ON_ERROR="${RUN_PHEOBE_FAIL_ON_ERROR:-true}"
OPEN_PR="${RUN_PHEOBE_OPEN_PR:-false}"
OUT_DIR="${RUN_PHEOBE_OUT_DIR:-${RUNNER_TEMP:-${TMPDIR:-/tmp}}}"
OUTPUT_FILE="${GITHUB_OUTPUT:-/dev/stdout}"

die() {
    echo "::error::run-pheobe: $*" >&2
    exit 2
}

validate() {
    if [ -n "$TASK" ] && [ -n "$TASK_FILE" ]; then
        die "set exactly one of 'task' and 'task-file', not both"
    fi
    if [ -z "$TASK" ] && [ -z "$TASK_FILE" ]; then
        die "set exactly one of 'task' and 'task-file'; got neither"
    fi
    if [ -n "$TASK" ] && [ -z "$DONE_WHEN" ]; then
        die "an inline 'task' needs 'done-when' (a shell command that must exit 0); a run never ends on vibes"
    fi
    if [ -n "$TASK_FILE" ] && [ -n "$DONE_WHEN" ]; then
        die "'done-when' only applies to an inline 'task'; put done_when in the task file"
    fi
    if [ -z "$BASE_URL" ]; then
        die "'base-url' is required: the OpenAI-shaped endpoint pheobe talks to, e.g. https://api.example.com/v1"
    fi
    case "$BASE_URL" in
        http://* | https://*) ;;
        *) die "'base-url' must start with http:// or https://, got '$BASE_URL'" ;;
    esac
    if [ -z "$MODEL" ]; then
        die "'model' is required: the model name the endpoint serves"
    fi
    case "$FAIL_ON_ERROR" in true | false) ;; *) die "'fail-on-error' must be true or false" ;; esac
    case "$OPEN_PR" in true | false) ;; *) die "'open-pr' must be true or false" ;; esac
    if [ "$OPEN_PR" = "true" ] && [ -z "${GH_TOKEN:-}" ]; then
        die "open-pr needs a token: set 'github-token' (contents + pull-requests write)"
    fi
    case "$SANDBOX" in "" | strict | moderate | free) ;; *) die "'sandbox' must be strict, moderate or free" ;; esac
    if [ -n "$MAX_ITER" ] && ! [[ "$MAX_ITER" =~ ^[0-9]+$ ]]; then
        die "'max-iterations' must be a whole number"
    fi
    if [ ! -d "$WORKDIR" ]; then
        die "working-directory '$WORKDIR' does not exist"
    fi
    if [ -n "$TASK_FILE" ] && [ ! -f "$WORKDIR/$TASK_FILE" ] && [ ! -f "$TASK_FILE" ]; then
        die "task-file '$TASK_FILE' does not exist"
    fi
}

validate
if [ "${1:-}" = "--validate" ]; then
    exit 0
fi

command -v jq > /dev/null || die "jq is required (it is preinstalled on GitHub-hosted runners)"
command -v pheobe > /dev/null || die "pheobe is not on PATH; the install step did not run"
[ -n "$OUT_DIR" ] && mkdir -p "$OUT_DIR"

cd "$WORKDIR"
REPO_DIR="$(pwd)"

if [ -n "$TASK_FILE" ]; then
    if [ -f "$TASK_FILE" ]; then
        TASK_PATH="$(cd "$(dirname "$TASK_FILE")" && pwd)/$(basename "$TASK_FILE")"
    else
        TASK_PATH="$REPO_DIR/$TASK_FILE"
    fi
else
    TASK_PATH="$OUT_DIR/pheobe-task.json"
    jq -n \
        --arg task "$TASK" \
        --arg run "$DONE_WHEN" \
        --arg repo "$REPO_DIR" \
        --arg paths "$PATHS_ALLOW" \
        --arg ttl "$TTL" \
        --arg iter "$MAX_ITER" \
        --arg sandbox "$SANDBOX" \
        '{
            task: $task,
            done_when: {type: "command", run: $run},
            repo: $repo
        }
        + (if $paths != "" then {paths_allow: ($paths | split("[,\n]"; null) | map(gsub("^\\s+|\\s+$"; "")) | map(select(length > 0)))} else {} end)
        + (if $ttl != "" then {ttl: $ttl} else {} end)
        + (if $iter != "" then {budget: {max_iterations: ($iter | tonumber)}} else {} end)
        + (if $sandbox != "" then {sandbox: $sandbox} else {} end)' > "$TASK_PATH"
fi

REPORT="$OUT_DIR/pheobe-report.json"
RAW="$OUT_DIR/pheobe-report.raw"

# The endpoint contract. PHEOBE_API_KEY is inherited from the step env; it is
# never on a command line and never echoed.
export PHEOBE_BASE_URL="$BASE_URL"
export PHEOBE_MODEL="$MODEL"
export PHEOBE_PROVIDER="openai"
export PHEOBE_MEMORY="${PHEOBE_MEMORY:-none}"

ARGS=(run "$TASK_PATH" --json)
if [ -n "$BRANCH" ]; then
    ARGS+=(--branch "$BRANCH")
fi

# pheobe exits 0 (ok), 1 (ran, ok:false) or 2 (never ran); the report is on
# stdout either way and progress is on stderr.
rc=0
pheobe "${ARGS[@]}" > "$RAW" || rc=$?

if jq -e 'type == "object" and has("ok")' "$RAW" > /dev/null 2>&1; then
    jq . "$RAW" > "$REPORT"
else
    jq -n --argjson rc "$rc" \
        '{ok: false, task: "", blocked: ("pheobe exited " + ($rc | tostring) + " without a JSON report")}' > "$REPORT"
fi
rm -f "$RAW"

OK="$(jq -r '.ok' "$REPORT")"
BRANCH_OUT="$(jq -r '.branch // ""' "$REPORT")"
WORKTREE="$(jq -r '.worktree // ""' "$REPORT")"
if [ -n "$WORKTREE" ]; then
    WORKTREE="$(realpath -m "$WORKTREE")"
fi
if [ "$OK" = "true" ]; then
    STATUS="success"
elif [ -n "$WORKTREE" ]; then
    # it got as far as a worktree: the work was done but a gate said no
    STATUS="failed"
else
    # intake or provisioning stopped it (pheobe exit 2): see .blocked
    STATUS="blocked"
fi

PR_URL=""
if [ "$OPEN_PR" = "true" ] && [ "$OK" = "true" ]; then
    command -v gh > /dev/null || die "open-pr needs the gh CLI (preinstalled on GitHub-hosted runners)"
    [ -n "${GH_TOKEN:-}" ] || die "open-pr needs a token: set 'github-token' (contents + pull-requests write)"
    case "$BRANCH_OUT" in "" | main | master | dev) die "refusing to open a PR from branch '$BRANCH_OUT'" ;; esac
    git -C "$WORKTREE" push -u origin "$BRANCH_OUT" >&2
    TITLE="$(jq -r '.summary // .task' "$REPORT" | head -n 1 | cut -c 1-72)"
    jq -r '"Opened by pheobe.\n\n" + (.summary // "") + "\n\n**Checked:** `" + (.tests.ran // "n/a") + "` passed: " + ((.tests.passed // false) | tostring) + "\n\n" + (if (.doubts // []) | length > 0 then "**Doubts**\n" + ((.doubts // []) | map("- " + .) | join("\n")) else "" end)' "$REPORT" > "$OUT_DIR/pheobe-pr-body.md"
    PR_URL="$(cd "$REPO_DIR" && gh pr create --head "$BRANCH_OUT" --title "pheobe: $TITLE" --body-file "$OUT_DIR/pheobe-pr-body.md")"
    echo "run-pheobe: opened $PR_URL" >&2
fi

{
    echo "report=$REPORT"
    echo "ok=$OK"
    echo "status=$STATUS"
    echo "branch=$BRANCH_OUT"
    echo "worktree=$WORKTREE"
    echo "pr-url=$PR_URL"
} >> "$OUTPUT_FILE"

echo "run-pheobe: status=$STATUS branch=${BRANCH_OUT:-none} report=$REPORT (pheobe exit $rc)" >&2
if [ "$OK" != "true" ] && [ "$FAIL_ON_ERROR" = "true" ]; then
    echo "::error::run-pheobe: pheobe reported $STATUS; see the report (set fail-on-error: false to keep going)" >&2
    exit 1
fi
exit 0
