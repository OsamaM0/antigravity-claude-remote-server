#!/usr/bin/env bash
# claude-task: Antigravity -> Claude Code CLI bridge. One request in, one JSON line out.
#
#   claude-task <auto|quick|general|build> <task.md|-> [--resume ID] [--escalate] [--budget USD] [--effort LEVEL]
#   claude-task ask <question|-> [--deep] [--resume ID]                  read-only question about the code
#   claude-task review [--base REF] [--spec FILE] [--focus TEXT] [--deep] read-only review of the changes
#   claude-task route <task.md|->             which tier auto would pick, and why (no Claude call)
#   claude-task scope <task.md> [--base REF]  changed files vs the spec's SCOPE (no Claude call)
#   claude-task runs [N]                      this project's last N runs (default 10): status, cost, session id
#   claude-task usage [--days N]              spend per day, model, tier, mode and project (default 7 days)
#   claude-task watch [N] [--once]            follow the live log of Claude's progress (last N lines first, default 20)
#   claude-task doctor                        what is installed and configured
#
# Run it from inside the project (any folder of its git repository).
#   tier     model (default)                            effort  $/call  for
#   quick    CLAUDE_QUICK_MODEL   (claude-haiku-5-5)    low     0.30    one step on one file: rename, config, copy, small fix
#   general  CLAUDE_GENERAL_MODEL (claude-sonnet-5-5)   low     0.50    a contained feature or bug, a new test, 2 files
#   build    CLAUDE_BUILD_MODEL   (claude-opus-5-5)     medium  1.50    multi-file features, hard bugs, auth/money/data/concurrency
#   auto     picks one from the spec: its TIER line, risky words, CHANGE steps and SCOPE size
#   ask runs on quick (--deep: general); review runs on general (--deep: build).
#   --resume with auto keeps the session's tier; add --escalate to move it one tier up.
#
# stdout: one compact JSON line. A build run: {status, summary, files_changed, files_touched, out_of_scope, scope_ok,
#   artifacts, verify, test_plan, blockers, tier, route_reason, session_id, model, cost_usd, turns, spent_today_usd}.
#   files_touched and out_of_scope come from git (the working tree before vs after the run), not from Claude;
#   artifacts are new untracked build/test outputs (caches, coverage, compiled files), not counted against SCOPE.
# Exit: 0 done | 3 partial, blocked, changes requested or edits outside SCOPE | 1 error | 2 bad usage or spec
#       4 STOP: Claude's usage limit or the daily budget is reached: do not retry, tell the user
# Transcripts: <project>/.agents/runs/ (kept out of git). Every run is also logged to the ledger,
#   ${XDG_STATE_HOME:-~/.local/state}/claude-task/ledger.jsonl (CLAUDE_TASK_LEDGER to move it).
#
# Settings: the environment, or <project>/.agents/claude-build.env (KEY=VALUE lines, read, never executed; the
# environment wins): CLAUDE_{QUICK,GENERAL,BUILD}_{MODEL,EFFORT,BUDGET}, CLAUDE_DAILY_BUDGET (USD per day, all
# projects together), CLAUDE_AUTO_MAX (highest tier auto may pick), CLAUDE_EXTRA_TOOLS (more allowed tool rules,
# e.g. Bash(sh scripts/test.sh*) Bash(bundle exec rails test*)), CLAUDE_HOST_NOTE (one line of host facts for
# Claude), CLAUDE_SCOPE_IGNORE (space-separated globs of generated files, e.g. gen/* *.snap, reported as artifacts
# instead of out of scope). CLAUDE_ALLOW_BIG=1 lifts the spec size caps (5000 bytes, 4 CHANGE steps).
# Live progress (model, tool calls, result) goes to stderr and to the live log (CLAUDE_TASK_LIVE_LOG, default
# ~/.local/state/claude-task/live.log); CLAUDE_QUIET=1 silences stderr only. stdout is unchanged.
set -euo pipefail

SELF=$(readlink -f "$0")
HERE=$(cd "$(dirname "$SELF")" && pwd)
ORIG_PWD=$PWD
LEDGER=${CLAUDE_TASK_LEDGER:-${XDG_STATE_HOME:-$HOME/.local/state}/claude-task/ledger.jsonl}
LIVE_LOG=${CLAUDE_TASK_LIVE_LOG:-${XDG_STATE_HOME:-$HOME/.local/state}/claude-task/live.log}
TODAY=$(date +%F)
ROOT="" MODE="" TIER="" MODEL="" EFFORT="" BUDGET="" OUT="" RC=0 SCOPE_JSON='[]' R_TIER="" R_REASON=""
TOOLS="" SCHEMA="" CONTRACT="" TMPD="" CLAUDE=""
EXTRA_ARGS=() ALLOWED=() DENIED=()

help_text() { awk 'NR > 1 && /^#/ {sub(/^# ?/, ""); print; next} NR > 1 {exit}' "$SELF"; }
usage() { help_text >&2; exit 2; }
die2() { echo "claude-task: $*" >&2; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "claude-task: jq is required (apt-get install jq)" >&2; exit 1; }

# ---------------------------------------------------------------- project and settings
load_conf() {
  local conf="$ROOT/.agents/claude-build.env" line key val
  [ -f "$conf" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%$'\r'}
    case $line in ''|'#'*) continue ;; esac
    key=${line%%=*}; val=${line#*=}
    case $key in
      CLAUDE_QUICK_MODEL|CLAUDE_GENERAL_MODEL|CLAUDE_BUILD_MODEL|CLAUDE_QUICK_EFFORT|CLAUDE_GENERAL_EFFORT|\
      CLAUDE_BUILD_EFFORT|CLAUDE_QUICK_BUDGET|CLAUDE_GENERAL_BUDGET|CLAUDE_BUILD_BUDGET|CLAUDE_DAILY_BUDGET|\
      CLAUDE_AUTO_MAX|CLAUDE_EXTRA_TOOLS|CLAUDE_HOST_NOTE|CLAUDE_SCOPE_IGNORE|CLAUDE_TASK_LIVE_LOG|CLAUDE_QUIET)
        val=${val#\"}; val=${val%\"}; val=${val#\'}; val=${val%\'}
        [ -n "${!key+x}" ] || export "$key=$val"
        [ "$key" != CLAUDE_TASK_LIVE_LOG ] || LIVE_LOG=$CLAUDE_TASK_LIVE_LOG ;;
    esac
  done < "$conf"
}

live_log() {  # live_log TEXT: a timestamped line to the live log and (unless CLAUDE_QUIET=1) stderr
  local line; line="[$(date +%H:%M:%S)] $*"
  { mkdir -p "$(dirname "$LIVE_LOG")" && printf '%s\n' "$line" >> "$LIVE_LOG"; } 2>/dev/null || true
  [ "${CLAUDE_QUIET:-}" = 1 ] || printf '%s\n' "$line" >&2
}

need_repo() {
  ROOT=$(git rev-parse --show-toplevel 2>/dev/null) || die2 "run it from inside the project's git repository"
  cd "$ROOT"
  load_conf
}

read_input() {  # read_input FILE|- : a spec path is taken relative to where claude-task was started, then to the repo root
  local src=$1 f
  if [ "$src" = - ]; then cat; return; fi
  case $src in /*) f=$src ;; *) f=$ORIG_PWD/$src; [ -f "$f" ] || f=$ROOT/$src ;; esac
  [ -f "$f" ] || die2 "file not found: $src"
  cat "$f"
}

json_lines() { jq -Rsc 'split("\n") | map(select(length > 0))'; }  # stdin lines -> JSON array

# ---------------------------------------------------------------- tiers
tier_model()  { case $1 in quick) echo "${CLAUDE_QUICK_MODEL:-claude-haiku-5-5}" ;; general) echo "${CLAUDE_GENERAL_MODEL:-claude-sonnet-5-5}" ;; build) echo "${CLAUDE_BUILD_MODEL:-claude-opus-5-5}" ;; esac; }
tier_effort() { case $1 in quick) echo "${CLAUDE_QUICK_EFFORT:-low}" ;; general) echo "${CLAUDE_GENERAL_EFFORT:-low}" ;; build) echo "${CLAUDE_BUILD_EFFORT:-medium}" ;; esac; }
tier_budget() { case $1 in quick) echo "${CLAUDE_QUICK_BUDGET:-0.3}" ;; general) echo "${CLAUDE_GENERAL_BUDGET:-0.5}" ;; build) echo "${CLAUDE_BUILD_BUDGET:-1.5}" ;; esac; }
tier_rank()   { case $1 in quick) echo 1 ;; general) echo 2 ;; build) echo 3 ;; *) echo 0 ;; esac; }
tier_up()     { case $1 in quick) echo general ;; *) echo build ;; esac; }

# ---------------------------------------------------------------- ledger and daily budget
ge() { awk -v a="$1" -v b="$2" 'BEGIN { exit !(a + 0 >= b + 0) }'; }

spent_today() {
  [ -f "$LEDGER" ] || { echo 0; return; }
  jq -Rn --arg d "$TODAY" '[inputs | fromjson? | select(.day == $d) | .cost_usd // 0] | add // 0' "$LEDGER" 2>/dev/null || echo 0
}

budget_state() {  # ok | tight (80% of CLAUDE_DAILY_BUDGET used) | over
  local cap=${CLAUDE_DAILY_BUDGET:-} s
  [ -n "$cap" ] || { echo ok; return; }
  s=$(spent_today)
  if ge "$s" "$cap"; then echo over
  elif ge "$s" "$(awk -v c="$cap" 'BEGIN { print c * 0.8 }')"; then echo tight
  else echo ok; fi
}

stop_if_over_budget() {
  [ "$(budget_state)" = over ] || return 0
  jq -cn --arg cap "$CLAUDE_DAILY_BUDGET" --argjson s "$(spent_today)" \
    '{status:"budget_exhausted", summary:("Daily Claude budget reached: $" + ($s * 100 | round / 100 | tostring) + " of $" + $cap + " spent today. Stop and tell the user; raising CLAUDE_DAILY_BUDGET is their call.")}'
  exit 4
}

ledger_add() {  # ledger_add RESULT_JSON
  mkdir -p "$(dirname "$LEDGER")" 2>/dev/null || return 0
  jq -c --arg ts "$(date -u +%FT%TZ)" --arg day "$TODAY" --arg project "$ROOT" --arg mode "$MODE" --arg tier "$TIER" \
        --arg model "$MODEL" --arg transcript "$OUT" --argjson scope "$SCOPE_JSON" \
    '{ts:$ts, day:$day, project:$project, mode:$mode, tier:$tier, model:$model, status:(.status // "error"),
      cost_usd:(.cost_usd // 0), turns:(.turns // null), session_id:(.session_id // null), transcript:$transcript,
      scope:$scope}' <<<"$1" >> "$LEDGER" 2>/dev/null || true
}

session_info() {  # session_info ID -> {tier, scope} of that session, from the ledger
  [ -f "$LEDGER" ] || { echo '{}'; return; }
  jq -Rnc --arg s "$1" '[inputs | fromjson? | select(.session_id == $s)]
    | if length == 0 then {} else {tier: last.tier, scope: ((map(select((.scope // []) | length > 0)) | last | .scope) // [])} end' \
    "$LEDGER" 2>/dev/null || echo '{}'
}

# ---------------------------------------------------------------- specs, routing, scope
scope_list() {  # the SCOPE line's entries (comma or space separated), one per line
  sed -n 's/^SCOPE:[[:space:]]*//p' <<<"$1" | head -1 | tr ', \t' '\n\n\n' | sed 's/^`//; s/`$//; s#^\./##' | { grep -v '^$' || true; }
}

check_spec() {
  local key bytes steps
  for key in TASK: SCOPE: VERIFY: DONE_WHEN:; do
    grep -q "^$key" <<<"$1" || die2 "spec missing '$key' line (see the claude-build template task.md)"
  done
  [ -z "${CLAUDE_ALLOW_BIG:-}" ] || return 0
  bytes=$(printf %s "$1" | wc -c | tr -d ' ')
  steps=$(grep -cE '^[0-9]+\. ' <<<"$1" || true)
  if [ "$bytes" -gt 5000 ] || [ "$steps" -gt 4 ]; then
    die2 "spec too big (${bytes} bytes, ${steps} numbered steps; max 5000 / 4). Split it into one spec per outcome (orchestrate-feature skill), or set CLAUDE_ALLOW_BIG=1."
  fi
}

# Words that mean "a mistake here is expensive": these specs go to the build tier.
RISK_RE='auth[a-z]*|passwords?|secur[a-z]*|(en|de)?crypt[a-z]*|permissions?|payments?|billing|invoices?|refunds?|money|migrations?|concurren[a-z]*|race conditions?|deadlocks?|transactions?|idempoten[a-z]*|data loss'

route_spec() {  # route_spec SPEC -> R_TIER, R_REASON
  local spec=$1 t steps bytes risky n=0 wide=0 e max
  t=$(sed -n 's/^TIER:[[:space:]]*\([a-z]*\).*/\1/p' <<<"$spec" | head -1)
  steps=$(grep -cE '^[0-9]+\. ' <<<"$spec" || true)
  bytes=$(printf %s "$spec" | wc -c | tr -d ' ')
  while IFS= read -r e; do
    [ -n "$e" ] || continue
    n=$((n + 1))
    case $e in */|*'*'*|*'?'*) wide=1 ;; *) [ ! -d "$e" ] || wide=1 ;; esac
  done < <(scope_list "$spec")
  risky=$(awk '/^[A-Z_]+:/ { f = ($0 ~ /^(TASK|CONTEXT|CHANGE):/) } f' <<<"$spec" \
          | { grep -oiwE "$RISK_RE" || true; } | tr '[:upper:]' '[:lower:]' | sort -u | head -3 | paste -sd, -)
  if [[ $t =~ ^(quick|general|build)$ ]]; then R_TIER=$t; R_REASON="the spec says TIER: $t"
  elif [ -n "$risky" ]; then R_TIER=build; R_REASON="risky area ($risky)"
  elif [ "$steps" -ge 3 ] || [ $n -ge 3 ]; then R_TIER=build; R_REASON="$steps change steps, $n scope entries"
  elif [ "$steps" -le 1 ] && [ $n -le 1 ] && [ $wide = 0 ] && [ "$bytes" -le 1500 ]; then R_TIER=quick; R_REASON="one step on one file"
  else R_TIER=general; R_REASON="$steps change steps, $n scope entries"; fi
  max=${CLAUDE_AUTO_MAX:-build}
  if [ "$(tier_rank "$max")" -gt 0 ] && [ "$(tier_rank "$R_TIER")" -gt "$(tier_rank "$max")" ]; then
    R_TIER=$max; R_REASON+="; capped at $max by CLAUDE_AUTO_MAX"
  fi
  if [ "$R_TIER" = build ] && [ "$(budget_state)" = tight ]; then
    R_TIER=general; R_REASON+="; over 80% of today's budget used: capped at general"
  fi
}

in_scope() {  # in_scope FILE ENTRY...: an exact path, a folder (and everything under it), or a glob
  local f=$1 e; shift
  for e; do
    e=${e#./}
    [ "$f" = "$e" ] && return 0
    [[ $f == "${e%/}"/* ]] && return 0
    # shellcheck disable=SC2053  # $e is a glob on purpose
    [[ $e == *[*?[]* && $f == $e ]] && return 0
  done
  return 1
}

snapshot() {  # snapshot FILE: "path<TAB>blob" for every file git sees as modified, deleted or untracked
  git -c core.quotepath=off ls-files -m -d -o --exclude-standard 2>/dev/null | { grep -v '^\.agents/runs/' || true; } | sort -u |
  while IFS= read -r p; do
    if [ -f "$p" ]; then printf '%s\t%s\n' "$p" "$(git hash-object -- "$p" 2>/dev/null || echo '?')"
    else printf '%s\t-\n' "$p"; fi
  done > "$1"
}

touched_files() {  # touched_files BEFORE AFTER: the paths whose state differs between two snapshots
  awk -F'\t' 'FILENAME == ARGV[1] { pre[$1] = $2; next } { post[$1] = $2 }
    END { for (p in post) if (!(p in pre) || pre[p] != post[p]) print p; for (p in pre) if (!(p in post)) print p }' "$1" "$2" | sort
}

# Build and test outputs (caches, coverage, compiled files) that running VERIFY leaves behind when the project's
# .gitignore misses them. Only untracked files count as artifacts: an edited tracked file is always checked.
ARTIFACT_RE='(^|/)(__pycache__|\.pytest_cache|\.mypy_cache|\.ruff_cache|\.tox|\.nox|node_modules|\.next|\.nuxt|\.turbo|\.gradle|\.cache|\.parcel-cache|coverage|htmlcov|target|dist|build|obj)/|\.(pyc|pyo|class|o|tsbuildinfo)$|(^|/)\.coverage(\..*)?$'
artifact_path() {  # artifact_path FILE: a typical build/test output, or a CLAUDE_SCOPE_IGNORE glob
  local g globs=()
  [[ $1 =~ $ARTIFACT_RE ]] && return 0
  read -r -a globs <<<"${CLAUDE_SCOPE_IGNORE:-}"
  # shellcheck disable=SC2053  # $g is a glob on purpose
  for g in ${globs[@]+"${globs[@]}"}; do [[ $1 == $g ]] && return 0; done
  return 1
}

new_files() {  # untracked files outside .agents/, without build/test artifacts
  local f
  git -c core.quotepath=off ls-files -o --exclude-standard | { grep -v '^\.agents/' || true; } |
  while IFS= read -r f; do artifact_path "$f" || printf '%s\n' "$f"; done
}

changed_since() {  # changed_since REF: tracked files changed against REF plus new files, outside .agents/
  { if git rev-parse -q --verify "$1^{commit}" >/dev/null; then git -c core.quotepath=off diff --name-only "$1" --
    else git -c core.quotepath=off ls-files -m -d; fi
    new_files; } | { grep -v '^\.agents/' || true; } | sort -u
}

# ---------------------------------------------------------------- running Claude
find_claude() {
  CLAUDE=${CLAUDE_BIN:-$(command -v claude || true)}
  if [ -z "$CLAUDE" ]; then
    CLAUDE=$( { ls -d "$HOME/.local/bin/claude" \
        "$HOME"/.antigravity-server/extensions/anthropic.claude-code-*/resources/native-binary/claude \
        "$HOME"/.antigravity-ide-server/extensions/anthropic.claude-code-*/resources/native-binary/claude \
        "$HOME"/.vscode-server/extensions/anthropic.claude-code-*/resources/native-binary/claude 2>/dev/null || true; } \
      | sort -V | tail -1)
  fi
  [ -n "$CLAUDE" ] && [ -x "$CLAUDE" ] && return 0
  echo '{"status":"error","summary":"claude CLI not found: install Claude Code (https://claude.com/claude-code) and sign in once with `claude`, or set CLAUDE_BIN"}'
  exit 1
}

prepare_runs() {  # prepare_runs NAME: the transcript folder, kept out of git without touching .gitignore
  local excl
  mkdir -p .agents/runs
  excl=$(git rev-parse --git-path info/exclude 2>/dev/null || true)
  if [ -n "$excl" ] && ! grep -qxF '/.agents/runs/' "$excl" 2>/dev/null; then
    mkdir -p "$(dirname "$excl")" && printf '/.agents/runs/\n' >> "$excl"
  fi
  OUT=".agents/runs/$(date +%Y%m%d-%H%M%S)-$$-$1.json"
}

# Commands Claude may never run, in any mode.
DENY_ALWAYS=("Bash(git push*)" "Bash(git commit*)" "Bash(git checkout*)" "Bash(git switch*)" "Bash(git reset*)"
  "Bash(git rebase*)" "Bash(git merge*)" "Bash(git stash*)" "Bash(git clean*)" "Bash(git restore*)" "Bash(git tag*)"
  "Bash(gh *)" "Bash(curl *)" "Bash(wget *)" "Bash(ssh *)" "Bash(scp *)" "Bash(rsync *)" "Bash(sudo *)" "Bash(rm -rf *)"
  "Bash(docker *)" "Bash(podman *)" "Bash(kubectl *)" "Bash(helm *)" "Bash(terraform *)" "Bash(gcloud *)" "Bash(aws *)"
  "Bash(az *)" "Bash(psql *)" "Bash(mysql *)" "Bash(mongosh *)" "Bash(redis-cli *)" "Bash(npm publish*)"
  "Bash(pnpm publish*)" "Bash(yarn publish*)" "Bash(cargo publish*)" WebFetch WebSearch)
# What a read-only session (ask, review) may use.
READ_ONLY=(Read Glob Grep "Bash(git diff*)" "Bash(git log *)" "Bash(git show *)" "Bash(git status*)" "Bash(git grep *)"
  "Bash(git blame *)" "Bash(git ls-files*)" "Bash(ls *)" "Bash(wc *)")

# Reads Claude's stream-json on stdin. Output: "L<text>" = a progress line, "R<json or raw>" = a result candidate.
STREAM_JQ='
  . as $line | (try fromjson catch null) as $j
  | if ($j | type) != "object" then "R" + $line
    elif $j.type == "system" then (if $j.subtype == "init" then "L● model " + ($j.model // "?") else empty end)
    elif $j.type == "assistant" then
      ($j.message.content // [])[]? | select(.type == "tool_use") | select(.name != "StructuredOutput")
      | (.input // {}) as $i
      | (if .name == "Bash" then (($i.command // "") | split("\n")[0] | .[0:100])
         elif (.name == "Read" or .name == "Edit" or .name == "Write") then ($i.file_path // $i.path // "")
         elif (.name == "Glob" or .name == "Grep") then ($i.pattern // "")
         else "" end) as $t
      | "L  ↳ " + .name + (if $t != "" then " " + $t else "" end)
    elif $j.type == "result" or ($j | has("type") | not) then "R" + ($j | tojson)
    else empty end'

invoke() {  # invoke PROMPT: runs Claude with the globals set by the caller
  local kind line
  live_log "▶ ${MODE^^}  $MODEL (tier: $TIER, effort: $EFFORT, cap: \$$BUDGET) [$(basename "${ROOT:-$PWD}")]${R_REASON:+ - $R_REASON}"
  : >"$OUT"
  set +e
  "$CLAUDE" -p "$1" \
    --model "$MODEL" --effort "$EFFORT" ${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"} \
    --tools "$TOOLS" --strict-mcp-config --disable-slash-commands \
    --setting-sources project \
    --output-format stream-json --verbose \
    --json-schema "$(cat "$HERE/$SCHEMA")" \
    --append-system-prompt-file "$HERE/$CONTRACT" \
    --allowedTools "${ALLOWED[@]}" \
    --disallowedTools "${DENIED[@]}" \
    --max-budget-usd "$BUDGET" \
    2>"$OUT.err" </dev/null \
  | jq -Rr --unbuffered "$STREAM_JQ" \
  | while IFS= read -r line; do
      kind=${line:0:1}; line=${line:1}
      if [ "$kind" = L ]; then live_log "$line"; else printf '%s\n' "$line" >"$OUT"; fi
    done
  RC=${PIPESTATUS[0]}
  set -e
}

finish() {  # finish RESULT_JSON EXIT: log it, add today's spend, print it, exit
  local sum
  ledger_add "$1"
  sum=$(jq -r --arg model "$MODEL" '
    (if (.status == "done" or .status == "approve") then "✓" else "✗" end) + " " + (.status // "error") + "  " + $model
    + "  turns " + ((.turns // "?") | tostring) + "  cost $" + ((.cost_usd // 0) | tostring)
    + (if (.session_id // "") != "" then "  claude --resume " + .session_id else "" end)' <<<"$1" 2>/dev/null || true)
  [ -z "$sum" ] || live_log "$sum"
  jq -c --argjson s "$(spent_today)" '. + {spent_today_usd: ($s * 1000 | round / 1000)}' <<<"$1"
  exit "$2"
}

check_run() {  # stops here when the run produced no result: CLI failure, per-call budget, usage limit
  local r
  if ! jq -e . "$OUT" >/dev/null 2>&1; then
    jq -cn --argjson exit "$RC" --arg stderr "$(tail -c 800 "$OUT.err" 2>/dev/null)" \
      '{status:"error", exit:$exit, summary:"claude CLI failed (signed in? run `claude` once)", stderr:$stderr}'
    exit 1
  fi
  rm -f "$OUT.err"
  if jq -e '(.subtype // "") | test("budget"; "i")' "$OUT" >/dev/null 2>&1; then
    r=$(jq -c --arg b "$BUDGET" --arg tier "$TIER" --arg model "$MODEL" '{status:"partial", tier:$tier, model:$model,
      summary:("Stopped at the per-call budget ($" + $b + ") before finishing. Resume the session with a larger --budget, or split the spec."),
      session_id, cost_usd:(.total_cost_usd // null), turns:(.num_turns // null)}' "$OUT")
    finish "$r" 3
  fi
  if jq -e '.is_error == true and ((.result // "") | test("limit"; "i"))' "$OUT" >/dev/null 2>&1; then
    r=$(jq -c '{status:"rate_limited", summary:.result, session_id, cost_usd:(.total_cost_usd // null)}' "$OUT")
    finish "$r" 4
  fi
}

# ---------------------------------------------------------------- commands
cmd_build() {
  TIER=$1; local task=${2:-} resume="" escalate=0 budget="" effort="" spec info prev missing=() cmd bin host_note v
  [ -n "$task" ] || usage
  shift 2
  while [ $# -gt 0 ]; do
    case $1 in
      --resume) resume=${2:?--resume needs a session id}; shift 2 ;;
      --escalate) escalate=1; shift ;;
      --budget) budget=${2:?--budget needs a value}; shift 2 ;;
      --effort) effort=${2:?--effort needs a value}; shift 2 ;;
      *) die2 "unknown arg: $1" ;;
    esac
  done
  need_repo
  spec=$(read_input "$task")
  [ -n "$spec" ] || die2 "empty spec"
  # A follow-up on a resumed session may be a short FIX note; a new task must be a full spec.
  [ -n "$resume" ] || check_spec "$spec"
  stop_if_over_budget

  SCOPE_JSON=$(scope_list "$spec" | json_lines)
  R_REASON="tier given"
  if [ -n "$resume" ]; then
    info=$(session_info "$resume")
    [ "$SCOPE_JSON" != "[]" ] || SCOPE_JSON=$(jq -c '.scope // []' <<<"$info")
    if [ "$TIER" = auto ]; then
      prev=$(jq -r '.tier // empty' <<<"$info"); [ -n "$prev" ] || prev=general
      if [ $escalate = 1 ]; then TIER=$(tier_up "$prev"); R_REASON="escalated from $prev"
      else TIER=$prev; R_REASON="same tier as the session ($prev)"; fi
    fi
  elif [ "$TIER" = auto ]; then
    route_spec "$spec"; TIER=$R_TIER
  fi

  MODE=build
  MODEL=$(tier_model "$TIER")
  EFFORT=${effort:-${CLAUDE_EFFORT:-$(tier_effort "$TIER")}}
  BUDGET=${budget:-${CLAUDE_MAX_BUDGET_USD:-$(tier_budget "$TIER")}}
  EXTRA_ARGS=(--permission-mode acceptEdits)
  case $TIER in quick|build) [ "$(tier_model general)" = "$MODEL" ] || EXTRA_ARGS+=(--fallback-model "$(tier_model general)") ;; esac
  [ -z "$resume" ] || EXTRA_ARGS+=(--resume "$resume")

  # A project test venv, if there is one, comes first on PATH (for Claude's VERIFY runs and the check below).
  for v in "$ROOT/.agents/.venv/bin" "$ROOT/.venv/bin"; do
    if [ -x "$v/python" ]; then export PATH="$v:$PATH"; break; fi
  done
  # Host facts that otherwise cost turns: a missing command gets retried again and again.
  while IFS= read -r cmd; do
    cmd=${cmd#*- }; cmd=${cmd#\`}; cmd=${cmd%\`}
    [[ $cmd =~ ^cd[[:space:]]+[^[:space:]]+[[:space:]]*\&\&[[:space:]]*(.*)$ ]] && cmd=${BASH_REMATCH[1]}
    while [[ $cmd =~ ^[A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+(.*)$ ]]; do cmd=${BASH_REMATCH[1]}; done
    bin=${cmd%%[[:space:]]*}
    case $bin in ''|sh|bash|./*|*/*|'<'*) continue ;; esac
    command -v "$bin" >/dev/null 2>&1 || [[ " ${missing[*]-} " == *" $bin "* ]] || missing+=("$bin")
  done < <(awk '/^VERIFY:/{f=1;next} /^[A-Z_]+:/{f=0} f && /^[[:space:]]*- /' <<<"$spec")
  host_note=${CLAUDE_HOST_NOTE:-}
  [ ${#missing[@]} -eq 0 ] || host_note="$host_note HOST: not installed on this host: ${missing[*]}. Do not run VERIFY commands that need them; report those as skipped ('not installed') and move on."
  [ -z "$host_note" ] || spec="$spec
$host_note"

  find_claude
  TOOLS="Read,Edit,Write,Glob,Grep,Bash"; SCHEMA=result.schema.json; CONTRACT=contract.md
  ALLOWED=(Read Edit Write Glob Grep
    "Bash(git diff*)" "Bash(git status*)" "Bash(git log *)" "Bash(git show *)" "Bash(ls *)" "Bash(wc *)" "Bash(cd *)"
    # JavaScript / TypeScript
    "Bash(npm test*)" "Bash(npm run test*)" "Bash(npm run lint*)" "Bash(npm run build*)" "Bash(npm run typecheck*)"
    "Bash(pnpm test*)" "Bash(pnpm run test*)" "Bash(pnpm run lint*)" "Bash(pnpm run build*)" "Bash(pnpm run typecheck*)"
    "Bash(yarn test*)" "Bash(yarn lint*)" "Bash(yarn build*)" "Bash(yarn typecheck*)" "Bash(bun test*)"
    "Bash(npx tsc*)" "Bash(npx vitest*)" "Bash(npx jest*)" "Bash(npx eslint*)" "Bash(node --test*)"
    # Python
    "Bash(python -m pytest*)" "Bash(python3 -m pytest*)" "Bash(pytest*)" "Bash(uv run pytest*)"
    "Bash(python -m py_compile *)" "Bash(python3 -m py_compile *)" "Bash(ruff *)" "Bash(mypy *)"
    # Go, Rust, .NET, Java, PHP, Ruby, make
    "Bash(go test *)" "Bash(go build *)" "Bash(go vet *)" "Bash(cargo test*)" "Bash(cargo check*)" "Bash(cargo build*)"
    "Bash(dotnet build*)" "Bash(dotnet test*)" "Bash(dotnet restore*)" "Bash(mvn -q test*)" "Bash(./gradlew test*)"
    "Bash(composer test*)" "Bash(vendor/bin/phpunit*)" "Bash(bundle exec rspec*)" "Bash(make test*)" "Bash(make check*)")
  if [ -n "${CLAUDE_EXTRA_TOOLS:-}" ]; then
    local extra; mapfile -t extra < <(split_rules "$CLAUDE_EXTRA_TOOLS")
    ALLOWED+=("${extra[@]}")
  fi
  DENIED=("${DENY_ALWAYS[@]}")

  prepare_runs "$TIER"
  local touched f scope_arr=() oos_list="" art_list=""
  TMPD=$(mktemp -d); trap 'rm -rf "$TMPD"' EXIT
  snapshot "$TMPD/before"
  invoke "$spec"
  snapshot "$TMPD/after"
  check_run

  # Ground truth from git: what this run changed, and what of that is outside SCOPE.
  touched=$(touched_files "$TMPD/before" "$TMPD/after")
  mapfile -t scope_arr < <(jq -r '.[]' <<<"$SCOPE_JSON")
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    if [ -z "$(git ls-files -- "$f" 2>/dev/null)" ] && artifact_path "$f"; then art_list+="$f"$'\n'
    elif [ ${#scope_arr[@]} -gt 0 ] && ! in_scope "$f" "${scope_arr[@]}"; then oos_list+="$f"$'\n'; fi
  done <<<"$touched"
  local r status code
  r=$(jq -c --arg model "$MODEL" --arg tier "$TIER" --arg reason "$R_REASON" \
        --argjson touched "$(printf '%s' "$touched" | json_lines)" --argjson oos "$(printf '%s' "$oos_list" | json_lines)" \
        --argjson art "$(printf '%s' "$art_list" | json_lines)" '
    (.structured_output // (try (.result | fromjson) catch {status:"error", summary:(.result // "no result")})) as $r
    | $r + {files_touched:$touched, out_of_scope:$oos, scope_ok:($oos | length == 0), artifacts:$art,
            tier:$tier, route_reason:$reason,
            session_id, model:$model, cost_usd:(.total_cost_usd // null), turns:(.num_turns // null),
            is_error:(.is_error // false)}' "$OUT")
  status=$(jq -r '.status // "error"' <<<"$r")
  case $status in
    done) if [ -z "$oos_list" ]; then code=0; else code=3; fi ;;
    partial|blocked) code=3 ;;
    *) code=1 ;;
  esac
  finish "$r" "$code"
}

# Rules are space-separated, but a rule may hold spaces inside its parentheses: Bash(sh scripts/test.sh*).
split_rules() {
  local s=$1 cur="" depth=0 c i
  for ((i = 0; i < ${#s}; i++)); do
    c=${s:i:1}
    case $c in
      '(') depth=$((depth + 1)); cur+=$c ;;
      ')') depth=$((depth - 1)); cur+=$c ;;
      ' '|$'\t') if [ $depth -gt 0 ]; then cur+=$c; elif [ -n "$cur" ]; then printf '%s\n' "$cur"; cur=""; fi ;;
      *) cur+=$c ;;
    esac
  done
  [ -z "$cur" ] || printf '%s\n' "$cur"
}

read_only_session() {  # read_only_session TIER EFFORT_DEFAULT BUDGET EFFORT RESUME
  TIER=$1
  MODEL=$(tier_model "$TIER")
  EFFORT=${4:-$2}
  BUDGET=${3:-$(tier_budget "$TIER")}
  EXTRA_ARGS=()
  [ -z "${5:-}" ] || EXTRA_ARGS+=(--resume "$5")
  TOOLS="Read,Glob,Grep,Bash"
  ALLOWED=("${READ_ONLY[@]}")
  DENIED=("${DENY_ALWAYS[@]}" Edit Write NotebookEdit)
}

cmd_ask() {
  local q="" deep=0 resume="" budget="" effort="" r code
  while [ $# -gt 0 ]; do
    case $1 in
      --deep) deep=1; shift ;;
      --resume) resume=${2:?--resume needs a session id}; shift 2 ;;
      --budget) budget=${2:?--budget needs a value}; shift 2 ;;
      --effort) effort=${2:?--effort needs a value}; shift 2 ;;
      -) q=$(cat); shift ;;
      *) [ -z "$q" ] || die2 "unknown arg: $1 (quote the question)"; q=$1; shift ;;
    esac
  done
  [ -n "$q" ] || die2 "ask needs a question, or - to read it from stdin"
  need_repo
  stop_if_over_budget
  MODE=ask
  if [ $deep = 1 ]; then read_only_session general medium "$budget" "$effort" "$resume"
  else read_only_session quick low "$budget" "$effort" "$resume"; fi
  SCHEMA=ask.schema.json; CONTRACT=ask.md
  find_claude
  prepare_runs ask
  invoke "QUESTION: $q"
  check_run
  r=$(jq -c --arg model "$MODEL" --arg tier "$TIER" '
    (.structured_output // (try (.result | fromjson) catch null)) as $r
    | (if $r == null then {status:"error", summary:(.result // "no result")} else {status:"done"} + $r end)
      + {tier:$tier, session_id, model:$model, cost_usd:(.total_cost_usd // null), turns:(.num_turns // null)}' "$OUT")
  [ "$(jq -r .status <<<"$r")" = done ] && code=0 || code=1
  finish "$r" "$code"
}

cmd_review() {
  local base=HEAD specf="" focus="" deep=0 budget="" effort="" changed untracked tracked prompt r code
  while [ $# -gt 0 ]; do
    case $1 in
      --base) base=${2:?--base needs a git ref}; shift 2 ;;
      --spec) specf=${2:?--spec needs a file}; shift 2 ;;
      --focus) focus=${2:?--focus needs text}; shift 2 ;;
      --deep) deep=1; shift ;;
      --budget) budget=${2:?--budget needs a value}; shift 2 ;;
      --effort) effort=${2:?--effort needs a value}; shift 2 ;;
      *) die2 "unknown arg: $1" ;;
    esac
  done
  need_repo
  git rev-parse -q --verify "$base^{commit}" >/dev/null || die2 "no commit '$base' to review against (the repository needs at least one commit)"
  tracked=$(git -c core.quotepath=off diff --name-only "$base" -- | { grep -v '^\.agents/' || true; })
  untracked=$(new_files)
  changed=$(printf '%s\n%s\n' "$tracked" "$untracked" | { grep -v '^$' || true; })
  if [ -z "$changed" ]; then
    jq -cn --arg b "$base" '{status:"done", verdict:"approve", summary:("No changes against " + $b + ": nothing to review."), findings:[]}'
    exit 0
  fi
  stop_if_over_budget
  prompt="REVIEW the changes in this working tree against $base.
CHANGED (tracked; read with: git diff $base -- <file>):
$(printf '%s\n' "$tracked" | head -150 || true)
NEW (untracked; read the whole file):
$(printf '%s\n' "$untracked" | head -50 || true)"
  [ "$(printf '%s\n' "$changed" | wc -l)" -le 200 ] || prompt+=$'\n(The list is cut: run git diff --stat '"$base"$' and git status for the rest.)'
  [ -z "$specf" ] || prompt+=$'\nSPEC the change implements:\n'"$(read_input "$specf")"
  [ -z "$focus" ] || prompt+=$'\nFOCUS: '"$focus"
  MODE=review
  if [ $deep = 1 ]; then read_only_session build high "$budget" "$effort" ""
  else read_only_session general medium "$budget" "$effort" ""; fi
  SCHEMA=review.schema.json; CONTRACT=review.md
  [ -z "$specf" ] || SCOPE_JSON=$(scope_list "$(read_input "$specf")" | json_lines)
  find_claude
  prepare_runs review
  invoke "$prompt"
  check_run
  r=$(jq -c --arg model "$MODEL" --arg tier "$TIER" --arg base "$base" '
    (.structured_output // (try (.result | fromjson) catch null)) as $r
    | (if $r == null then {status:"error", summary:(.result // "no result")}
       else {status:(if $r.verdict == "approve" then "done" else "changes_requested" end)} + $r end)
      + {base:$base, tier:$tier, session_id, model:$model, cost_usd:(.total_cost_usd // null), turns:(.num_turns // null)}' "$OUT")
  case $(jq -r .status <<<"$r") in done) code=0 ;; changes_requested) code=3 ;; *) code=1 ;; esac
  finish "$r" "$code"
}

cmd_route() {
  local task=${1:-} spec
  [ -n "$task" ] || die2 "route needs a spec file, or - for stdin"
  need_repo
  spec=$(read_input "$task")
  route_spec "$spec"
  jq -cn --arg tier "$R_TIER" --arg model "$(tier_model "$R_TIER")" --arg effort "$(tier_effort "$R_TIER")" \
    --arg budget "$(tier_budget "$R_TIER")" --arg reason "$R_REASON" \
    '{tier:$tier, model:$model, effort:$effort, budget_usd:($budget | tonumber), reason:$reason}'
}

cmd_scope() {
  local task=${1:-} base=HEAD spec entries=() f in="" out=""
  [ -n "$task" ] || die2 "scope needs a spec file"
  shift
  while [ $# -gt 0 ]; do
    case $1 in --base) base=${2:?--base needs a git ref}; shift 2 ;; *) die2 "unknown arg: $1" ;; esac
  done
  need_repo
  spec=$(read_input "$task")
  mapfile -t entries < <(scope_list "$spec")
  [ ${#entries[@]} -gt 0 ] || die2 "the spec has no SCOPE line"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    if in_scope "$f" "${entries[@]}"; then in+="$f"$'\n'; else out+="$f"$'\n'; fi
  done < <(changed_since "$base")
  jq -cn --arg base "$base" --argjson in "$(printf '%s' "$in" | json_lines)" \
    --argjson out "$(printf '%s' "$out" | json_lines)" --argjson scope "$(printf '%s\n' "${entries[@]}" | json_lines)" \
    '{scope_ok:($out | length == 0), in_scope:$in, out_of_scope:$out, scope:$scope, base:$base}'
  [ -z "$out" ] || exit 3
}

cmd_runs() {
  local n=${1:-10}
  [[ $n =~ ^[1-9][0-9]*$ ]] || die2 "runs takes a number"
  need_repo
  [ -f "$LEDGER" ] || exit 0
  jq -Rnc --arg p "$ROOT" --argjson n "$n" '[inputs | fromjson? | select(.project == $p)
    | {ts, mode, tier, model, status, cost_usd, session_id}] | .[-$n:][]' "$LEDGER"
}

cmd_usage() {
  local days=7 since
  while [ $# -gt 0 ]; do
    case $1 in --days) days=${2:?--days needs a number}; shift 2 ;; *) die2 "unknown arg: $1" ;; esac
  done
  [[ $days =~ ^[1-9][0-9]*$ ]] || die2 "--days takes a number"
  if ROOT=$(git rev-parse --show-toplevel 2>/dev/null); then load_conf; else ROOT=""; fi
  since=$(date -d "-$((days - 1)) days" +%F 2>/dev/null || date -v-"$((days - 1))"d +%F)
  { [ -f "$LEDGER" ] && cat "$LEDGER"; true; } | jq -Rnc --arg since "$since" --arg today "$TODAY" --arg cap "${CLAUDE_DAILY_BUDGET:-}" '
    def usd: map(.cost_usd // 0) | add // 0 | . * 1000 | round / 1000;
    def by(k): group_by(.[k]) | map({key: (.[0][k] // "?"), runs: length, usd: usd}) | sort_by(-.usd);
    [inputs | fromjson? | select(.day >= $since)] as $r
    | {since:$since, today_usd:($r | map(select(.day == $today)) | usd),
       daily_budget:(if $cap == "" then null else ($cap | tonumber) end),
       total_usd:($r | usd), runs:($r | length), by_day:($r | by("day") | sort_by(.key)),
       by_model:($r | by("model")), by_tier:($r | by("tier")), by_mode:($r | by("mode")), by_project:($r | by("project"))}'
}

cmd_watch() {
  local n=20 once=0
  while [ $# -gt 0 ]; do
    case $1 in
      --once) once=1; shift ;;
      *) [[ $1 =~ ^[1-9][0-9]*$ ]] || die2 "watch takes a number and/or --once"; n=$1; shift ;;
    esac
  done
  { mkdir -p "$(dirname "$LIVE_LOG")" && touch "$LIVE_LOG"; } 2>/dev/null || die2 "cannot create $LIVE_LOG"
  printf '== live log: %s (Ctrl-C to stop) ==\n' "$LIVE_LOG"
  if [ $once = 1 ]; then tail -n "$n" "$LIVE_LOG"; exit 0; fi
  exec tail -n "$n" -F "$LIVE_LOG"
}

cmd_doctor() {
  local t found=() n=0
  printf 'claude-task doctor\n'
  if (find_claude >/dev/null 2>&1); then find_claude; printf '  claude CLI   %s (%s)\n' "$CLAUDE" "$("$CLAUDE" --version 2>/dev/null | head -1)"
  else printf '  claude CLI   MISSING: curl -fsSL https://claude.ai/install.sh | bash, then run `claude` once to sign in\n'; fi
  printf '  jq / git     %s / %s\n' "$(command -v jq)" "$(command -v git || echo MISSING)"
  if ROOT=$(git rev-parse --show-toplevel 2>/dev/null); then
    cd "$ROOT"; load_conf
    printf '  project      %s\n' "$ROOT"
    if [ -f .agents/claude-build.env ]; then printf '  settings     .agents/claude-build.env\n'; else printf '  settings     none (optional: .agents/claude-build.env)\n'; fi
  else
    printf '  project      not inside a git repository\n'
  fi
  for t in quick general build; do
    printf '  %-12s %s, effort %s, $%s per call\n' "$t" "$(tier_model $t)" "$(tier_effort $t)" "$(tier_budget $t)"
  done
  [ ! -f "$LEDGER" ] || n=$(wc -l < "$LEDGER" | tr -d ' ')
  printf '  ledger       %s (%s runs)\n' "$LEDGER" "$n"
  printf '  live log     %s\n' "$LIVE_LOG"
  printf '  today      $%s spent%s\n' "$(spent_today)" "${CLAUDE_DAILY_BUDGET:+ of a \$$CLAUDE_DAILY_BUDGET daily budget}"
  for t in npm pnpm yarn bun node python3 pytest uv go cargo dotnet mvn gradle php composer ruby bundle make; do
    command -v "$t" >/dev/null 2>&1 && found+=("$t")
  done
  printf '  test tools   %s\n' "${found[*]:-none found}"
}

cmd=${1:-}
[ -n "$cmd" ] || usage
shift
case $cmd in
  auto|quick|general|build) cmd_build "$cmd" "$@" ;;
  ask) cmd_ask "$@" ;;
  review) cmd_review "$@" ;;
  route) cmd_route "$@" ;;
  scope) cmd_scope "$@" ;;
  runs) cmd_runs "$@" ;;
  usage) cmd_usage "$@" ;;
  watch) cmd_watch "$@" ;;
  doctor) cmd_doctor ;;
  -h|--help|help) help_text; exit 0 ;;
  *) die2 "unknown command or tier '$cmd' (see claude-task --help)" ;;
esac
