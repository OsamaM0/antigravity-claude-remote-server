---
name: claude-build
description: >-
  Delegates a code change in the current project to Claude Code through the claude CLI, routed to
  the cheapest model that can do it (Haiku for one-file edits, Sonnet for contained work, Opus for
  multi-file or risky work), then has Antigravity test the result and loop fixes on the same
  session. Use for any code edit, new test, bug fix, refactor or feature, in any language.
---

# claude-build: spec -> route -> Claude -> your tests -> fix loop

Use: `/claude-build <the change you want>`, e.g. `/claude-build add rate limiting to the login endpoint`. The text after the command is the request.

You (Antigravity) plan and test. Claude writes the code. Never edit source files yourself
unless the user says so.

The command is `claude-task` (on PATH; otherwise `bash <this skill's folder>/scripts/claude-task.sh`).
Run it from inside the project's git repository. `claude-task doctor` shows what is set up.

## 1. Learn the project once
Before the first spec in a project, find (in this order) its `AGENTS.md`, README, CI workflow
and package manifest, and note: the test command(s), lint/typecheck command(s), which of them run
on THIS host (`command -v <tool>`), and what needs services that are not here (database, GPU,
cloud credentials). If the project has none of this written down, propose adding a short
"Project facts" section to its `AGENTS.md`. A code question you cannot answer with one grep goes
to the `claude-ask` skill (cheap, read-only), not to a build run.

Optional per-project settings in `.agents/claude-build.env` (KEY=VALUE lines, read, never run):
```
CLAUDE_EXTRA_TOOLS=Bash(sh scripts/test.sh*) Bash(bundle exec rails test*)
CLAUDE_HOST_NOTE=Integration tests need Postgres, which is not on this host: skip them.
CLAUDE_DAILY_BUDGET=10
CLAUDE_AUTO_MAX=general
```
Common test runners (npm/pnpm/yarn/bun, pytest, go, cargo, dotnet, maven/gradle, phpunit, rspec,
make test) are already allowed. Anything else VERIFY runs must be added to `CLAUDE_EXTRA_TOOLS`,
or Claude is refused and wastes turns.

## 2. Write the spec
Copy [templates/task.md](./templates/task.md) to `.agents/runs/task-<slug>.md` and fill every line.
- One spec = one outcome, at most 4 numbered CHANGE steps, at most 5000 bytes (bigger is
  rejected with exit 2). Bigger work: the `orchestrate-feature` skill splits it. Cost grows
  with turns, and every turn re-reads the whole context: a 7-step spec on Opus cost ~$3.
- Give paths, symbols, exact error text, at most 5 log lines. Never paste whole files or logs.
- SCOPE lists exactly the files, folders or globs Claude may change. It is enforced from git.
- CHANGE steps must be checkable. DONE_WHEN must be one observable condition.
- VERIFY must be commands that run on THIS host. Missing tools are reported to Claude as skipped.

## 3. Route: let `auto` pick the cheapest tier that can do it
| tier | default model | gets |
|---|---|---|
| `quick` | claude-haiku-5-5, low effort, $0.30 cap | one step on one file: rename, config, copy, typo-level fix, one small function |
| `general` | claude-sonnet-5-5, low effort, $0.50 cap | a contained feature or bug, a new test, two files |
| `build` | claude-opus-5-5, medium effort, $1.50 cap | 3+ steps or files, hard bugs, auth, money, migrations, concurrency, security |

`claude-task auto <spec>` decides from the spec: a `TIER: quick|general|build` line wins;
otherwise risky words go to build, 3+ CHANGE steps or SCOPE entries go to build, one step on one
file goes to quick, the rest to general. `CLAUDE_AUTO_MAX` caps it, and past 80% of
`CLAUDE_DAILY_BUDGET` auto stops picking build. `claude-task route <spec>` shows the choice without
running anything. Override only when you know better: write the tier in the spec's `TIER:` line.
The risky-word rule is cautious: any spec that says "invoice", "auth" or "payment" goes to Opus.
When that word is only incidental (a PDF layout, a button on the invoice page, a login page's
CSS), write `TIER: general`. Logic that decides money, access or data stays on `build`.

## 4. Run
First run `claude-task route <spec>` and tell the user in one short line which model/tier is
running (e.g. `Running claude-sonnet-5-5 (general)...`), then:
```sh
claude-task auto .agents/runs/task-<slug>.md
```
stderr and `claude-task watch` (another terminal) show Claude's live tool calls; the run ends
with `claude --resume <session_id>` to open it in Claude CLI.

Prints one JSON line: `status, summary, files_changed, files_touched, out_of_scope, scope_ok,
artifacts, verify[], test_plan[], blockers[], tier, route_reason, session_id, model, cost_usd,
turns, spent_today_usd`. `files_touched` and `out_of_scope` come from git (the working tree
before vs after the run), not from Claude's own claims. `artifacts` are new untracked build/test
outputs (`__pycache__`, coverage, `dist/`, `node_modules/`, or `CLAUDE_SCOPE_IGNORE` globs): not
counted against SCOPE; if the project should ignore them, propose a `.gitignore` line to the user.

Exit 0 done | 3 partial, blocked, or done with edits outside SCOPE | 1 error | 2 bad spec |
**4 STOP** (Claude's usage limit or the daily budget): do not retry, tell the user what the
`summary` says. Use `--budget` / `--effort` only when a run came back partial because it hit the
per-call cap, never by default. Full transcripts are in `.agents/runs/*.json`; open them only when
debugging.

## 5. Act on the result
- `done`: run the `verify-change` skill. Never report Claude's "pass" as yours.
- `scope_ok: false`: look at `git diff -- <out_of_scope files>`. Unjustified: send a FIX to revert
  them. Justified (a fixture, a generated file): accept it and say so in the report.
- `blocked`: answer the blockers from facts (repo, logs, `claude-ask`), then resume. Ask the user
  only when the answer is a product decision.
- `partial` because of the per-call budget: resume with a larger `--budget`, or split the spec.
- `error` with "claude CLI not found / not signed in": tell the user to run `claude` once in a
  terminal on this server and sign in. Do not edit the code yourself instead.

## 6. Fix loop (same session: Claude keeps its context, you send only the delta)
```sh
printf 'FIX: <what failed>\nEVIDENCE: <assertion / 1-5 log lines / measured value>\nEXPECTED: <value>\n' \
  | claude-task auto - --resume <session_id>
```
`auto` with `--resume` keeps the session's tier and SCOPE. If the same symptom fails twice, add
`--escalate` (quick -> general -> build). Stop after 3 failed loops on one symptom and report to
the user with the evidence.

## 7. Before you report
For multi-file or risky changes, get an independent review: `claude-review` skill. Then report one
short block: outcome, files changed, your own test results, review verdict (if any), total cost
(sum of `cost_usd`; `claude-task runs` lists them), what is still unverified. Never commit, push or
deploy unless the user asks; a yes for one is not a yes for the next.
