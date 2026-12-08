---
name: claude-ask
description: >-
  Asks Claude Code a read-only question about the current codebase (where is X, how does Y work,
  what calls Z, why does this error happen, what would a change break) on the cheapest model and
  gets a short answer with file:line references. Use instead of reading many files yourself,
  before writing a claude-build spec, or to locate a bug. Never edits anything.
---

# claude-ask: cheap, read-only answers about the code

Use: `/claude-ask <question about the code>`, e.g. `/claude-ask where is the login rate limit applied?`. The text after the command is the question: pass it to `claude-task ask`. If it starts with "deep", use `--deep`. A follow-up question in the same chat resumes the same Claude session (`--resume`).

Reading a codebase file by file fills your context and costs turns. Claude reads it for you on
Haiku (the cheapest tier) and returns only the answer and where it found it.

## When
- Yes: "where is the rate limit applied?", "what calls `chargeCard`?", "how does a request get
  from the API to the worker?", "which tests cover `parseInvoice`?", "where could this stack
  trace come from?", "what breaks if `User.email` becomes optional?".
- No: what one `grep` answers (do that yourself); anything that needs a change (that is
  `claude-build`); questions about running systems (logs, metrics: `investigate-deployment`).

## Run (inside the project's git repository)
Right before calling `claude-task`, tell the user which model is running (Haiku, or Sonnet with `--deep`).
```sh
claude-task ask "where is the login rate limit applied, and what are its limits?"
claude-task ask --deep "trace a chat message from the HTTP handler to the database write"
printf '%s\n' "<question with a pasted 1-5 line stack trace>" | claude-task ask -
```
Output, one JSON line: `{status, answer, references:[{path,line,note}], confidence, tier,
session_id, model, cost_usd, spent_today_usd}`.
- Default: Haiku, low effort, $0.30 cap. `--deep`: Sonnet at medium effort, for flows that cross
  many files or need judgment.
- Follow-up on the same code: `claude-task ask "<next question>" --resume <session_id>` (Claude
  keeps what it already read, so it is cheaper than a new question).
- Exit 0 answered | 1 error | 2 bad usage | 4 STOP (usage limit or daily budget: tell the user).

## Use the answer
- Check one or two `references` yourself before building on them, especially when `confidence`
  is not `high`. `low` means "not found": do not turn it into a fact.
- Put the facts (file:line, symbols) into the next spec's CONTEXT, not the whole answer.
- Facts the next session will need again (test commands, where things are) belong in the
  project's `AGENTS.md`: propose adding them.

Claude runs here with Read, Glob, Grep and read-only git only: no edits, no builds, no network.
