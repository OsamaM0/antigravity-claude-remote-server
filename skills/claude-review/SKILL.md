---
name: claude-review
description: >-
  Gets an independent, read-only code review of the uncommitted changes (or of a branch against a
  base) from a fresh Claude Code session, with findings ranked blocker / major / minor and a
  verdict. Use after a multi-file or risky change (auth, money, data, concurrency), at the end of
  orchestrate-feature, before asking the user to commit, push or deploy, or when the user asks for
  a review.
---

# claude-review: a second pair of eyes before you report

Use: `/claude-review`, `/claude-review deep`, or `/claude-review <what to focus on>`. "deep" means `--deep`; other text is the `--focus`.

The builder session is biased towards its own work. A new session with no build context reads
the diff cold, which is what catches the bugs.

## Run (inside the project's git repository)
Right before calling `claude-task`, tell the user which model is running (Sonnet, or Opus with `--deep`).
```sh
claude-task review                                   # uncommitted changes vs HEAD (Sonnet)
claude-task review --spec .agents/runs/task-x.md     # also checks TASK, SCOPE and DONT were respected
claude-task review --base main --deep                # whole branch vs main, on Opus (risky changes)
claude-task review --focus "SQL injection in the new search filter"
```
Output, one JSON line: `{status, verdict: approve|changes_requested, summary, findings:[{severity,
file, line, issue, fix}], base, tier, session_id, model, cost_usd, spent_today_usd}`.
Exit 0 approve | 3 changes requested | 1 error | 2 bad usage | 4 STOP (usage limit or daily budget).
No changes against the base: it approves at once without calling Claude.

Pick the depth by risk, not by habit: default (Sonnet, medium effort, $0.50 cap) for normal
changes; `--deep` (Opus, high effort, $1.50 cap) for auth, payments, migrations, concurrency,
security-sensitive input handling, or a big branch.

## Act on the findings
1. Check each blocker and major finding yourself: open the file at the line and confirm the
   scenario. Drop false positives, and say which ones you dropped and why.
2. Send the confirmed ones to the builder session as one FIX note (they share one session, so
   Claude keeps its context):
   ```sh
   printf 'FIX (review): <finding 1: file:line, issue, fix>\nFIX (review): <finding 2>\nEXPECTED: all VERIFY commands pass\n' \
     | claude-task auto - --resume <builder session_id>
   ```
   The builder session's id is in `claude-task runs`. If it is gone, write a new spec for them.
3. Run `verify-change` again on the result. Review again only if the fix was large; at most two
   review rounds, then report what is still open.
4. Minor findings: fix them only if the user wants, otherwise list them in the report.

The reviewer runs with Read, Glob, Grep and read-only git only: it cannot edit, build or run tests.
