TASK: <one imperative sentence: the change, not the problem story>
TIER: auto
SCOPE: <files/dirs/globs Claude may edit, comma-separated, e.g. src/services/chat.ts, tests/chat.test.ts>
CONTEXT:
- <facts only: file:line, symbol names, exact error text, 1-5 relevant log lines, measured values>
- <what is already ruled out>
CHANGE:
1. <exact, checkable step>
2. <...>
DONT:
- <explicit non-goals, e.g. do not change the public API shape / DB schema / env var names>
VERIFY:
- <command that runs on THIS host, e.g. npm test -- chat>
- <command, e.g. python -m pytest -q tests/test_chat.py>
DONE_WHEN: <one observable condition, e.g. new test X passes and all VERIFY commands pass>
