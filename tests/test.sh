#!/usr/bin/env bash
# Offline tests: no network, no real Claude, no browser. Run: bash tests/test.sh
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
TASK="$ROOT/skills/claude-build/scripts/claude-task.sh"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
pass=0; fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass+1)); printf '  ok   %s\n' "$1"; else fail=$((fail+1)); printf '  FAIL %s (expected %s, got %s)\n' "$1" "$3" "$2"; fi; }
has()   { if grep -q -- "$2" "$3"; then pass=$((pass+1)); printf '  ok   %s\n' "$1"; else fail=$((fail+1)); printf '  FAIL %s (no "%s" in %s)\n' "$1" "$2" "$3"; fi; }
hasnt() { if ! grep -q -- "$2" "$3"; then pass=$((pass+1)); printf '  ok   %s\n' "$1"; else fail=$((fail+1)); printf '  FAIL %s ("%s" is in %s)\n' "$1" "$2" "$3"; fi; }

echo "syntax"
for f in "$TASK" "$ROOT/skills/remote-headless-browser/scripts/agy-browser" "$ROOT/install.sh"; do
  bash -n "$f"; check "bash -n $(basename "$f")" $? 0
done
for f in "$ROOT/plugin.json" "$ROOT"/skills/*/scripts/*.json; do
  jq -e . "$f" >/dev/null; check "valid JSON $(basename "$f")" $? 0
done
for s in "$ROOT"/skills/*/SKILL.md; do
  n=$(sed -n 's/^name: //p' "$s" | head -1)
  check "SKILL.md name matches folder ($(basename "$(dirname "$s")"))" "$n" "$(basename "$(dirname "$s")")"
  grep -q '^description:' "$s"; check "SKILL.md has a description ($n)" $? 0
done
for f in "$ROOT"/skills/*/SKILL.md "$ROOT"/skills/*/references/*.md "$ROOT/rules/AGENTS.md" "$ROOT/README.md"; do
  grep -qiE 'coolify|devhub|cloud run|gcloud run' "$f"; check "no platform-specific text in ${f#"$ROOT"/}" $? 1
done

# A fake claude CLI: records its arguments, optionally edits files (FAKE_TOUCH), returns a canned result (FAKE_MODE).
cat > "$T/claude" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$FAKE_ARGS"
for f in ${FAKE_TOUCH:-}; do mkdir -p "$(dirname "$f")"; echo changed >> "$f"; done
case ${FAKE_MODE:-done} in
  done)    echo '{"structured_output":{"status":"done","summary":"ok","files_changed":["a"],"verify":[],"test_plan":[],"blockers":[]},"session_id":"s1","total_cost_usd":0.1,"num_turns":3}' ;;
  limit)   echo '{"is_error":true,"result":"5-hour limit reached, resets 3pm","session_id":"s1"}' ;;
  budget)  echo '{"is_error":true,"subtype":"error_max_budget_usd","session_id":"s1","total_cost_usd":0.3,"num_turns":9}' ;;
  ask)     echo '{"structured_output":{"answer":"in a.ts","references":[{"path":"a.ts","line":3}],"confidence":"high"},"session_id":"s2","total_cost_usd":0.01,"num_turns":2}' ;;
  approve) echo '{"structured_output":{"verdict":"approve","summary":"fine","findings":[]},"session_id":"s3","total_cost_usd":0.05,"num_turns":2}' ;;
  changes) echo '{"structured_output":{"verdict":"changes_requested","summary":"bug","findings":[{"severity":"major","file":"a","line":1,"issue":"x","fix":"y"}]},"session_id":"s3","total_cost_usd":0.05,"num_turns":2}' ;;
  stream)  echo '{"type":"system","subtype":"init","model":"fake-model","session_id":"s9"}'
           echo '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Write","input":{"file_path":"src/new.ts"}},{"type":"tool_use","name":"Bash","input":{"command":"npm test"}},{"type":"tool_use","name":"StructuredOutput","input":{"status":"done"}}]}}'
           echo '{"type":"result","subtype":"success","is_error":false,"structured_output":{"status":"done","summary":"ok","files_changed":[],"verify":[],"test_plan":[],"blockers":[]},"session_id":"s9","total_cost_usd":0.2,"num_turns":4}' ;;
  junk)    echo 'not json'; echo boom >&2; exit 1 ;;
esac
EOF
chmod +x "$T/claude"
export CLAUDE_BIN="$T/claude" FAKE_ARGS="$T/args" CLAUDE_TASK_LEDGER="$T/ledger.jsonl" CLAUDE_TASK_LIVE_LOG="$T/default-live.log"
unset CLAUDE_DAILY_BUDGET CLAUDE_AUTO_MAX CLAUDE_QUICK_MODEL CLAUDE_GENERAL_MODEL CLAUDE_BUILD_MODEL CLAUDE_EXTRA_TOOLS CLAUDE_HOST_NOTE
spec() { printf 'TASK: do it\nSCOPE: a\nCONTEXT:\n- x\nCHANGE:\n1. one\nVERIFY:\n- %s\nDONE_WHEN: tests pass\n' "${1:-git status}"; }
mkspec() {  # mkspec SCOPE TASK STEP...
  local scope=$1 task=$2 i=1; shift 2
  printf 'TASK: %s\nSCOPE: %s\nCONTEXT:\n- x\nCHANGE:\n' "$task" "$scope"
  for s; do printf '%d. %s\n' $i "$s"; i=$((i + 1)); done
  printf 'VERIFY:\n- git status\nDONE_WHEN: tests pass\n'
}
P="$T/proj"; mkdir -p "$P/sub" && git -C "$P" init -q

echo "claude-task build"
(cd "$T" && spec | bash "$TASK" build - >/dev/null 2>&1); check "outside a git repo -> exit 2" $? 2
(cd "$P/sub" && spec | bash "$TASK" nope - >/dev/null 2>&1); check "bad tier -> exit 2" $? 2
(cd "$P" && printf 'TASK: x\n' | bash "$TASK" build - >/dev/null 2>&1); check "spec without SCOPE -> exit 2" $? 2
(cd "$P" && { spec; printf '%s\n' '2. a' '3. b' '4. c' '5. d'; } | bash "$TASK" build - >/dev/null 2>&1); check "5 CHANGE steps -> exit 2" $? 2
(cd "$P" && printf 'FIX: short note\n' | bash "$TASK" build - --resume s1 >/dev/null 2>&1); check "short FIX note on --resume is accepted" $? 0
out=$(cd "$P/sub" && spec | bash "$TASK" build -); rc=$?
check "done -> exit 0 (from a subfolder)" $rc 0
check "result status" "$(jq -r .status <<<"$out")" done
check "result session_id" "$(jq -r .session_id <<<"$out")" s1
check "result has today's spend" "$(jq -r '.spent_today_usd > 0' <<<"$out")" true
has "build uses Opus by default" "claude-opus-5-5" "$T/args"
has "build falls back to Sonnet" "--fallback-model" "$T/args"
has "git push is denied" "Bash(git push\*)" "$T/args"
has "git stash is denied" "Bash(git stash\*)" "$T/args"
ls "$P"/.agents/runs/*-build.json >/dev/null 2>&1; check "transcript saved in .agents/runs" $? 0
grep -qxF '/.agents/runs/' "$P/.git/info/exclude"; check "runs folder excluded from git" $? 0
mkdir -p "$P/specs" && spec > "$P/specs/t.md"
(cd "$P/sub" && bash "$TASK" build ../specs/t.md >/dev/null); check "spec path relative to the current folder" $? 0
(cd "$P" && spec "definitely-not-a-tool-xyz --run" | bash "$TASK" general - >/dev/null); check "general done -> exit 0" $? 0
has "missing VERIFY tool is reported to Claude" "not installed on this host: definitely-not-a-tool-xyz" "$T/args"
has "general uses Sonnet by default" "claude-sonnet-5-5" "$T/args"
(cd "$P" && spec | bash "$TASK" quick - >/dev/null); check "quick done -> exit 0" $? 0
has "quick uses Haiku by default" "claude-haiku-5-5" "$T/args"
has "quick falls back to Sonnet" "claude-sonnet-5-5" "$T/args"
(cd "$P" && spec | FAKE_MODE=limit bash "$TASK" build - >/dev/null); check "usage limit -> exit 4" $? 4
out=$(cd "$P" && spec | FAKE_MODE=budget bash "$TASK" build -); rc=$?
check "per-call budget hit -> exit 3" $rc 3
check "per-call budget hit -> partial" "$(jq -r .status <<<"$out")" partial
out=$(cd "$P" && spec | FAKE_MODE=junk bash "$TASK" build -); rc=$?
check "CLI failure -> exit 1" $rc 1
check "CLI failure is JSON" "$(jq -r .status <<<"$out")" error
out=$(cd "$P" && spec | CLAUDE_BIN="$T/nope" bash "$TASK" build -); rc=$?
check "no claude CLI -> exit 1" $rc 1
check "no claude CLI -> JSON says so" "$(jq -r '.summary|test("not found")' <<<"$out")" true
out=$(cd "$P" && spec | CLAUDE_BIN="" PATH=/usr/bin:/bin HOME="$T/nohome" bash "$TASK" build -); rc=$?
check "claude nowhere on PATH or in HOME -> exit 1 with JSON" "$rc $(jq -r .status <<<"$out")" "1 error"

echo "project settings"
mkdir -p "$P/.agents"
printf '# project settings\nCLAUDE_GENERAL_MODEL="my-model"\nCLAUDE_EXTRA_TOOLS=Bash(sh scripts/t.sh*)\nCLAUDE_HOST_NOTE=no postgres here\nPATH=/evil\n' > "$P/.agents/claude-build.env"
(cd "$P" && spec | bash "$TASK" general - >/dev/null); check "project settings run" $? 0
has "project model is used" "my-model" "$T/args"
has "project extra tool is allowed" "Bash(sh scripts/t.sh\*)" "$T/args"
has "project host note reaches Claude" "no postgres here" "$T/args"
(cd "$P" && spec | CLAUDE_GENERAL_MODEL=env-model bash "$TASK" general - >/dev/null)
has "environment wins over the project file" "env-model" "$T/args"

# A second project with a commit, for routing, scope, ask and review.
Q="$T/q"; mkdir -p "$Q/src" && git -C "$Q" init -q && printf 'a\n' > "$Q/a" && printf 'b\n' > "$Q/b" && printf 'x\n' > "$Q/src/x.ts"
git -C "$Q" add -A && git -C "$Q" -c user.name=t -c user.email=t@t commit -qm init
route() { (cd "$Q" && bash "$TASK" route - | jq -r "$1"); }

echo "routing (auto)"
check "one step on one file -> quick" "$(mkspec a 'fix the typo' one | route .tier)" quick
check "quick is Haiku" "$(mkspec a 'fix the typo' one | route .model)" claude-haiku-5-5
check "two steps on two files -> general" "$(mkspec 'a, b' 'add a field' one two | route .tier)" general
check "three scope entries -> build" "$(mkspec 'a, b, src/x.ts' 'add a field' one | route .tier)" build
check "three steps -> build" "$(mkspec a 'add a field' one two three | route .tier)" build
check "a folder in SCOPE is not quick" "$(mkspec src/ 'fix the typo' one | route .tier)" general
check "risky word -> build" "$(mkspec a 'fix the auth check' one | route .tier)" build
check "the reason names the risk" "$(mkspec a 'fix the auth check' one | route '.reason | test("auth")')" true
check "a TIER line wins" "$(mkspec a 'fix the auth check' one | sed 's/^SCOPE:/TIER: general\nSCOPE:/' | route .tier)" general
check "CLAUDE_AUTO_MAX caps the tier" "$(mkspec a 'fix the auth check' one | CLAUDE_AUTO_MAX=general route .tier)" general
printf '{"day":"%s","cost_usd":0.85}\n' "$(date +%F)" > "$T/tight.jsonl"
check "over 80%% of the daily budget -> no build" "$(mkspec a 'fix the auth check' one | CLAUDE_TASK_LEDGER="$T/tight.jsonl" CLAUDE_DAILY_BUDGET=1 route .tier)" general
out=$(cd "$Q" && mkspec a 'fix the typo' one | bash "$TASK" auto -); rc=$?
check "auto run -> exit 0" $rc 0
check "auto run reports its tier" "$(jq -r .tier <<<"$out")" quick
has "auto run used Haiku" "claude-haiku-5-5" "$T/args"
(cd "$Q" && printf 'FIX: x\n' | bash "$TASK" auto - --resume s1 >/dev/null)
has "resume keeps the session's tier" "claude-haiku-5-5" "$T/args"
out=$(cd "$Q" && printf 'FIX: x\n' | bash "$TASK" auto - --resume s1 --escalate)
check "--escalate moves one tier up" "$(jq -r .tier <<<"$out")" general
has "--escalate uses Sonnet" "claude-sonnet-5-5" "$T/args"
git -C "$Q" checkout -q -- .

echo "scope from git"
out=$(cd "$Q" && mkspec a 'edit a' one | FAKE_TOUCH="a" bash "$TASK" general -); rc=$?
check "in-scope edit -> exit 0" $rc 0
check "files_touched from git" "$(jq -c .files_touched <<<"$out")" '["a"]'
check "scope_ok" "$(jq -r .scope_ok <<<"$out")" true
out=$(cd "$Q" && mkspec a 'edit a' one | FAKE_TOUCH="a other.txt" bash "$TASK" general -); rc=$?
check "edit outside SCOPE -> exit 3" $rc 3
check "out_of_scope lists it" "$(jq -c .out_of_scope <<<"$out")" '["other.txt"]'
out=$(cd "$Q" && mkspec a 'edit a' one | FAKE_TOUCH="a __pycache__/a.cpython-314.pyc node_modules/.cache/x" bash "$TASK" general -); rc=$?
check "new build/test outputs are artifacts, not out of scope" "$rc $(jq -c '.artifacts | sort' <<<"$out")" '0 ["__pycache__/a.cpython-314.pyc","node_modules/.cache/x"]'
out=$(cd "$Q" && mkspec a 'edit a' one | FAKE_TOUCH="gen/api.ts" CLAUDE_SCOPE_IGNORE='gen/* *.snap' bash "$TASK" general -); rc=$?
check "CLAUDE_SCOPE_IGNORE globs are artifacts" "$rc $(jq -c .artifacts <<<"$out")" '0 ["gen/api.ts"]'
mkdir -p "$Q/build" && echo t > "$Q/build/keep.sh" && git -C "$Q" add build/keep.sh && git -C "$Q" -c user.name=t -c user.email=t@t commit -qm keep
out=$(cd "$Q" && mkspec a 'edit a' one | FAKE_TOUCH="build/keep.sh" bash "$TASK" general -); rc=$?
check "an edited tracked file is never an artifact" "$rc $(jq -c .out_of_scope <<<"$out")" '3 ["build/keep.sh"]'
git -C "$Q" checkout -q -- build/keep.sh && rm -rf "$Q/gen"
echo dirty >> "$Q/b"
out=$(cd "$Q" && mkspec a 'edit a' one | FAKE_TOUCH="a" bash "$TASK" general -)
check "files already dirty before the run are not blamed on Claude" "$(jq -c .files_touched <<<"$out")" '["a"]'
out=$(cd "$Q" && printf 'FIX: x\n' | FAKE_TOUCH="src/x.ts" bash "$TASK" auto - --resume s1); rc=$?
check "a resumed run keeps the session's SCOPE" "$rc $(jq -c .out_of_scope <<<"$out")" '3 ["src/x.ts"]'
out=$(cd "$Q" && mkspec 'a, src/' 'x' one | bash "$TASK" scope -); rc=$?
check "scope command -> exit 3 with files outside SCOPE" $rc 3
check "scope command lists them, without artifacts" "$(jq -c '.out_of_scope | sort' <<<"$out")" '["b","other.txt"]'
out=$(cd "$Q" && mkspec 'a, b, other.txt, src/**' 'x' one | bash "$TASK" scope -); rc=$?
check "folders and globs match" "$rc $(jq -r .scope_ok <<<"$out")" "0 true"

echo "live progress"
LL="$T/live.log"
out=$(cd "$Q" && mkspec a 'edit a' one | FAKE_MODE=stream CLAUDE_TASK_LIVE_LOG="$LL" bash "$TASK" general - 2>"$T/stderr"); rc=$?
check "stream: exit 0, one JSON line on stdout" "$rc $(printf '%s\n' "$out" | wc -l | tr -d ' ') $(jq -r .session_id <<<"$out")" "0 1 s9"
check "stream: result fields kept" "$(jq -r '"\(.status) \(.turns) \(.cost_usd)"' <<<"$out")" "done 4 0.2"
has "stream: stderr shows the model" "fake-model" "$T/stderr"
has "stream: stderr shows a Write call" "Write src/new.ts" "$T/stderr"
has "stream: live log shows a Bash call" "Bash npm test" "$LL"
hasnt "stream: StructuredOutput is skipped" "StructuredOutput" "$LL"
has "stream: completion logs the resume command" "claude --resume s9" "$LL"
rm -f "$LL"
out=$(cd "$Q" && mkspec a 'edit a' one | FAKE_MODE=stream CLAUDE_QUIET=1 CLAUDE_TASK_LIVE_LOG="$LL" bash "$TASK" general - 2>"$T/stderr"); rc=$?
check "quiet: stdout JSON, empty stderr" "$rc $(jq -r .status <<<"$out") $(wc -c < "$T/stderr" | tr -d ' ')" "0 done 0"
has "quiet: live log still written" "Write src/new.ts" "$LL"
out=$(CLAUDE_TASK_LIVE_LOG="$LL" bash "$TASK" watch 5 --once); rc=$?
check "watch --once exits 0 with recent lines" "$rc $(grep -c 'claude --resume s9' <<<"$out")" "0 1"

echo "ask (read-only)"
out=$(cd "$Q" && FAKE_MODE=ask bash "$TASK" ask "where is it?"); rc=$?
check "ask -> exit 0" $rc 0
check "ask returns the answer" "$(jq -r .answer <<<"$out")" "in a.ts"
has "ask uses Haiku" "claude-haiku-5-5" "$T/args"
has "ask has only read-only tools" "^Read,Glob,Grep,Bash$" "$T/args"
hasnt "ask cannot edit" "^Edit$" <(sed -n '/--allowedTools/,/--disallowedTools/p' "$T/args")
has "the question reaches Claude" "QUESTION: where is it?" "$T/args"
(cd "$Q" && FAKE_MODE=ask bash "$TASK" ask --deep "how does it flow?" >/dev/null)
has "ask --deep uses Sonnet" "claude-sonnet-5-5" "$T/args"
(cd "$Q" && FAKE_MODE=ask bash "$TASK" ask >/dev/null 2>&1); check "ask without a question -> exit 2" $? 2

echo "review (read-only)"
R="$T/r"; mkdir -p "$R" && git -C "$R" init -q && echo r > "$R/r" && git -C "$R" add -A && git -C "$R" -c user.name=t -c user.email=t@t commit -qm init
rm -f "$T/args"
out=$(cd "$R" && bash "$TASK" review); rc=$?
check "no changes -> approve without calling Claude" "$rc $(jq -r .verdict <<<"$out") $([ -e "$T/args" ] && echo called || echo not-called)" "0 approve not-called"
out=$(cd "$Q" && FAKE_MODE=changes bash "$TASK" review); rc=$?
check "changes requested -> exit 3" $rc 3
check "review status" "$(jq -r .status <<<"$out")" changes_requested
has "review uses Sonnet" "claude-sonnet-5-5" "$T/args"
has "review lists new files" "other.txt" "$T/args"
hasnt "review skips build/test artifacts" "__pycache__" "$T/args"
hasnt "review cannot edit" "^Edit$" <(sed -n '/--allowedTools/,/--disallowedTools/p' "$T/args")
(cd "$Q" && FAKE_MODE=approve bash "$TASK" review --deep >/dev/null); check "approve -> exit 0" $? 0
has "review --deep uses Opus" "claude-opus-5-5" "$T/args"
(cd "$Q" && bash "$TASK" review --base nope-ref >/dev/null 2>&1); check "unknown base -> exit 2" $? 2

echo "ledger, budget, usage"
n=$(cd "$Q" && bash "$TASK" runs 3 | wc -l | tr -d ' '); check "runs N lists N runs" "$n" 3
check "runs show session ids" "$(cd "$Q" && bash "$TASK" runs 1 | jq -r .session_id)" s3
out=$(cd "$Q" && bash "$TASK" usage)
check "usage counts today's spend" "$(jq -r '.today_usd > 0 and .runs > 10' <<<"$out")" true
check "usage groups by model" "$(jq -r '[.by_model[].key] | index("claude-haiku-5-5") != null' <<<"$out")" true
out=$(cd "$Q" && mkspec a 'x' one | CLAUDE_DAILY_BUDGET=0.5 bash "$TASK" auto -); rc=$?
check "daily budget reached -> exit 4" $rc 4
check "daily budget reached -> budget_exhausted" "$(jq -r .status <<<"$out")" budget_exhausted
(cd "$Q" && CLAUDE_DAILY_BUDGET=0.5 FAKE_MODE=ask bash "$TASK" ask "x" >/dev/null); check "the budget stops ask too" $? 4
out=$(cd "$Q" && bash "$TASK" doctor); rc=$?
check "doctor runs" "$rc $(grep -c 'claude CLI' <<<"$out")" "0 1"
out=$(bash "$TASK" --help); check "--help shows the commands" "$? $(grep -c '^  claude-task ask' <<<"$out")" "0 1"

echo "agy-browser (fake browser)"
B="$T/bhome"; mkdir -p "$B/.config/google-chrome/Default"; echo signed-in > "$B/.config/google-chrome/Default/Cookies"
printf '#!/bin/bash\nfor a; do case $a in --user-data-dir=*) d=${a#*=};; esac; done\nprintf "4242\\n/devtools/browser/x\\n" > "$d/DevToolsActivePort"\necho "$@" > "$d/args"\n' > "$T/fakechrome"
chmod +x "$T/fakechrome"
HOME="$B" AGY_BROWSER_BIN="$T/fakechrome" bash "$ROOT/skills/remote-headless-browser/scripts/agy-browser" run >/dev/null 2>&1
[ -L "$B/.config/google-chrome" ]; check "~/.config/google-chrome becomes a link" $? 0
check "the link points at the agy-browser profile" "$(readlink "$B/.config/google-chrome")" "$B/.config/agy-browser"
check "an earlier profile is kept (sign-ins)" "$(cat "$B/.config/agy-browser/Default/Cookies" 2>/dev/null)" signed-in
check "/browser finds DevToolsActivePort" "$(head -1 "$B/.config/google-chrome/DevToolsActivePort" 2>/dev/null)" 4242
has "Chrome gets a non-default profile folder" "--user-data-dir=$B/.config/agy-browser" "$B/.config/agy-browser/args"
has "ephemeral debugging port" "--remote-debugging-port=0" "$B/.config/agy-browser/args"
HOME="$B" AGY_BROWSER_BIN="$T/fakechrome" bash "$ROOT/skills/remote-headless-browser/scripts/agy-browser" run >/dev/null 2>&1
check "running again keeps the link" "$(readlink "$B/.config/google-chrome")" "$B/.config/agy-browser"

echo "install.sh (throwaway HOME, no agy)"
H="$T/home"; mkdir -p "$H"
G="$H/.gemini/config/plugins/antigravity-claude-remote-server"
HOME="$H" PATH="/usr/bin:/bin" bash "$ROOT/install.sh" >/dev/null 2>&1; check "global install" $? 0
[ -f "$G/plugin.json" ]; check "plugin in ~/.gemini/config/plugins" $? 0
[ -f "$G/skills/claude-build/scripts/claude-task.sh" ]; check "skill scripts copied" $? 0
for s in claude-ask claude-review verify-change orchestrate-feature claude-usage; do
  [ -f "$G/skills/$s/SKILL.md" ]; check "skill $s installed" $? 0
done
[ ! -e "$G/skills/coolify-platform" ]; check "no coolify-platform skill" $? 0
[ ! -e "$G/tests" ]; check "tests not copied into the plugin" $? 0
[ -x "$H/.local/bin/claude-task" ] && [ -x "$H/.local/bin/agy-browser" ]; check "commands installed" $? 0
(cd "$P" && spec | HOME="$H" "$H/.local/bin/claude-task" build - >/dev/null); check "claude-task command works" $? 0
HOME="$H" "$H/.local/bin/agy-browser" --help >/dev/null; check "agy-browser command works" $? 0
HOME="$H" PATH="/usr/bin:/bin" bash "$ROOT/install.sh" --project "$P" --no-commands >/dev/null 2>&1; check "project install" $? 0
[ -f "$P/.agents/plugins/antigravity-claude-remote-server/rules/AGENTS.md" ]; check "plugin in project .agents/plugins" $? 0
HOME="$H" PATH="/usr/bin:/bin" bash "$ROOT/install.sh" --uninstall >/dev/null 2>&1
[ ! -e "$G" ] && [ ! -e "$H/.local/bin/claude-task" ]; check "uninstall" $? 0

echo "$pass passed, $fail failed"
[ $fail = 0 ]
