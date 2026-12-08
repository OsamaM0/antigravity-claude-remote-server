# Examples: the `/skill` you type, and what happens after

## How to call a skill
In Antigravity's chat, type `/`, pick the skill from the menu (or keep typing its name), then
write your request after it:

```
/claude-build change the default page size of the users list from 20 to 50
```

- The text after the command is the request.
- One command can start a chain: `/claude-build` also runs `verify-change` and, for risky
  changes, `claude-review` by itself. Below, `[skill]` marks a skill that runs inside the flow
  without you typing it.
- Plain words without `/` also work (Antigravity picks the skill from its description). The
  `/` form makes the choice certain.
- If another plugin has a skill with the same name, Antigravity adds a prefix to keep them
  apart. Pick the one from this plugin ("Antigravity + Claude Code") in the `/` menu.

In the flows, `You`, `Antigravity` and `Claude` say who acts. JSON lines are shortened.
The tiers and `route_reason` values are what `claude-task route` prints for those specs.
The costs are typical for that size: the Haiku and Sonnet numbers come from real runs.

## The commands

| you type | what it does | runs inside it | Claude model |
|---|---|---|---|
| `/claude-build <change>` | one code change, tested by Antigravity | claude-ask (if needed), verify-change, claude-review (risky changes) | routed: Haiku / Sonnet / Opus |
| `/orchestrate-feature <feature>` | a feature too big for one change, as a plan of small steps | claude-ask, claude-build, verify-change, claude-review | per step |
| `/claude-ask <question>` | a read-only answer about the code, with file:line | | Haiku (Sonnet if you say "deep") |
| `/verify-change` | re-test the last change Claude made | remote-headless-browser (UI checks) | none |
| `/claude-review` | an independent review of your uncommitted changes | | Sonnet (`/claude-review deep`: Opus) |
| `/investigate-deployment <issue>` | reproduce and measure a bug in a running app | claude-ask, claude-build, verify-change | per step |
| `/remote-headless-browser <what to test>` | start the headless browser and test a page | | none |
| `/claude-usage` | spend per day, model and project; set a budget | | none |

---

## 1. `/claude-build`: a small edit (Haiku, about $0.003)

```
You          /claude-build change the default page size of the users list from 20 to 50

Antigravity  grep DEFAULT_PAGE_SIZE -> src/api/users.ts:14
             writes .agents/runs/task-users-page-size.md:
               TASK: Change the default page size of the users list from 20 to 50.
               TIER: auto
               SCOPE: src/api/users.ts
               CONTEXT:
               - src/api/users.ts:14 const DEFAULT_PAGE_SIZE = 20
               CHANGE:
               1. Set DEFAULT_PAGE_SIZE to 50.
               DONT:
               - do not change MAX_PAGE_SIZE
               VERIFY:
               - npm test -- users
               DONE_WHEN: DEFAULT_PAGE_SIZE is 50 and npm test -- users passes
             $ claude-task auto .agents/runs/task-users-page-size.md

Claude       (Haiku, routed: "one step on one file")
             edits src/api/users.ts, runs npm test -- users
          -> {"status":"done","files_touched":["src/api/users.ts"],"scope_ok":true,
              "verify":[{"cmd":"npm test -- users","result":"pass"}],
              "tier":"quick","route_reason":"one step on one file","cost_usd":0.003}

Antigravity  [verify-change]
             git diff src/api/users.ts      -> one line changed, nothing else
             npm test -- users              -> pass (its own run, not Claude's)

You  <-      VERDICT: PASS. src/api/users.ts: DEFAULT_PAGE_SIZE 20 -> 50. npm test -- users passes.
             COST: $0.003 (quick). Not committed: say so if you want me to commit.
```

## 2. `/claude-build`: a risky feature (Haiku to look, Opus to build, a fresh Opus to review)

```
You          /claude-build add rate limiting to the login endpoint

Antigravity  [claude-ask] first, so it does not read the code file by file:
             $ claude-task ask "where is the login route, and is any rate limiting used in this project?"
Claude       (Haiku, read-only)
          -> {"answer":"POST /login is registered at src/routes/auth.ts:42 with no limiter.
              express-rate-limit is already used for /api/search in src/middleware/rateLimit.ts:8.",
              "confidence":"high","cost_usd":0.003}

Antigravity  how strict to be is your decision, so it asks once:
             "5 failed attempts per IP per 15 minutes, then 429 for the rest of the window: OK?"
You          yes

Antigravity  writes .agents/runs/task-login-rate-limit.md:
               TASK: Limit POST /api/auth/login to 5 failed attempts per IP per 15 minutes, answering 429.
               TIER: auto
               SCOPE: src/middleware/rateLimit.ts, src/routes/auth.ts, tests/auth.rateLimit.test.ts
               CONTEXT:
               - src/routes/auth.ts:42 router.post("/login", loginHandler) has no limiter
               - express-rate-limit is already used in src/middleware/rateLimit.ts for /api/search
               CHANGE:
               1. Add loginLimiter in src/middleware/rateLimit.ts: 15 min window, max 5,
                  skipSuccessfulRequests, 429 JSON {error:"too_many_attempts"} with Retry-After.
               2. Apply it to the /login route only.
               3. Tests: 5 bad logins give 401, the 6th gives 429 with Retry-After;
                  a successful login is not counted.
               DONT:
               - do not change loginHandler or the 200/401 response shapes
               VERIFY:
               - npm test -- auth
               - npx tsc --noEmit
               DONE_WHEN: the new tests pass and all VERIFY commands pass
             $ claude-task auto .agents/runs/task-login-rate-limit.md

Claude       (Opus, routed: "risky area (auth)")
          -> {"status":"done","files_touched":["src/middleware/rateLimit.ts","src/routes/auth.ts",
              "tests/auth.rateLimit.test.ts"],"scope_ok":true,
              "test_plan":["POST /api/auth/login 6 times with a wrong password: 6th answers 429 with Retry-After"],
              "tier":"build","session_id":"7f3c...","cost_usd":0.41}

Antigravity  [verify-change]
             npm test -- auth, npx tsc --noEmit         -> pass
             test_plan: starts the app, curls the endpoint 6 times
             -> 6th answer is 429, but there is NO Retry-After header. FAIL.
             $ printf 'FIX: 429 from /api/auth/login has no Retry-After header\n
                       EVIDENCE: curl -i 6th attempt -> HTTP/1.1 429, no retry-after header\n
                       EXPECTED: Retry-After: <seconds left in the window>\n' \
               | claude-task auto - --resume 7f3c...

Claude       (same Opus session: it keeps its context, gets only the FIX)
          -> {"status":"done","scope_ok":true,"cost_usd":0.12}

Antigravity  [verify-change] again -> tests pass, 6th curl: 429 + Retry-After: 900. PASS.
             [claude-review] auth change, so a second opinion:
             $ claude-task review --spec .agents/runs/task-login-rate-limit.md --deep
Claude       (a fresh Opus session, read-only, never saw the build)
          -> {"verdict":"approve","findings":[{"severity":"minor","file":"src/middleware/rateLimit.ts",
              "line":21,"issue":"behind a proxy every client shares one IP unless trust proxy is set",
              "fix":"document app.set('trust proxy', 1) for production"}],"cost_usd":0.09}

You  <-      VERDICT: PASS (2 rounds). 3 files changed, all inside SCOPE.
             Tests: npm test -- auth pass, tsc pass, curl: 5x 401 then 429 with Retry-After: 900.
             Review: approved; 1 minor: behind a proxy set "trust proxy" or every user shares one IP.
             COST: $0.62 (ask $0.003 + build $0.53 + review $0.09). Not committed.
```

### When the cheap model is not enough: escalation
```
You          /claude-build show the cart total with 2 decimals

Antigravity  $ claude-task auto .agents/runs/task-cart-total.md
Claude       (Sonnet, routed: "2 change steps, 2 scope entries")  -> done
Antigravity  [verify-change] 19.9 shows "19.90", but 0.1+0.2 shows "0.30000000000000004". FAIL
             FIX note -> claude-task auto - --resume <id>             (same tier: Sonnet)
             fails again on the same symptom
             FIX note -> claude-task auto - --resume <id> --escalate  (one tier up: Opus, same session)
Claude       (Opus) formats with Intl.NumberFormat, adds the 0.1+0.2 test -> done
Antigravity  [verify-change] PASS
```
A third failure on the same symptom stops the loop, and Antigravity reports to you with the
evidence.

## 3. `/orchestrate-feature`: a big feature, one small step at a time

```
You          /orchestrate-feature add invoice PDF export, and email the PDF when an invoice is paid

Antigravity  [claude-ask] x2 (Haiku): where invoices are built, how mail is sent today
             writes .agents/runs/plan-invoice-pdf.md:
               | # | outcome                                   | tier                                  |
               | 1 | PDF renderer for an invoice + unit test   | general (TIER line: layout only)      |
               | 2 | GET /invoices/:id/pdf endpoint + test     | build (auto: "risky area (invoices)") |
               | 3 | email the PDF when an invoice turns paid  | build (auto: "risky area (invoice)")  |
               | 4 | "Download PDF" button on the invoice page | general (TIER line: UI only)          |
             auto sends every spec that says "invoice" to Opus. Rows 1 and 4 do not touch
             money or access rules, so Antigravity writes TIER: general in those specs.
             The plan touches invoices, so it shows it to you first.
You          go

Antigravity  for each row: spec -> claude-task auto -> [verify-change] -> fix loop if needed -> row done
             row 4: [remote-headless-browser] clicks the button, screenshot saved
             end: [claude-review] claude-task review --base <start commit> --deep
                  -> 1 major: no retry when the mail server fails
             FIX to the row 3 session -> [verify-change] -> PASS

You  <-      GOAL done. 4/4 steps, all tests run by Antigravity and passing, review approved after 1 fix.
             COST: $2.10 (general x2, build x2, review x1). Ready to commit: say yes.
```
If the daily budget or Claude's usage limit runs out halfway, it stops, saves the plan, and
tells you which rows are left. Next time, `/orchestrate-feature continue the invoice PDF plan`
picks it up from the plan file and `claude-task runs`.

## 4. `/claude-ask`: a question about the code

```
You          /claude-ask deep: trace a chat message from the HTTP handler to the database write

Antigravity  $ claude-task ask --deep "trace a chat message from the HTTP handler to the database write"
Claude       (Sonnet because of "deep", read-only)
          -> {"answer":"POST /api/chat (src/routes/chat.ts:18) validates, then ChatService.send
              (src/services/chat.ts:57) writes messages and updates conversations.updated_at in one
              transaction ...","references":[...6 file:line...],"confidence":"high","cost_usd":0.04}

You  <-      the answer, with the file:line list
```
Without "deep" it runs on Haiku (about $0.003). Nothing is edited. Ask a follow-up in the same
chat and Antigravity resumes the same Claude session (`--resume`), so Claude doesn't read the
same files again.

## 5. `/verify-change`: test the last change again

```
You          /verify-change also check it in the browser on mobile width

Antigravity  reads the last claude-task result (claude-task runs 1) and its spec
             scope from git, the diff, VERIFY commands again
             [remote-headless-browser] page at 390px wide, screenshot
You  <-      VERDICT: PASS | FAIL (with the FIX it sends to Claude) | UNVERIFIED (what it could not run)
```
You rarely need this one: every `/claude-build` runs it by itself. Use it after you changed
something by hand, or to add a check.

## 6. `/claude-review`: before you commit

```
You          /claude-review

Antigravity  $ claude-task review
Claude       (Sonnet, a fresh session, read-only)
          -> {"verdict":"changes_requested","findings":[{"severity":"major","file":"src/api/export.ts",
              "line":51,"issue":"userId comes from the query string, so any user can export another user's data",
              "fix":"take userId from the session, not the query"}],"cost_usd":0.04}

Antigravity  opens export.ts:51 and confirms it
You  <-      1 major finding (confirmed). "Fix it with /claude-build?"
```
Variants: `/claude-review deep` (Opus, for auth, payments, migrations),
`/claude-review focus on SQL injection in the search filter`,
`/claude-review the whole branch against main`. No changes: it approves right away, without
calling Claude.

## 7. `/investigate-deployment`: a bug in a running app

```
You          /investigate-deployment checkout on staging takes about 8 seconds since yesterday's deploy

Antigravity  version running on staging vs the head of its branch: match
             one checkout in the browser, notes the UTC window, reads the logs for that window:
             GET /api/cart/shipping 7.6 s; 40 identical "SELECT * FROM rates" lines per request
             [claude-ask] "where are shipping rates loaded for the cart?" -> src/services/shipping.ts:33
             [claude-build] spec with that evidence -> Sonnet: load the rates once per request
             [verify-change] tests pass; locally 40 queries -> 1
             asks you: "deploy to staging to measure?"
You          yes
Antigravity  deploys, runs the same checkout with the same input

You  <-      OUTCOME: fixed. MEASURED: /api/cart/shipping 7.6 s -> 0.4 s (n=3, warm).
             LIMITS: staging only. NEXT: deploy to production when you are ready.
```
Production stays read-only: logs and metrics only, never test traffic or settings changes.

## 8. `/remote-headless-browser`: a browser test on a server with no screen

```
You          /remote-headless-browser open the login page and check that a wrong password shows an error

Antigravity  agy-browser status || agy-browser start
             /browser -> http://localhost:3000/login, types a wrong password, screenshot
You  <-      the screenshot and what it saw
```
If a real sign-in, captcha or 2FA appears, it stops and gives you the port to open the browser
yourself. It never types your password.

## 9. `/claude-usage`: cost and limits

```
You          /claude-usage how much did Claude cost this week?

Antigravity  $ claude-task usage
          -> {"today_usd":0.67,"total_usd":4.12,"runs":31,
              "by_tier":[{"key":"build","runs":5,"usd":2.71},{"key":"general","runs":12,"usd":1.29},
                         {"key":"quick","runs":14,"usd":0.12}], ...}
You  <-      $4.12 in 7 days, 31 runs. Opus 5 runs = 66% of it; Haiku 14 runs = 3%.
```
```
You          /claude-usage set a daily budget of $10 for this project

Antigravity  adds CLAUDE_DAILY_BUDGET=10 to .agents/claude-build.env (it asks you first)
```
Past $8, `auto` stops picking Opus. At $10, every call answers
`{"status":"budget_exhausted"}` (exit 4): Antigravity stops and tells you, and never raises the
budget by itself. Claude's own usage limit (`rate_limited`) stops it the same way.

---

## What Antigravity always asks you first
Commit, push, deploy, changing environment variables or hosting settings, creating a database,
load tests, raising a budget, anything in production. A yes for one is not a yes for the next.
