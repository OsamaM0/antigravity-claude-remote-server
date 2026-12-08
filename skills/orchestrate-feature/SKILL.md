---
name: orchestrate-feature
description: >-
  Runs a feature or change too big for one Claude spec: Antigravity maps the code (claude-ask),
  writes a plan of ordered one-outcome specs, routes each to the cheapest Claude tier that can
  do it, tests after every step, gets an independent review at the end, and reports with the
  total cost. Use when a request needs more than 4 change steps, spans several areas (data, API,
  UI, tests), or the user asks for a whole feature, epic or migration.
---

# orchestrate-feature: plan -> specs -> build -> verify -> review -> report

Use: `/orchestrate-feature <the feature>`, e.g. `/orchestrate-feature add invoice PDF export and email it when an invoice is paid`. The text after the command is the request.

You are the orchestrator: you hold the plan and the tests, Claude builds one small step at a
time. Small specs are what keep Claude cheap and correct: one 7-step spec costs more and fails
more than three 2-step ones.

## 1. Understand
- Project facts from `AGENTS.md` (claude-build step 1).
- Map the area with `claude-ask` (`--deep` for flows that cross many files), not by reading
  every file yourself: where the change goes, what calls it, which tests cover it.
- Unclear product behavior (what should happen when ...?) is the user's call: ask before
  planning, all questions at once.

## 2. Plan
Record the start: `git rev-parse HEAD` and whether the tree was clean (`git status --short`).
Write `.agents/runs/plan-<slug>.md`:
```
GOAL: <one sentence, user-visible>
DONE_WHEN: <observable end state>
BASE: <start commit sha>
| # | outcome (one per spec) | SCOPE | depends on | tier | status | session | cost |
|---|---|---|---|---|---|---|---|
| 1 | <e.g. add the invoices.due_at column + migration> | db/migrations/, src/models/invoice.ts | - | auto | todo | | |
```
- One row = one spec = one outcome with at most 4 CHANGE steps and its own VERIFY.
- Order: data and models -> core logic -> API -> UI -> docs. Each step leaves the project
  building and its tests green; tests go in the same step as the behavior they test.
- Show the plan to the user and wait for a yes if it has more than 5 rows, or touches auth,
  payments, data migrations or a public API. Otherwise start.

## 3. Execute, one row at a time
Steps share one working tree, so run them one after the other, never in parallel.
1. Write the spec (claude-build template) with facts from earlier steps in CONTEXT.
2. `claude-task auto .agents/runs/task-<slug>-<n>.md` (TIER: auto unless you know better).
3. `verify-change`. On FAIL: FIX loop on the same session; `--escalate` on a repeated failure.
4. Update the row: status `done` / `failed` / `blocked`, session id, cost.
5. Exit 4 (usage limit or daily budget): stop, save the plan, tell the user where you stopped
   and what is left. Blocked on a product decision: ask the user, then continue.

Lost track (a new conversation, a crash)? The plan file and `claude-task runs` (status, cost and
session id of every run in this project) tell you where you are.

## 4. Review the whole change
```sh
claude-task review --base <BASE sha>          # --deep if any row was risky
```
Send confirmed blocker/major findings back as FIX notes (claude-review skill), then
`verify-change` once more over the full set of VERIFY commands of all rows.

## 5. Report
```
GOAL: <goal> -> done | partly done | stopped (<why>)
STEPS: <n done>/<n total>  (table: outcome, tier, verdict, cost)
TESTS: <your own results across all rows; what is UNVERIFIED and why>
REVIEW: <verdict; open findings>
COST: $<sum> (quick x<n>, general x<n>, build x<n>); today $<spent_today_usd>
NEXT: <one recommended action, e.g. "ready to commit: say yes and I commit with message ...">
```
Never commit, push or deploy without the user's yes.
