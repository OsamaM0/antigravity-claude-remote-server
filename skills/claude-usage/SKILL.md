---
name: claude-usage
description: >-
  Shows what Claude Code has cost (today, per day, model, tier and project) from claude-task's
  ledger, sets and enforces a daily budget, explains the model prices behind the routing, and
  handles the stop when Claude's usage limit or the budget is reached (exit 4). Use when the user
  asks about Claude cost, spend, limits, budget or which model to use, and before a large job.
---

# claude-usage: spend, limits and the price of each tier

Use: `/claude-usage`, or `/claude-usage <question>`, e.g. `/claude-usage set a daily budget of $10`.

Every `claude-task` call (build, ask, review) is logged to one ledger per user:
`~/.local/state/claude-task/ledger.jsonl` (`CLAUDE_TASK_LEDGER` moves it).

## Read the spend
```sh
claude-task usage              # last 7 days: today, total, per day / model / tier / mode / project
claude-task usage --days 30
claude-task runs 20            # this project's last 20 runs: time, mode, tier, model, status, cost, session id
claude-task doctor             # models per tier, today's spend, the daily budget
```
Every result line also carries `cost_usd` (this call) and `spent_today_usd` (all projects, today).

`cost_usd` is what the Claude CLI reports at API list prices. On a Claude subscription
(Pro/Max) you do not pay it per call, but it is still the best measure of how fast you use up the
plan's usage window, so the budget below works for both.

## Set a budget
In the environment or the project's `.agents/claude-build.env`:
```
CLAUDE_DAILY_BUDGET=10       # USD per day, all projects together
CLAUDE_AUTO_MAX=general      # optional: auto never picks Opus in this project
CLAUDE_BUILD_BUDGET=1.5      # per-call caps per tier (also CLAUDE_QUICK_BUDGET, CLAUDE_GENERAL_BUDGET)
```
- Past 80% of the daily budget, `auto` stops picking `build` (it caps at `general`).
- At 100%, every call stops with `status: "budget_exhausted"`, exit 4.
- Raising the budget is the user's decision, never yours.

## Exit 4: stop
`rate_limited` (Claude's own usage window) or `budget_exhausted`: do not retry, do not switch to
editing the code yourself. Save the state (plan file, last session id), tell the user the
`summary` (it holds the reset time when Claude gives one), and what is left to do.

## Why routing saves money
API list prices per million tokens, input / output (December 2026; the CLI reports the real cost):

| tier | model | price |
|---|---|---|
| quick | Claude Haiku 5.5 | $0.10 / $0.50 |
| general | Claude Sonnet 5.5 | $2 / $10 |
| build | Claude Opus 5.5 | $4 / $20 |

Haiku costs about 1/40 of Opus per token and Sonnet about half, so a one-file edit on Haiku
instead of Opus saves almost all of it. What drives cost is turns: every turn re-reads the context.
To keep it low:
1. Let `auto` route, and escalate (`--escalate`) only after a repeated failure, never "to be safe".
2. Small specs: one outcome, at most 4 steps, facts and paths instead of pasted files.
3. Fix loops resume the same session (`--resume`), sending only FIX / EVIDENCE / EXPECTED.
4. Code questions go to `claude-ask` (Haiku), not to a build run or to your own file-by-file reading.
5. VERIFY commands that run on this host; anything missing is reported as skipped, not retried.
