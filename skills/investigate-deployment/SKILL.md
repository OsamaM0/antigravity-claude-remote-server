---
name: investigate-deployment
description: >-
  Investigates and tests an issue in a deployed environment (staging, preview, production
  read-only) on any hosting: identifies the exact version running, reproduces with the smallest
  test, correlates logs, measures, hands a code cause to Claude, and returns an evidence pack.
  Use when the user reports a bug, slowness, crash or wrong behavior in a running app, or asks to
  verify a fix after a deploy. Input: the issue and the expected behavior.
---

# investigate-deployment <ISSUE / EXPECTED BEHAVIOR>

Use: `/investigate-deployment <the issue and the expected behavior>`, e.g. `/investigate-deployment checkout on staging takes 8 s, it took under 1 s last week`.

Production is read-only: read its logs and metrics, never send test traffic, restart, scale,
exec into, change settings or write data there. Ask the user before: redeploying, pushing to a
deploy branch, changing any setting or environment variable, bulk or load tests, anything in
production. If a sign-in appears, stop and ask the user to take over that step
(`remote-headless-browser` skill, "user takeover"). Never print secrets into chat or evidence.

How to read the version, logs and metrics on Docker, Kubernetes, systemd, a PaaS dashboard or
CI: [references/platforms.md](./references/platforms.md). Use the hosting's MCP tools if they
are in your tool list; otherwise its CLI (read-only commands) or the signed-in dashboard in the
browser. Write what you learn into the project's `AGENTS.md` (ask first) so the next
investigation starts from facts.

## 0. Map (once per project; verify live, config drifts)
From the project's `AGENTS.md`, CI/CD workflows and deploy config (Dockerfile, compose file,
manifests, Procfile), list: each component (API, worker, frontend, ...), where it runs per
environment (service/app/container name), which branch or tag deploys where, memory/CPU limits,
and the request path between components. Note anything that scales to zero: the first request
after idle includes a cold start, which you record separately.

## 1. Identify what is deployed
For the component in question record: the version serving traffic (release / revision /
deployment id / image tag), deploy time, the commit SHA it was built from, memory/CPU limit,
instance count. Compare the SHA with the head of the deploy branch
(`git fetch && git log -1 origin/<branch>`). A fix that is not deployed yet is the most common
"it still fails".

## 2. Reproduce (smallest test that answers the question)
Use the real non-production app or API: one request or one job. Write down the exact UTC start
and end time of every test action: they are your log filter. Reuse the exact same input for every
before/after run (same document, same question, same account). For UI, use the browser
(`remote-headless-browser`) and take screenshots of each state.

## 3. Correlate logs and measure
Filter the logs to the component, version and your time window; narrow by path, job id, request
id or trace id; follow the request across components. Measure, never estimate:
- Latency: request start -> first byte/visible output (time to first token for streams) and ->
  completion. Report both in ms, separately.
- Jobs: enqueue -> claim -> each retry (with reason) -> final status, with timestamps.
- Memory/CPU: value for the version and window, and the limit it is measured against.
- Production (only if needed for comparison): logs and metrics for the same kind of window,
  read-only.
Long log searches or "where in the code does this log line come from?": `claude-ask` with the
1-5 relevant lines.

## 4. If the cause is in code
Write a `claude-build` spec with the evidence (file:line, 1-5 log lines, measured values) and run
it with `claude-task auto`. Then `verify-change` locally, ask the user before pushing or
deploying, and repeat steps 1-3 with the same workload for the after measurement.

## 5. Evidence pack
Save screenshots and notes to `.agents/evidence/<YYYY-MM-DD>-<slug>/` in the project (or where
the user wants them; out of git unless asked). Reply with only this:

```
OUTCOME: <reproduced | not reproduced | fixed | not fixed> - <one sentence>
ENV: <environment> | <component> | version <release/revision/tag> | commit <sha> (branch head: <sha>, match yes/no) | limit <mem>/<cpu>
DATE: <YYYY-MM-DD>, test window <hh:mm:ss>-<hh:mm:ss> UTC
MEASURED:
- <metric>: <value + unit> (n=<runs>) [before -> after if a fix]
EVIDENCE:
- <screenshot path> - <what it shows>
- <direct link or command: deployment / log query / metric chart>
LIMITS: <what the evidence does NOT establish: different before/after workloads, cold vs warm,
         missing measurement, n=1, etc.>
NEXT: <one recommended action>
```
Every number must come from the real UI, a dashboard, a log line or test output. If a measurement
is missing or the workloads differ, say so in LIMITS instead of estimating.
