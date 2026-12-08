# antigravity-claude-remote-server

An [Antigravity](https://antigravity.google) plugin that makes Antigravity the orchestrator and
tester and Claude Code the builder, on a remote Linux server (Remote-SSH or the `agy` CLI) or
locally:

- **Antigravity** plans, writes short task specs, routes them to Claude, tests the result itself
  (scope from git, VERIFY commands, test plan, browser), sends fixes back, and reports with
  evidence and cost.
- **Claude Code** writes the code, headless, through one bridge command, `claude-task`, on the
  cheapest model that can do each job: **Haiku** for one-file edits, **Sonnet** for contained
  work, **Opus** for multi-file and risky work, with per-call caps and a daily budget.

It works in any project and any language, on any hosting.

## What you get

| | what it does |
|---|---|
| `rules/AGENTS.md` | Always-on rules: roles, routing, how to talk to Claude cheaply, testing is Antigravity's, safety (production read-only, ask before commit/push/deploy). Your project's own `AGENTS.md` wins where it differs. |
| skill `claude-build` | Spec -> `claude-task auto` (routes to Haiku / Sonnet / Opus) -> one JSON verdict with git-checked scope -> Antigravity tests -> fix loop on the same Claude session, escalating a tier only on repeated failure. |
| skill `orchestrate-feature` | Work bigger than one spec: a plan of small ordered specs, each routed, built and verified in turn, an independent review at the end, one report with the total cost. |
| skill `claude-ask` | Read-only questions about the codebase on Haiku: a short answer with file:line references, so Antigravity does not read the code file by file. |
| skill `verify-change` | Antigravity's own test of Claude's work: scope from git, the diff checked for cheats (skipped tests, hard-coded results), VERIFY re-run, test plan run (CLI, HTTP, browser), PASS / FAIL with the FIX note. |
| skill `claude-review` | A fresh, read-only Claude session reviews the diff (Sonnet, or Opus with `--deep`): blocker / major / minor findings and a verdict. |
| skill `claude-usage` | Spend per day, model, tier and project from the ledger; daily budget; what to do when Claude's usage limit is hit. |
| skill `investigate-deployment` | Reproduce a bug in a deployed environment on any hosting (Docker, Kubernetes, systemd, a PaaS, CI), find the exact version running, correlate logs, measure, return an evidence pack. |
| skill `remote-headless-browser` | Headless Chrome for Antigravity's `/browser` on a server with no screen, plus the "hand the browser to the user for sign-in" flow. |
| `claude-task` | The bridge command (in `~/.local/bin`). |
| `agy-browser` | Start/stop/check the headless browser (in `~/.local/bin`). |

## Install

On the server, as the user Antigravity runs as (no root needed):

```bash
curl -fsSL https://raw.githubusercontent.com/OsamaM0/antigravity-claude-remote-server/main/install.sh | bash
```

That installs the plugin for **every project** of that user (`~/.gemini/config/plugins/`) and the
two commands. Re-run the same line to update.

Only one project, shared with your team through git:

```bash
git clone https://github.com/OsamaM0/antigravity-claude-remote-server
./antigravity-claude-remote-server/install.sh --project /path/to/your/project
# commit /path/to/your/project/.agents/plugins/antigravity-claude-remote-server
```

Remove: `install.sh --uninstall` (or `--uninstall --project DIR`).

### Requirements
- Antigravity (IDE over Remote-SSH, or the `agy` CLI).
- Claude Code CLI, signed in once: `curl -fsSL https://claude.ai/install.sh | bash`, then `claude`.
- `git`, `jq`, `curl`.
- For `/browser` on a headless server: Chrome or Chromium plus Node/`npx`. Installing a browser
  needs root, once: `sudo agy-browser install --user <user>`.

Check the setup any time with `claude-task doctor`.

## How a change flows

```
you: /claude-build add rate limiting to the login endpoint
Antigravity: claude-task ask "where is the login handler and how are requests throttled today?"   (Haiku)
             writes .agents/runs/task-login-rate-limit.md
             claude-task auto .agents/runs/task-login-rate-limit.md      -> routed to build (risky area: auth)
Claude Code: edits only SCOPE, runs VERIFY, returns
             {"status":"done","files_touched":[...],"scope_ok":true,"test_plan":[...],"tier":"build","cost_usd":0.42}
Antigravity: verify-change: git scope, reads the diff, re-runs VERIFY, runs the test plan (curl, browser)
             -> FAIL: claude-task auto - --resume <session_id>  with FIX / EVIDENCE / EXPECTED  (same tier)
             -> same failure twice: --escalate
             claude-task review --deep                                     -> independent review
             -> reports outcome, files, its own test results, review verdict, total cost.
             Never commits or pushes unless you say so.
```

### In Antigravity's chat
Every skill is a slash command: type `/`, pick it, write the request after it.

| you type | for |
|---|---|
| `/claude-build <change>` | one code change, built by Claude, tested by Antigravity |
| `/orchestrate-feature <feature>` | a feature too big for one change |
| `/claude-ask <question>` | a read-only answer about the code (`deep` for Sonnet) |
| `/verify-change` | re-test the last change |
| `/claude-review` | an independent review of your changes (`deep` for Opus) |
| `/investigate-deployment <issue>` | a bug in a running app |
| `/remote-headless-browser <what to test>` | browser tests on a server with no screen |
| `/claude-usage` | spend, limits, daily budget |

Step by step, for each command (what you type, what Antigravity and Claude do, what you get
back): [docs/EXAMPLES.md](docs/EXAMPLES.md).

## `claude-task`

```
claude-task <auto|quick|general|build> <task.md|-> [--resume ID] [--escalate] [--budget USD] [--effort LEVEL]
claude-task ask <question|-> [--deep] [--resume ID]
claude-task review [--base REF] [--spec FILE] [--focus TEXT] [--deep]
claude-task route <task.md>          which tier auto would pick, and why
claude-task scope <task.md>          changed files vs the spec's SCOPE
claude-task runs [N] | usage [--days N] | doctor
claude-task watch [N] [--once]       tail Claude CLI activity live
```

### Watch Claude CLI live

`claude-task` streams the active model and Claude's tool calls live to stderr and to
`~/.local/state/claude-task/live.log` (`CLAUDE_QUIET=1` silences stderr only). Run
`claude-task watch` in a side terminal to watch Claude work in real time, and
`claude --resume <session_id>` to open any session directly in Claude CLI.

| tier | default model | effort | cap per call | auto picks it for |
|---|---|---|---|---|
| `quick` | `claude-haiku-5-5` | low | $0.30 | one step on one file |
| `general` | `claude-sonnet-5-5` | low | $0.50 | everything in between |
| `build` | `claude-opus-5-5` | medium | $1.50 | 3+ steps or files; auth, money, migrations, concurrency, security |

Exit codes: 0 done | 3 partial, blocked, changes requested or edits outside SCOPE | 1 error |
2 bad usage or spec | 4 stop (Claude's usage limit or the daily budget).

Claude runs with only Read/Edit/Write/Glob/Grep and a list of test commands (`ask` and `review`:
read-only tools and read-only git). `git push/commit/checkout/reset/stash`, `gh`, `curl`, `ssh`,
`sudo`, `docker`, `kubectl`, cloud CLIs, database clients and package publishing are denied.
Which files a run changed is read from git before and after the run, not taken from Claude.
Every run's transcript is kept in the project's `.agents/runs/` (excluded from git locally), and
every run's cost in `~/.local/state/claude-task/ledger.jsonl`.

### Per-project settings (optional)

`.agents/claude-build.env` in the project, `KEY=VALUE` lines (read, never executed; the
environment wins):

```
CLAUDE_QUICK_MODEL=claude-haiku-5-5
CLAUDE_GENERAL_MODEL=claude-sonnet-5-5
CLAUDE_BUILD_MODEL=claude-opus-5-5
CLAUDE_BUILD_BUDGET=1.5
CLAUDE_DAILY_BUDGET=10
CLAUDE_AUTO_MAX=general
CLAUDE_EXTRA_TOOLS=Bash(sh scripts/test.sh*) Bash(bundle exec rails test*)
CLAUDE_HOST_NOTE=Integration tests need Postgres, which is not on this host: skip them.
CLAUDE_SCOPE_IGNORE=gen/* *.snap
```

Put the project's facts (test commands, environments, which branch deploys where) in its own
`AGENTS.md`; the skills read them from there.

## Tests

```bash
bash tests/test.sh      # offline: fake Claude CLI, throwaway HOME, no network
```

## License

MIT
