---
name: verify-change
description: >-
  Antigravity's own independent test of a change Claude Code just made: git-based scope check,
  reading the diff for cheats, re-running the VERIFY commands, running the test_plan (CLI, HTTP,
  browser), then a PASS / FAIL / UNVERIFIED verdict with evidence, where a FAIL becomes the next
  FIX note. Use after every claude-task build run, and before telling the user a change works.
---

# verify-change: trust only what you ran yourself

Use: `/verify-change` (re-test the last Claude change), or `/verify-change <what to check>`. It also runs by itself after every claude-build run.

Input: the JSON line `claude-task` printed, and the spec. Claude's own `verify` results are a
hint, never evidence. You do not edit code here either: problems go back to Claude as a FIX.

## 1. Scope (free, from git)
`files_touched`, `out_of_scope` and `scope_ok` in the result come from git, not from Claude.
- `out_of_scope` not empty: read `git diff -- <those files>`. Unjustified: FAIL with
  `FIX: revert your changes to <files>; edit only SCOPE`. Justified: accept it and note it.
- `artifacts`: new untracked build/test outputs from running VERIFY (caches, coverage, compiled
  files). Not a scope problem; if they show up in `git status`, propose a `.gitignore` line.
- `files_changed` (Claude's list) missing something in `files_touched`: note it.
- Whole working tree against the spec at any time: `claude-task scope <spec>` (exit 3 = files
  outside SCOPE).

## 2. Read the diff
`git diff -- <files_touched>` (and new files whole). FAIL on any of these:
- a test skipped, deleted or weakened (`.skip`, `xit`, `@pytest.mark.skip`, `t.Skip`, loosened
  assertions, expected values changed to match the bug);
- special cases for test inputs, hard-coded results, swallowed errors (`catch {}` / bare
  `except: pass`) that hide the failure;
- debug output, commented-out code, `TODO` in place of the asked change;
- secrets, tokens, real customer data;
- unrelated edits (reformatting, renames) outside what the spec asked.

## 3. Re-run VERIFY yourself
Run every VERIFY command from the spec, in order, from the repository root. Record the command,
its exit code and the 1-5 lines that matter (failing test name, assertion, error). If cheap, also
run the project's lint/typecheck on the touched files.

## 4. Run the test_plan
Run every `test_plan` item that can run on this host, and record what you saw:
- CLI or script: run it with the stated input; compare output and exit code.
- HTTP API: start the app with the project's dev command in the background (note its PID or use
  `timeout`), wait for the port, `curl -sS -o .agents/runs/resp.out -w '%{http_code} %{time_total}\n'` the
  endpoint with the stated input, compare status and body, then stop the app.
- UI: `remote-headless-browser` skill first, then `/browser` on the page; take a screenshot of the
  result state.
- Needs a deployed environment: mark it `needs deploy`. Deploy only after the user says yes, then
  use `investigate-deployment` (non-production only).

## 5. Verdict
- **PASS**: scope ok (or accepted), no cheat in the diff, every VERIFY passes, every runnable
  test_plan item passes.
- **FAIL**: write the FIX note from what you saw, and resume the builder session:
  ```sh
  printf 'FIX: <one line: what failed>\nEVIDENCE: <command + 1-5 lines / measured value / screenshot path>\nEXPECTED: <value or behavior>\n' \
    | claude-task auto - --resume <session_id>
  ```
  The same symptom failed twice: add `--escalate`. Three times: stop and report to the user.
  Then run this skill again on the new result.
- **UNVERIFIED**: list exactly which checks you could not run and why (tool not installed,
  needs a deploy, needs a sign-in).

## 6. Report block
```
VERDICT: PASS | FAIL | UNVERIFIED (<n> of <m> checks run)
SCOPE: ok | out of scope: <files> (reverted / accepted because ...)
VERIFY: <cmd> -> pass | fail: <line>   (one line each)
TEST_PLAN: <item> -> pass | fail: <what you saw> | not run: <why>
EVIDENCE: <screenshot / output file paths>
COST: $<sum of cost_usd for this change> (<tiers used>)
```
