# Run pheobe

A GitHub Action that runs [pheobe](https://github.com/nixpt/pheobe), a headless
coding agent, on a scoped task, against **any OpenAI-compatible endpoint**. The
agent works in its own git worktree on a fresh branch, a `done-when` command you
choose decides whether the work counts, and you get one JSON handoff report. The
checkout it starts from is never edited in place.

```yaml
- uses: nixpt/run-pheobe@v1
  with:
    version: "1.3.0"
    task: "Add a --json flag to `foo report` and cover it with a test"
    done-when: "cargo test -p foo report"
    base-url: https://api.example.com/v1
    model: my-model
    api-key: ${{ secrets.MODEL_API_KEY }}
```

The action downloads the pinned pheobe release for `x86_64-unknown-linux-gnu`
(Linux x64 runners), verifies it against the release's `SHA256SUMS` (and against
your own `sha256` pin when you give one), caches it, and runs
`pheobe run <task.json> --json`.

## Usage

### A labelled issue starts a run

Only people who can label issues (triage access and up) can start it, and the
run opens a pull request when the gate passes.

```yaml
name: pheobe
on:
  issues:
    types: [labeled]

permissions:
  contents: write
  pull-requests: write

jobs:
  pheobe:
    if: github.event.label.name == 'pheobe'
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - id: pheobe
        uses: nixpt/run-pheobe@v1
        with:
          version: "1.3.0"
          task: |
            ${{ github.event.issue.title }}

            ${{ github.event.issue.body }}
          done-when: "make test"
          paths-allow: "src/, tests/"
          ttl: 30m
          base-url: ${{ vars.MODEL_BASE_URL }}
          model: ${{ vars.MODEL_NAME }}
          api-key: ${{ secrets.MODEL_API_KEY }}
          open-pr: "true"
          upload-report: "true"
      - run: echo "status=${{ steps.pheobe.outputs.status }} pr=${{ steps.pheobe.outputs.pr-url }}"
```

`done-when` runs in the new worktree, so it should be your normal test or lint
command. The issue text goes in through `with:`, not through a shell, so it
cannot inject commands into the workflow.

### A slash command in an issue comment

```yaml
on:
  issue_comment:
    types: [created]

permissions:
  contents: write
  pull-requests: write

jobs:
  pheobe:
    if: >-
      !github.event.issue.pull_request &&
      startsWith(github.event.comment.body, '/pheobe ') &&
      contains(fromJSON('["OWNER","MEMBER","COLLABORATOR"]'), github.event.comment.author_association)
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: nixpt/run-pheobe@v1
        with:
          version: "1.3.0"
          task: ${{ github.event.comment.body }}
          done-when: "make test"
          base-url: ${{ vars.MODEL_BASE_URL }}
          model: ${{ vars.MODEL_NAME }}
          api-key: ${{ secrets.MODEL_API_KEY }}
          open-pr: "true"
```

### A task file

For anything beyond a task and a gate (an explicit repo, a budget, a branch
name), keep a pheobe task file in the repository and point at it. Set exactly one
of `task` and `task-file`.

```yaml
- uses: nixpt/run-pheobe@v1
  with:
    version: "1.3.0"
    task-file: .github/pheobe/refactor.json
    branch: pheobe/refactor
    base-url: ${{ vars.MODEL_BASE_URL }}
    model: ${{ vars.MODEL_NAME }}
    api-key: ${{ secrets.MODEL_API_KEY }}
```

```json
{
  "task": "Move the retry logic in src/net.rs behind a small trait",
  "done_when": { "type": "command", "run": "cargo test -p foo", "expect_exit": 0 },
  "paths_allow": ["src/net.rs", "src/retry.rs", "tests/"],
  "ttl": "30m",
  "budget": { "max_iterations": 12 }
}
```

`done_when` is either a `command` or `files_exist`; there is no way to end a run
on opinion. See the pheobe README for the whole task schema.

## Inputs

| input | required | default | meaning |
|---|---|---|---|
| `version` | yes | | pheobe release to install, e.g. `1.3.0`. Pin it. |
| `sha256` | no | | SHA-256 of the release tarball; the download must match it as well as `SHA256SUMS`. |
| `task` | one of | | The task in plain words. Needs `done-when`. |
| `done-when` | with `task` | | Shell command that must exit 0 (becomes `done_when`). |
| `task-file` | one of | | Path of a pheobe task JSON file, relative to `working-directory`. |
| `paths-allow` | no | | With `task`: paths pheobe may touch, comma or newline separated (becomes `paths_allow`). |
| `ttl` | no | | With `task`: deadline such as `20m` (becomes `ttl`). |
| `max-iterations` | no | | With `task`: turn cap (becomes `budget.max_iterations`). |
| `sandbox` | no | pheobe's | With `task`: `strict`, `moderate` or `free` (becomes `sandbox`). |
| `branch` | no | `pheobe/<slug>` | Work branch name (`pheobe run --branch`). |
| `base-url` | yes | | OpenAI-shaped endpoint; pheobe calls `<base-url>/chat/completions` (`PHEOBE_BASE_URL`). |
| `model` | yes | | Model name (`PHEOBE_MODEL`). |
| `api-key` | no | | Endpoint key, from a secret (`PHEOBE_API_KEY`). |
| `working-directory` | no | `.` | The git checkout pheobe works on (the task's `repo`). |
| `open-pr` | no | `false` | On success, push the branch and open a pull request. |
| `github-token` | no | `github.token` | Token for `open-pr`; handed to the run only when `open-pr` is `true`. |
| `fail-on-error` | no | `true` | Fail the step when the report says `ok` is false. |
| `upload-report` | no | `false` | Upload the report as an artifact. |
| `artifact-name` | no | `pheobe-report` | Name of that artifact. |
| `cache` | no | `true` | Cache the unpacked release. |

With `task-file`, the inline-only inputs (`done-when`, `paths-allow`, `ttl`,
`max-iterations`, `sandbox`) are not used; put those in the file. The action
always runs pheobe's built-in loop against your endpoint (`PHEOBE_PROVIDER=openai`).

## Outputs

| output | meaning |
|---|---|
| `report` | Path of the JSON handoff report (always written, even for a failed run). |
| `ok` | `true` or `false`, the report's `ok`. |
| `status` | `success`; `failed` (it worked in a worktree but a gate said no); `blocked` (it never got as far as a worktree). |
| `branch` | The branch pheobe worked on; empty when it never got that far. |
| `worktree` | The worktree directory of that branch on the runner. |
| `pr-url` | The pull request URL when `open-pr` opened one. |
| `version` | The installed pheobe version. |
| `cache-hit` | Whether the release came from the cache. |

The report looks like this (a failed gate sets `ok: false` and `blocked`):

```json
{
  "ok": true,
  "task": "Create hello.txt",
  "branch": "pheobe/create-hello-txt",
  "commits": ["b7234af"],
  "tests": { "ran": "test -f hello.txt", "passed": true },
  "summary": "wrote hello.txt",
  "next_steps": ["review hello.txt"],
  "usage": { "turns": 2 }
}
```

The branch lives in the runner's checkout. Without `open-pr` it is gone when the
job ends, so either set `open-pr`, or push it yourself in a later step
(`git -C "${{ steps.pheobe.outputs.worktree }}" push origin HEAD`).

## Safety

pheobe runs shell commands chosen by a language model, with the permissions of
the job. Treat the task text, the endpoint and the token as attack surface.

- **Trusted triggers only.** Start runs from events that only trusted people can
  cause: a label (triage access and up), a comment gated on
  `author_association` of `OWNER`, `MEMBER` or `COLLABORATOR`, `workflow_dispatch`,
  `push` to your own branches. Do not run on issues, comments or pull requests
  from arbitrary users: their text is a prompt, and a prompt is code here.
- **Never `pull_request_target` with untrusted code.** That trigger gives
  secrets and a write token to a workflow; checking out and running a fork's
  code under it, or feeding its text to an agent, hands your secrets to the fork.
  Run this action on `pull_request` (no secrets for forks) or not at all.
- **Minimal token.** Set `permissions:` on the workflow. A run without
  `open-pr` needs only `contents: read`. With `open-pr` it needs
  `contents: write` and `pull-requests: write`, and nothing else. Use
  `persist-credentials: false` on `actions/checkout` when you do not open PRs,
  so the shell commands pheobe runs cannot read a pushable credential from
  `.git/config`.
- **The API key only through secrets.** Pass `api-key: ${{ secrets.NAME }}`.
  The action masks it, hands it to pheobe through the environment (never on a
  command line) and does not write it to the report. Use a key with a spend
  limit; `ttl` and `max-iterations` bound a run's length.
- **Narrow the blast radius.** Set `paths-allow` so pheobe can only touch what
  the task is about, and leave `sandbox` at its default or `strict` where you can.
  On runners without `bwrap` the `moderate` tier degrades to a plain subprocess
  and says so in the report's `doubts`.
- **A human merges.** pheobe opens a pull request; it never merges one. Review
  the diff like any other contribution.

## Requirements

Linux x64 runners (the pheobe release ships `x86_64-unknown-linux-gnu`), `git`,
`jq` and, for `open-pr`, the `gh` CLI: all preinstalled on GitHub-hosted
`ubuntu-latest`.

## Release contract

`version: X.Y.Z` fetches, from the `nixpt/pheobe` release tagged `vX.Y.Z`:

- `pheobe-X.Y.Z-x86_64-unknown-linux-gnu.tar.gz`, with the `pheobe` binary at the
  archive root;
- `SHA256SUMS`, with a line for that tarball.

## Not covered

- **GitHub Copilot coding agent.** A kit that hands issues to the Copilot coding
  agent (a custom agent or `copilot-instructions` calling pheobe) is parked: it
  needs a paid Copilot plan and has not been built or tested. pheobe itself can
  drive the Copilot CLI as a worker (`PHEOBE_PROVIDER=copilot`), but this action
  deliberately only speaks to an OpenAI-compatible endpoint.
- Other runners (macOS, Windows, arm64): no prebuilt release, so the install
  step refuses them. `cargo install pheobe` works anywhere with a Rust toolchain.

## Testing

`.github/workflows/test.yml` installs the pinned release and drives the action
against `tests/stub_server.py`, a canned OpenAI-shaped endpoint, so no real model
is needed. It covers install, the cache, a successful run (outputs, report,
branch, untouched checkout), a gate that fails, a task file, and the refusal
paths (bad `sha256` pin, malformed version, missing `base-url`, both or neither
of `task` and `task-file`, an inline task without `done-when`), plus `shellcheck`
and `actionlint`.

`tests/local.sh <pheobe-binary>` runs the same scripts without GitHub: it packs
the binary into a release-shaped tarball, serves it locally, and checks install
(good and bad pins), input refusals, a run against the stub, a task file,
`fail-on-error`, and `open-pr` with a `gh` shim.

## License

MIT OR Apache-2.0, at your option: see `LICENSE-MIT` and `LICENSE-APACHE`.
