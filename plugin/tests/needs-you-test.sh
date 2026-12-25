#!/usr/bin/env bash
# needs-you-test.sh — drives plugin/scripts/needs-you.sh with a fake `notify` on PATH, a throwaway
# HOME and an empty environment. Posts no real notification. Run by scripts/check.sh.
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
hook="$here/../scripts/needs-you.sh"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
fails=0; checks=0
ok()   { checks=$((checks+1)); }
fail() { checks=$((checks+1)); fails=$((fails+1)); echo "FAIL: $*"; }

mkdir -p "$work/bin" "$work/home/.config/notify"
# The fake notify: presence answers $FAKE_WHERE (a verdict, or a file whose content is one, read
# each call); ask logs, then answers $FAKE_ANSWER after $FAKE_DELAY seconds ("" = a quick timeout).
cat >"$work/bin/notify" <<'FAKE'
#!/bin/bash
[ "${1:-}" = "--version" ] && { echo "notify ${FAKE_VERSION:-0.6.0} (api 1)"; exit 0; }
if [ "${1:-}" = presence ]; then
  [ -n "${FAKE_LOCK_ON_PRESENCE:-}" ] && : >"$FAKE_LOCK_ON_PRESENCE"   # a self-test starts mid-hook
  w="${FAKE_WHERE:-}"; [ -f "$w" ] && w="$(cat "$w")"
  # "unsure": watching only in case (an Aero's rows, or a terminal app that may not be the session's).
  [ "$w" = unsure ] && { echo '{"unsure":true,"verdict":"watching"}'; exit 0; }
  [ -n "$w" ] && echo "{\"verdict\":\"$w\"}"; exit 0
fi
printf '%s\n' "$*" >>"$NOTIFY_FAKE_LOG"
if [ "${1:-}" = ask ]; then
  trap 'echo "ask-killed" >>"$NOTIFY_FAKE_LOG"; exit 143' TERM
  for _ in $(seq $(( ${FAKE_DELAY:-0} * 10 ))); do sleep 0.1; done
  if [ -n "${FAKE_ANSWER:-}" ]; then echo "{\"status\":\"answered\",\"answer\":\"$FAKE_ANSWER\"}"
  else echo '{"status":"timeout"}'; fi
fi
FAKE
chmod +x "$work/bin/notify"
echo approvals >"$work/home/.config/notify/needs-you.on"
log="$work/calls.log"
marks="$work/home/.config/notify/needs-you.sessions"

# A real Unix socket, standing in for Aero's live hook socket.
sock="$work/aero.sock"
/usr/bin/python3 -I -c 'import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$sock"
: >"$work/plain-file"

sid=abcdef1234567890
# run_hook <mode-arg or ""> <stdin json> [VAR=value ...]
# A permission prompt always follows a PermissionRequest: the main agent's Bash call waits, unless
# prewait=0. keep=1 keeps the marks of the call before (a lifecycle).
prewait=1; keep=0
# Each run logs to its own file: a take-down removes again 2 and 5 s later, into the log of its run.
runs=0
new_log() { runs=$((runs+1)); log="$work/calls.$runs.log"; }
run_hook() {
  local arg="$1" input="$2"; shift 2
  new_log
  if [ "$keep" = 0 ]; then
    rm -rf "$marks"
    [ "$prewait" = 1 ] && mkdir -p "$marks" && echo "main|Bash" >"$marks/${sid:0:8}.wait"
  fi
  printf '%s' "$input" | env -i NOTIFY_SELFTEST_LOCK="$work/no-selftest.lock" HOME="$work/home" PATH="$work/bin:/usr/bin:/bin" \
    NOTIFY_FAKE_LOG="$log" CLAUDE_CODE_SESSION_ID="$sid" "$@" "$hook" ${arg:+"$arg"}
}
# The notice is posted from a detached background process: wait for it, up to 3 s.
posted() { for _ in $(seq 30); do [ -s "$log" ] && return 0; sleep 0.1; done; return 1; }
not_posted() { sleep 0.5; [ ! -e "$log" ]; }

prompt='{"notification_type":"permission_prompt","message":"Claude needs your permission to use Bash","cwd":"/x/proj"}'

run_hook "" "$prompt"
if posted && grep -q '^ask .*needs-you-abcdef12' "$log"; then ok; else fail "plain session: notice posted"; fi

run_hook "" "$prompt" AERO_SESSION=1 AERO_WORKTREE_ID=wt1 AERO_HOOK_SOCKET="$sock"
if not_posted && [ ! -e "$marks/${sid:0:8}" ]; then ok; else fail "Aero session (live socket): nothing posted, no marker"; fi

run_hook "" "$prompt" AERO_SESSION=1 AERO_WORKTREE_ID=wt1 AERO_HOOK_SOCKET="$work/gone.sock"
if posted; then ok; else fail "stale AERO_HOOK_SOCKET (no file): notice still posted"; fi
# A crashed Aero's socket file, and its pid gone: Aero won't banner it. With the pid alive, it will.
( : ) & gone=$!; wait "$gone"
run_hook "" "$prompt" AERO_SESSION=1 AERO_WORKTREE_ID=wt1 AERO_HOOK_SOCKET="$sock" AERO_HOOK_PID="$gone"
if posted; then ok; else fail "a crashed Aero (socket file left, pid gone): notice posted"; fi
run_hook "" "$prompt" AERO_SESSION=1 AERO_WORKTREE_ID=wt1 AERO_HOOK_SOCKET="$sock" AERO_HOOK_PID="$$"
if posted; then fail "a live Aero (its pid runs): no notice"; else ok; fi

run_hook "" "$prompt" AERO_SESSION=1 AERO_WORKTREE_ID=wt1 AERO_HOOK_SOCKET="$work/plain-file"
if posted; then ok; else fail "AERO_HOOK_SOCKET is a plain file, not a socket: notice still posted"; fi

run_hook "" "$prompt" AERO_SESSION=1 AERO_HOOK_SOCKET="$sock"
if posted; then ok; else fail "live socket but no AERO_WORKTREE_ID: notice still posted"; fi

run_hook "" "$prompt" AERO_SESSION=1 AERO_WORKTREE_ID= AERO_HOOK_SOCKET="$sock"
if posted; then ok; else fail "empty AERO_WORKTREE_ID: notice still posted"; fi

# PermissionRequest input has no tool_use_id (Claude Code 2.1.325): the key is agent and tool name.
bash_req='{"hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"ls"}}'
prewait=0
run_hook --mark-tool "$bash_req"
if [ "$(cat "$marks/${sid:0:8}.wait" 2>/dev/null)" = "main|Bash" ]; then ok; else fail "--mark-tool records main|Bash"; fi
run_hook --mark-tool '{"tool_name":"Bash","agent_id":"a1"}'
if [ "$(cat "$marks/${sid:0:8}.wait" 2>/dev/null)" = "a1|Bash" ]; then ok; else fail "--mark-tool in a subagent records its agent_id"; fi
run_hook --mark-tool "$bash_req" AERO_SESSION=1 AERO_WORKTREE_ID=wt1 AERO_HOOK_SOCKET="$sock"
if [ ! -e "$marks/${sid:0:8}.wait" ]; then ok; else fail "Aero session: --mark-tool records nothing"; fi

# Approved before Claude's notice went out: nothing is posted.
run_hook "" "$prompt"
if not_posted; then ok; else fail "permission prompt with no waiting request: nothing posted"; fi
prewait=1

# The whole approval: request, notice, other calls finishing, then the approved call.
post_done() { printf '{"hook_event_name":"PostToolUse","tool_name":"%s"%s}' "$1" "${2:+,\"agent_id\":\"$2\"}"; }
prewait=0; run_hook --mark-tool "$bash_req"; keep=1
run_hook --mark-tool '{"tool_name":"Bash","agent_id":"a1"}'        # a subagent waits too
run_hook "" "$prompt"; posted || fail "lifecycle: notice posted"
run_hook --clear-tool "$(post_done Read)"
if not_posted; then ok; else fail "another tool finishing leaves the notice up"; fi
run_hook --clear-tool "$(post_done Bash a2)"
if not_posted; then ok; else fail "another agent's Bash finishing leaves it up"; fi
run_hook --clear-tool "$(post_done Bash)"
if not_posted && [ "$(cat "$marks/${sid:0:8}.wait")" = "a1|Bash" ]; then ok
else fail "main's approved Bash: its line goes, the notice stays while the subagent waits"; fi
run_hook --clear-tool "$(post_done Bash a1)"
if posted && grep -q '^--remove needs-you-abcdef12' "$log" && [ ! -e "$marks/${sid:0:8}" ] && [ ! -e "$marks/${sid:0:8}.wait" ]; then ok
else fail "last waiting request approved: notice and marks gone"; fi
keep=0; prewait=1

# Approved before the notice: the line goes quietly, nothing to remove.
prewait=0; run_hook --mark-tool "$bash_req"; keep=1
run_hook --clear-tool "$(post_done Bash)"
if not_posted && [ ! -e "$marks/${sid:0:8}.wait" ]; then ok; else fail "approved before any notice: no remove, no stale line"; fi
keep=0; prewait=1

# A "No" in the terminal fires nothing until the person types: UserPromptSubmit's --clear then.
prewait=0; run_hook --mark-tool "$bash_req"; keep=1
run_hook "" "$prompt"; posted || fail "deny: notice posted"
run_hook --clear '{"hook_event_name":"UserPromptSubmit"}'
if posted && grep -q '^--remove' "$log" && [ ! -e "$marks/${sid:0:8}.wait" ]; then ok; else fail "after a deny, the next prompt clears notice and lines"; fi
keep=0; prewait=1

# Nothing waiting, nothing showing: --clear-tool exits before reading anything.
prewait=0; run_hook --clear-tool "$(post_done Bash)"
if not_posted && [ ! -e "$marks" ]; then ok; else fail "idle --clear-tool does nothing"; fi
prewait=1

# Aero also shows its own "needs input" notice, so idle prompts are skipped there too.
echo "approvals idle" >"$work/home/.config/notify/needs-you.on"
idle='{"notification_type":"idle_prompt","message":"Claude is waiting for your input"}'
run_hook "" "$idle"
if posted; then ok; else fail "plain session, idle on: idle notice posted"; fi
run_hook "" "$idle" AERO_SESSION=1 AERO_WORKTREE_ID=wt1 AERO_HOOK_SOCKET="$sock"
if not_posted; then ok; else fail "Aero session, idle on: nothing posted"; fi
echo approvals >"$work/home/.config/notify/needs-you.on"

# A notice posted before the session came under Aero is still taken away by --clear there.
run_clear_with_marker() {
  new_log; mkdir -p "$marks"; : >"$marks/${sid:0:8}"
  env -i NOTIFY_SELFTEST_LOCK="$work/no-selftest.lock" HOME="$work/home" PATH="$work/bin:/usr/bin:/bin" NOTIFY_FAKE_LOG="$log" \
    CLAUDE_CODE_SESSION_ID="$sid" "$@" "$hook" --clear </dev/null
}
run_clear_with_marker AERO_SESSION=1 AERO_WORKTREE_ID=wt1 AERO_HOOK_SOCKET="$sock"
if posted && grep -q '^--remove needs-you-abcdef12' "$log" && [ ! -e "$marks/${sid:0:8}" ]; then ok
else fail "Aero session: --clear still removes an earlier notice and its marker"; fi

# A subagent that stops waits on nothing any more (SubagentStop).
prewait=0; run_hook --mark-tool '{"tool_name":"Bash","agent_id":"a1"}'; keep=1
run_hook "" "$prompt"; posted || fail "subagent: notice posted"
run_hook --clear-agent '{"hook_event_name":"SubagentStop","agent_id":"a1"}'
if posted && grep -q '^--remove' "$log" && [ ! -e "$marks/${sid:0:8}.wait" ]; then ok; else fail "SubagentStop takes its waiting request and the notice away"; fi
keep=0; prewait=1

# No CLAUDE_CODE_SESSION_ID: the session comes from the input's session_id, in every mode.
nosid() { local arg="$1" input="$2"; new_log
  printf '%s' "$input" | env -i NOTIFY_SELFTEST_LOCK="$work/no-selftest.lock" HOME="$work/home" PATH="$work/bin:/usr/bin:/bin" NOTIFY_FAKE_LOG="$log" "$hook" ${arg:+"$arg"}; }
rm -rf "$marks"
nosid --mark-tool '{"session_id":"abcdef1234567890","tool_name":"Bash"}'
nosid "" '{"session_id":"abcdef1234567890","notification_type":"permission_prompt","message":"m"}'
if posted && grep -q 'needs-you-abcdef12' "$log"; then ok; else fail "no env session id: marked and posted from session_id"; fi
nosid --clear-tool '{"session_id":"abcdef1234567890","hook_event_name":"PostToolUse","tool_name":"Bash"}'
if posted && grep -q '^--remove needs-you-abcdef12' "$log"; then ok; else fail "no env session id: --clear-tool takes it down"; fi

# Concurrent hook processes (subagents at once) lose no waiting request.
rm -rf "$marks"; keep=1
for i in $(seq 12); do run_hook --mark-tool "{\"tool_name\":\"Bash\",\"agent_id\":\"s$i\"}" & done; wait
if [ "$(wc -l <"$marks/${sid:0:8}.wait" | tr -d ' ')" = 12 ]; then ok; else fail "12 concurrent marks: 12 lines"; fi
for i in $(seq 12); do run_hook --clear-tool "$(post_done Bash "s$i")" & done; wait
if [ ! -e "$marks/${sid:0:8}.wait" ]; then ok; else fail "12 concurrent approvals: nothing left waiting"; fi
keep=0

# The async Notification hook arriving after the approval: says nothing, leaves no marker.
prewait=0; run_hook --mark-tool "$bash_req"; keep=1
run_hook --clear-tool "$(post_done Bash)"
run_hook "" "$prompt"
if not_posted && [ ! -e "$marks/${sid:0:8}" ]; then ok; else fail "notice after the approval: not posted, no marker"; fi
keep=0; prewait=1

# A tool with no name (bad input) changes nothing.
prewait=0; run_hook --mark-tool '{"agent_id":"a1"}'
if [ ! -e "$marks/${sid:0:8}.wait" ]; then ok; else fail "no tool_name: nothing recorded"; fi
prewait=1

# Every event that ends the wait clears (SessionEnd, SessionStart: the notice can't outlive it).
if /usr/bin/python3 -I -c '
import json, sys
h = json.load(open(sys.argv[1]))["hooks"]
want = {"Stop": "--clear", "UserPromptSubmit": "--clear", "SessionEnd": "--end", "SessionStart": "--start"}
ok = all(any(c["command"].endswith("needs-you.sh " + a) for g in h[e] for c in g["hooks"]) for e, a in want.items())
ok = ok and any(c["command"].endswith("--clear-agent") for g in h["SubagentStop"] for c in g["hooks"])
ok = ok and any(c["command"].endswith("--mark-tool") for g in h["PermissionRequest"] for c in g["hooks"])
sys.exit(0 if ok else 1)' "$here/../hooks/hooks.json"; then ok; else fail "hooks.json wires every clearing event"; fi

# The banner: Allow / Deny on a notice while Claude's prompt is held back (only when elsewhere).
out="$work/out"
banner() { prewait=0; run_hook --mark-tool "$bash_req" "$@" >"$out"; prewait=1; }
banner FAKE_WHERE=elsewhere FAKE_ANSWER=Allow
if grep -q '"behavior":"allow"' "$out" && grep -q '^ask .*"Allow", "Deny"' "$log" && [ ! -s "$marks/${sid:0:8}.wait" ]; then ok
else fail "banner Allow: allow decision, request no longer waiting"; fi
grep -q 'Bash: ls' "$log" && ok || fail "banner shows the command"
banner FAKE_WHERE=elsewhere FAKE_ANSWER=Deny
if grep -q '"behavior":"deny"' "$out" && grep -q '"interrupt":true' "$out" && [ ! -s "$marks/${sid:0:8}.wait" ]; then ok
else fail "banner Deny: deny decision that stops the turn"; fi
banner FAKE_WHERE=elsewhere
if [ ! -s "$out" ] && [ "$(cat "$marks/${sid:0:8}.wait")" = "main|Bash" ]; then ok
else fail "banner timeout: no decision, Claude's prompt follows, still waiting"; fi
banner FAKE_WHERE=elsewhere FAKE_ANSWER="Open session"
[ ! -s "$out" ] && ok || fail "banner Open session: no decision (the prompt shows in the terminal)"
for w in watching away; do
  banner FAKE_WHERE=$w FAKE_ANSWER=Allow
  if [ ! -s "$out" ] && ! grep -q '^ask' "$log" 2>/dev/null; then ok; else fail "banner: no hold when $w"; fi
done
banner FAKE_ANSWER=Allow
if [ ! -s "$out" ] && ! grep -q '^ask' "$log" 2>/dev/null; then ok; else fail "banner: no hold when presence is unknown"; fi
echo "approvals hold=0" >"$work/home/.config/notify/needs-you.on"
banner FAKE_WHERE=elsewhere FAKE_ANSWER=Allow
if [ ! -s "$out" ] && ! grep -q '^ask' "$log" 2>/dev/null; then ok; else fail "hold=0: never a banner"; fi
echo approvals >"$work/home/.config/notify/needs-you.on"
banner FAKE_WHERE=elsewhere FAKE_ANSWER=Allow AERO_SESSION=1 AERO_WORKTREE_ID=wt1 AERO_HOOK_SOCKET="$sock"
if [ ! -s "$out" ] && ! grep -q '^ask' "$log" 2>/dev/null; then ok; else fail "Aero session: no Notify banner"; fi
prewait=0; run_hook --mark-tool '{"tool_name":"Write","agent_id":"a9","tool_input":{"file_path":"/tmp/x"}}' FAKE_WHERE=elsewhere >"$out"; prewait=1
grep -q 'Write (a subagent): /tmp/x' "$log" && ok || fail "banner names a subagent's request and its file"

# Allow only for a request the banner shows whole; its own group, apart from the reminder's.
banner FAKE_WHERE=elsewhere
grep -q '"group": "needs-you-abcdef12-ask-' "$log" && ok || fail "banner: its own group"
masked() { prewait=0; run_hook --mark-tool "$1" FAKE_WHERE=elsewhere >"$out"; prewait=1
  grep -q '"options": \["Deny"\]' "$log" && ! grep -q '"Allow"' "$log" && grep -q 'Open the session to see all of it' "$log"; }
masked '{"tool_name":"Write","tool_input":{"file_path":"/tmp/a","content":"rm -rf ~"}}' && ok || fail "Write: no Allow on the banner (contents unseen)"
masked '{"tool_name":"Edit","tool_input":{"file_path":"/tmp/a","old_string":"x","new_string":"y"}}' && ok || fail "Edit: no Allow on the banner"
long="$(printf 'echo %0300d' 0)"
masked "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"$long\"}}" && ok || fail "a command longer than the banner: no Allow"
masked '{"tool_name":"Bash","tool_input":{"command":"ls\nrm -rf /tmp/x"}}' && ok || fail "a multi-line command: no Allow"
masked '{"tool_name":"mcp__srv__do","tool_input":{"a":1,"b":2}}' && ok || fail "a tool with unshown fields: no Allow"
prewait=0; run_hook --mark-tool '{"tool_name":"Bash","tool_input":{"command":"git status","description":"see the tree"}}' FAKE_WHERE=elsewhere >"$out"; prewait=1
grep -q '"options": \["Allow", "Deny"\]' "$log" && ok || fail "a short one-line command (with a description): Allow offered"

# Switching to that terminal during the hold withdraws the banner at once; so does Esc.
direct() { new_log; rm -rf "$marks"; printf '%s' "$bash_req" | env -i NOTIFY_SELFTEST_LOCK="$work/no-selftest.lock" HOME="$work/home" PATH="$work/bin:/usr/bin:/bin" \
  NOTIFY_FAKE_LOG="$log" CLAUDE_CODE_SESSION_ID="$sid" FAKE_DELAY=20 FAKE_ANSWER=Allow "$@" "$hook" --mark-tool >"$out" & }
echo elsewhere >"$work/where"
direct FAKE_WHERE="$work/where"; hp=$!; t0=$(date +%s)
sleep 1.5; echo watching >"$work/where"; wait "$hp"; t1=$(date +%s)
if [ $((t1 - t0)) -le 5 ] && [ ! -s "$out" ] && grep -q ask-killed "$log"; then ok
else fail "switched to the terminal mid-hold: banner withdrawn, no decision, quickly ($((t1 - t0)) s)"; fi
direct FAKE_WHERE=elsewhere; hp=$!
sleep 1.5; kill -TERM "$hp"; wait "$hp" 2>/dev/null; sleep 0.5
if [ ! -s "$out" ] && grep -q ask-killed "$log"; then ok; else fail "Esc (hook ended): banner withdrawn, no decision"; fi

# The reminder: skipped while that terminal is in front; posted when presence can't tell.
run_hook "" "$prompt" FAKE_WHERE=watching
if not_posted; then ok; else fail "reminder skipped while watching that terminal"; fi
run_hook "" "$prompt" FAKE_WHERE=elsewhere
if posted; then ok; else fail "reminder posted when elsewhere"; fi

# Unsure (maybe not looking at this session): the notices that hold nothing back are posted; the
# banner, which holds Claude's prompt, is not. With no "unsure" field, watching skips them all.
run_hook "" "$prompt" FAKE_WHERE=unsure
if posted && grep -q '^ask .*needs-you-abcdef12' "$log"; then ok; else fail "unsure: reminder posted"; fi
banner FAKE_WHERE=unsure FAKE_ANSWER=Allow
if [ ! -s "$out" ] && ! grep -q '^ask' "$log" 2>/dev/null; then ok; else fail "unsure: no hold"; fi
plan_req='{"tool_name":"ExitPlanMode","tool_input":{"plan":"# Ship it"}}'
prewait=0
run_hook --mark-tool "$plan_req" FAKE_WHERE=unsure
if posted && grep -q 'Claude has a plan' "$log"; then ok; else fail "unsure: question notice posted"; fi
run_hook --mark-tool "$plan_req" FAKE_WHERE=watching
if not_posted; then ok; else fail "watching, no unsure field: no question notice"; fi
prewait=1
# Switching to an Aero mid-hold still withdraws the banner.
echo elsewhere >"$work/where"
direct FAKE_WHERE="$work/where"; hp=$!; t0=$(date +%s)
sleep 1.5; echo unsure >"$work/where"; wait "$hp"; t1=$(date +%s)
if [ $((t1 - t0)) -le 5 ] && [ ! -s "$out" ] && grep -q ask-killed "$log"; then ok
else fail "switched to Aero mid-hold: banner withdrawn ($((t1 - t0)) s)"; fi

# While Aero's GUI self-test runs (its lock exists), nothing is posted; requests are still recorded.
: >"$work/selftest.lock"
banner FAKE_WHERE=elsewhere FAKE_ANSWER=Allow NOTIFY_SELFTEST_LOCK="$work/selftest.lock"
if [ ! -s "$out" ] && ! grep -q '^ask' "$log" 2>/dev/null && [ -s "$marks/${sid:0:8}.wait" ]; then ok
else fail "self-test running: no banner, request still recorded"; fi
run_hook "" "$prompt" NOTIFY_SELFTEST_LOCK="$work/selftest.lock"
if not_posted; then ok; else fail "self-test running: no reminder"; fi
rm -f "$work/selftest.lock"
# The self-test starts while the hook runs (after its first check): still nothing is posted.
banner FAKE_WHERE=elsewhere FAKE_ANSWER=Allow NOTIFY_SELFTEST_LOCK="$work/selftest.lock" FAKE_LOCK_ON_PRESENCE="$work/selftest.lock"
if [ ! -s "$out" ] && ! grep -q '^ask' "$log" 2>/dev/null; then ok; else fail "self-test started mid-hook: no banner"; fi
rm -f "$work/selftest.lock"
run_hook "" "$prompt" FAKE_WHERE=elsewhere NOTIFY_SELFTEST_LOCK="$work/selftest.lock" FAKE_LOCK_ON_PRESENCE="$work/selftest.lock"
if not_posted && [ ! -e "$marks/${sid:0:8}" ]; then ok; else fail "self-test started mid-hook: no reminder, no marker left"; fi
rm -f "$work/selftest.lock"

# The opt-in debug log records each decision, the Aero skip included.
echo "approvals debug" >"$work/home/.config/notify/needs-you.on"
banner FAKE_WHERE=elsewhere FAKE_ANSWER=Allow AERO_SESSION=1 AERO_WORKTREE_ID=wt1 AERO_HOOK_SOCKET="$sock"
grep -q 'abcdef12 PermissionRequest: skipped, an Aero session' "$work/home/.config/notify/needs-you.log" && ok || fail "debug log: Aero skip recorded"
banner FAKE_WHERE=elsewhere FAKE_ANSWER=Allow
grep -q 'banner, hold 45s' "$work/home/.config/notify/needs-you.log" && grep -q 'banner ended: .*Allow' "$work/home/.config/notify/needs-you.log" && ok || fail "debug log: banner and its answer recorded"
echo approvals >"$work/home/.config/notify/needs-you.on"; rm -f "$work/home/.config/notify/needs-you.log"
banner FAKE_WHERE=elsewhere FAKE_ANSWER=Allow
[ ! -e "$work/home/.config/notify/needs-you.log" ] && ok || fail "no debug word: no log"

# Aero skips only the Claude it launched: AERO_SESSION=1, or (any Aero build) the nearest claude
# ancestor started with --settings naming Aero's settings file. A claude typed by hand in an Aero
# shell (same AERO_* variables, no such --settings) gets Notify's notice.
mkdir -p "$work/fc"
cat >"$work/fc/claude" <<'FC'
#!/bin/bash
# A stand-in for claude: claude [ARGS...] -- CMD... runs CMD as its child.
while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do shift; done; shift; "$@"
FC
chmod +x "$work/fc/claude"
aero_env=(AERO_WORKTREE_ID=wt1 "AERO_HOOK_SOCKET=$sock")
base_env=(env -i NOTIFY_SELFTEST_LOCK="$work/no-selftest.lock" HOME="$work/home" PATH="$work/bin:/usr/bin:/bin" CLAUDE_CODE_SESSION_ID="$sid")
try_claude() {   # try_claude "<settings or empty>": runs the reminder hook under a stand-in claude in an Aero shell
  new_log; rm -rf "$marks"; mkdir -p "$marks"; echo "main|Bash" >"$marks/${sid:0:8}.wait"
  local pre=(--); [ -n "$1" ] && pre=(--session-id x --settings "$1" --)
  printf '%s' "$prompt" | "$work/fc/claude" "${pre[@]}" "${base_env[@]}" NOTIFY_FAKE_LOG="$log" "${aero_env[@]}" "$hook"; }
try_claude ""
if posted; then ok; else fail "claude typed by hand in an Aero shell: Notify's notice is posted"; fi
try_claude "/Users/x/Library/Application Support/Aero/claude-hooks.json"
if not_posted; then ok; else fail "a row Aero launched (claude-hooks.json): skipped"; fi
try_claude "/Users/x/Library/Application Support/Aero/lanes/u1/lane-settings.json"
if not_posted; then ok; else fail "a PR lane (lane-settings.json): skipped"; fi
try_claude "/Users/x/Library/Application Support/Aero/runs/u2/pr-run-settings.json"
if not_posted; then ok; else fail "a PR run (pr-run-settings.json): skipped"; fi
try_claude "/Users/x/Library/Application Support/Aero/$(printf 'deep/%.0s' $(seq 40))claude-hooks.json"
if not_posted; then ok; else fail "a long settings path (no truncation): skipped"; fi
new_log; rm -rf "$marks"; mkdir -p "$marks"; echo "main|Bash" >"$marks/${sid:0:8}.wait"
printf '%s' "$prompt" | "$work/fc/claude" --settings /tmp/mine.json --append-system-prompt "see /A/claude-hooks.json" -- "${base_env[@]}" NOTIFY_FAKE_LOG="$log" "${aero_env[@]}" "$hook"
if posted; then ok; else fail "own --settings, Aero's file named only in a later argument: posted"; fi
try_claude "/tmp/my-own-settings.json"
if posted; then ok; else fail "claude with someone else's --settings in an Aero shell: posted"; fi
new_log; rm -rf "$marks"; mkdir -p "$marks"; echo "main|Bash" >"$marks/${sid:0:8}.wait"
printf '%s' "$prompt" | "$work/fc/claude" --settings "/A/claude-hooks.json" -- "${base_env[@]}" NOTIFY_FAKE_LOG="$log" "$hook"
if posted; then ok; else fail "Aero's --settings but not in an Aero shell (no AERO_* vars): posted"; fi
grep -q 'AERO_HOOK_TOKEN' "$hook" && fail "the hook mentions AERO_HOOK_TOKEN" || ok
grep -q 'ps -ww -o args=' "$hook" && ! grep -qE 'ps .*(eww|-E)|/proc/.*/environ' "$hook" && ok || fail "only command lines are read, never another process's environment"

# While a banner of the session is up, Claude's own permission notification posts no second notice.
direct FAKE_WHERE=elsewhere; hp=$!
for _ in $(seq 50); do ls "$marks"/*.banner.* >/dev/null 2>&1 && break; sleep 0.1; done   # the banner is up
keep=1; run_hook "" "$prompt"; keep=0
if not_posted; then ok; else fail "reminder skipped while that session's banner is up"; fi
kill -TERM "$hp" 2>/dev/null; wait "$hp" 2>/dev/null
ls "$marks"/*.banner.* >/dev/null 2>&1 && fail "banner marker removed when the banner ends" || ok

# Aero's hook token authenticates its socket: the hook must never read it.
if ! grep -q AERO_HOOK_TOKEN "$hook"; then ok; else fail "needs-you.sh mentions AERO_HOOK_TOKEN"; fi

# A "No" in the terminal fires no hook: the watcher follows the transcript for Claude's refusal.
tr="$work/t.jsonl"
watchers() { pgrep -f "needs-you-watch.py .* $tr " | wc -l | tr -d ' '; }
# An extra watcher gives up on the lock after about 2 s plus Python's start-up, which takes longer on a
# slow CI machine: give the count a few more seconds to settle at one. A second watcher that stays
# still fails.
one_watcher() { for _ in $(seq 100); do [ "$(watchers)" = 1 ] && return 0; sleep 0.1; done; return 1; }
stop_watchers() { pkill -f "needs-you-watch.py .* $tr " 2>/dev/null; sleep 0.3; }
tprompt() { printf '{"notification_type":"permission_prompt","message":"m","cwd":"/x/p","transcript_path":"%s"}' "$tr"; }
use()     { printf '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"%s","name":"%s","input":{}}]}}\n' "$1" "$2" >>"$tr"; }
refuse()  { printf '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"%s","is_error":true,"content":"The user doesn'"'"'t want to proceed with this tool use. The tool use was rejected."}]}}\n' "$1" >>"$tr"; }
interrupt() { printf '{"type":"user","message":{"content":[{"type":"text","text":"[Request interrupted by user for tool use]"}]}}\n' >>"$tr"; }
gone_in() { for _ in $(seq $(( $1 * 10 ))); do [ ! -e "$marks/${sid:0:8}" ] && return 0; sleep 0.1; done; return 1; }

printf '{"type":"user","message":{"content":"hi"}}\n' >"$tr"
run_hook "" "$(tprompt)"; posted; sleep 0.5; wlog="$log"
[ "$(watchers)" = 1 ] && ok || fail "a posted approval notice starts one watcher"
keep=1; run_hook "" "$(tprompt)"; keep=0; sleep 2.5
one_watcher && ok || fail "a second notice of the session starts no second watcher"
use t1 Bash; refuse t1; interrupt
if gone_in 4 && sleep 0.3 && grep -q -- '--remove needs-you-abcdef12' "$wlog"; then ok; else fail "No in the terminal: notice taken down"; fi
sleep 1.5; [ "$(watchers)" = 0 ] && ok || fail "watcher exits after taking the notice down"

# "No" with feedback: the turn goes on; only that tool's request is dropped.
: >"$tr"; run_hook "" "$(tprompt)"; posted; sleep 0.5
printf 'main|Bash\nmain|Edit\n' >"$marks/${sid:0:8}.wait"
use e1 Edit; refuse e1; sleep 2.5
if [ "$(cat "$marks/${sid:0:8}.wait")" = "main|Bash" ] && [ -e "$marks/${sid:0:8}" ]; then ok; else fail "refused Edit: Edit dropped, Bash still waits, notice stays"; fi
use b1 Bash; refuse b1
if gone_in 4; then ok; else fail "refused Bash, nothing waits: notice taken down"; fi
stop_watchers

# The tool call is written before the prompt (so before the watcher): a "No" with feedback on it
# still drops that tool's request.
: >"$tr"; use p1 Edit; run_hook "" "$(tprompt)"; posted; sleep 0.5
printf 'main|Edit\n' >"$marks/${sid:0:8}.wait"
refuse p1
if gone_in 4; then ok; else fail "refusal of a tool call written before the watcher started"; fi
stop_watchers
# An empty switch file means approvals: the watcher keeps going.
: >"$work/home/.config/notify/needs-you.on"
: >"$tr"; run_hook "" "$(tprompt)"; posted; sleep 1.8
[ "$(watchers)" = 1 ] && ok || fail "empty switch file (approvals): watcher keeps running"
echo approvals >"$work/home/.config/notify/needs-you.on"; stop_watchers
# The notice comes back right after the old watcher saw it go: the new watcher still starts.
: >"$tr"; run_hook "" "$(tprompt)"; posted; sleep 0.5
keep=1; run_hook --clear '{}'; echo "main|Bash" >"$marks/${sid:0:8}.wait"; run_hook "" "$(tprompt)"; keep=0; posted; sleep 2.5
one_watcher && ok || fail "($(watchers)) hand-over: one watcher after a quick re-post"
stop_watchers
# A replaced transcript is followed from its new end.
: >"$tr"; run_hook "" "$(tprompt)"; posted; sleep 0.5
printf '{"type":"user","message":{"content":"x"}}\n' >"$tr.new"; mv "$tr.new" "$tr"; sleep 1.5
interrupt
if gone_in 4; then ok; else fail "transcript replaced: watcher follows the new file"; fi
stop_watchers

# A refusal written before the watcher started is not acted on (it reads appended lines only).
: >"$tr"; use x1 Bash; refuse x1
run_hook "" "$(tprompt)"; posted; sleep 2
[ -e "$marks/${sid:0:8}" ] && ok || fail "old transcript lines are ignored"
# A line over the size cap is skipped unparsed, even with the marker in it.
python3 -c 'import json,sys; print(json.dumps({"type":"user","pad":"x"*70000,"message":{"content":[{"type":"text","text":"[Request interrupted by user for tool use]"}]}}))' >>"$tr"
sleep 2; [ -e "$marks/${sid:0:8}" ] && ok || fail "a line over 64 KB is skipped"
interrupt
if gone_in 4; then ok; else fail "the next normal line is read after a skipped long one"; fi
stop_watchers

# The watcher ends when the notice goes another way (an approval, SessionEnd: --clear).
: >"$tr"; run_hook "" "$(tprompt)"; posted; sleep 0.5
keep=1; run_hook --clear '{}'; keep=0; sleep 1.8
[ "$(watchers)" = 0 ] && ok || fail "watcher exits once the notice is gone"
# "nowatch" in the switch file: no watcher.
echo "approvals nowatch" >"$work/home/.config/notify/needs-you.on"
: >"$tr"; run_hook "" "$(tprompt)"; posted; sleep 0.5
[ "$(watchers)" = 0 ] && ok || fail "nowatch: no watcher"
echo approvals >"$work/home/.config/notify/needs-you.on"
# Switched off: the watcher ends.
run_hook "" "$(tprompt)"; posted; sleep 0.5
rm -f "$work/home/.config/notify/needs-you.on"; sleep 1.8
[ "$(watchers)" = 0 ] && ok || fail "watcher exits when needs-you is switched off"
echo approvals >"$work/home/.config/notify/needs-you.on"
stop_watchers
w="$here/../scripts/needs-you-watch.py"
! grep -Eq 'print\(|logging|open\([^)]*"a"\)\.write|write\(' "$w" && ok || fail "the watcher writes or logs nothing"

# AskUserQuestion / ExitPlanMode: a readable notice, no JSON, no Allow/Deny, no hold.
aq='{"tool_name":"AskUserQuestion","cwd":"/x/proj","tool_input":{"questions":[{"question":"Which build should ship?","header":"Ship","multiSelect":false,"options":[{"label":"Push","description":"d"},{"label":"Keep local","description":"d"}]}]}}'
prewait=0; t0=$(date +%s)
run_hook --mark-tool "$aq" FAKE_WHERE=elsewhere FAKE_DELAY=30 >"$work/aq.out"; out="$(cat "$work/aq.out")"
[ $(( $(date +%s) - t0 )) -lt 5 ] && [ -z "$out" ] && ok || fail "AskUserQuestion: no hold, no decision"
qlog="$log"
if posted && grep -q 'Claude has a question' "$qlog" && grep -q 'Which build should ship?' "$qlog" && grep -q 'Push · Keep local' "$qlog"; then ok; else fail "AskUserQuestion: readable notice"; fi
grep -q '\\"questions\\"\|"questions"' "$qlog" && fail "AskUserQuestion: no raw JSON in the notice" || ok
grep -q '"Deny"\|"Allow"' "$qlog" && fail "AskUserQuestion: no Allow/Deny" || ok
keep=1; run_hook "" "$prompt" FAKE_WHERE=elsewhere
if not_posted; then ok; else fail "AskUserQuestion: Claude's permission notification posts no second notice"; fi
run_hook --clear-tool '{"tool_name":"AskUserQuestion"}'; keep=0
if [ ! -e "$marks/${sid:0:8}" ] && [ ! -e "$marks/${sid:0:8}.question" ] && sleep 0.3 && grep -q -- '--remove needs-you-abcdef12' "$log"; then ok; else fail "AskUserQuestion answered: notice taken down"; fi
run_hook --mark-tool "$aq" FAKE_WHERE=watching
not_posted && ok || fail "AskUserQuestion while watching that terminal: no notice"
run_hook --mark-tool '{"tool_name":"ExitPlanMode","tool_input":{"plan":"# Add the freeze counter\n\nSteps..."}}' FAKE_WHERE=elsewhere
if posted && grep -q 'Claude has a plan for you to review' "$log" && grep -q 'Add the freeze counter' "$log"; then ok; else fail "ExitPlanMode: readable notice"; fi
prewait=1

# The switch keeps hold=N, nowatch and debug (the README's "/notify:needs-you on hold=0").
sw="$here/../scripts/needs-you-switch.sh"
HOME="$work/swhome" bash "$sw" on idle hold=0 nowatch >/dev/null
[ "$(cat "$work/swhome/.config/notify/needs-you.on")" = "approvals idle hold=0 nowatch" ] && ok || fail "switch: on idle hold=0 nowatch"
HOME="$work/swhome" bash "$sw" on hold=x >/dev/null 2>&1 && fail "switch: bad word refused" || ok
[ "$(cat "$work/swhome/.config/notify/needs-you.on")" = "approvals idle hold=0 nowatch" ] && ok || fail "switch: a bad word changes nothing"

# SessionEnd (--end): this session's notice, lines, locks and banner files all go; others' stay.
prewait=1; run_hook "" "$prompt"; posted || fail "end: notice posted"; keep=1
s8=${sid:0:8}; : >"$marks/$s8.wait.lock"; : >"$marks/$s8.watch.lock"; : >"$marks/$s8.banner.99999"; : >"$marks/other123.wait.lock"
run_hook --end '{"hook_event_name":"SessionEnd"}'
if posted && grep -q '^--remove' "$log" && [ -z "$(ls "$marks" | grep "^$s8")" ] && [ -e "$marks/other123.wait.lock" ]; then ok
else fail "SessionEnd: this session's files all go, a notice is taken down, other sessions' stay"; fi
# Idle at SessionEnd (nothing waiting): its lock files still go.
rm -rf "$marks"; mkdir -p "$marks"; : >"$marks/$s8.wait.lock"; keep=1
run_hook --end '{"hook_event_name":"SessionEnd"}'
if not_posted && [ ! -e "$marks/$s8.wait.lock" ]; then ok; else fail "SessionEnd while idle: lock files still go"; fi
keep=0; prewait=1

# SessionStart (--start) sweeps what dead sessions left: week-old files; live ones stay.
rm -rf "$marks"; mkdir -p "$marks"; keep=1
: >"$marks/dead0001.wait.lock"; touch -t "$(date -v-8d +%Y%m%d%H%M)" "$marks/dead0001.wait.lock"
: >"$marks/dead0001"; : >"$marks/dead0001.question"; touch -t "$(date -v-8d +%Y%m%d%H%M)" "$marks/dead0001" "$marks/dead0001.question"
echo "main|Bash" >"$marks/live0001.wait"; touch -t "$(date -v-2d +%Y%m%d%H%M)" "$marks/live0001.wait"
: >"$marks/live0001.watch.lock"; touch -t "$(date -v-2d +%Y%m%d%H%M)" "$marks/live0001.watch.lock"
run_hook --start '{"hook_event_name":"SessionStart"}'
if [ ! -e "$marks/dead0001.wait.lock" ] && [ ! -e "$marks/dead0001" ] && [ ! -e "$marks/dead0001.question" ] \
   && [ -e "$marks/live0001.wait" ] && [ -e "$marks/live0001.watch.lock" ]; then ok
else fail "SessionStart: sweeps week-old files, keeps a 2-day lock and wait"; fi
keep=0; prewait=1

# A lock in use is touched on each use, so the sweep never takes it.
st="$here/../scripts/needs-you-state.py"; mkdir -p "$work/st"; : >"$work/st/x.wait.lock"; touch -t "$(date -v-8d +%Y%m%d%H%M)" "$work/st/x.wait.lock"
/usr/bin/python3 -I "$st" "$work/st/x.wait" add "main|Bash" >/dev/null
if [ -z "$(find "$work/st" -name x.wait.lock -mtime +1)" ]; then ok; else fail "state: the lock is touched on use"; fi
# SessionStart clears only on startup, resume and /clear: a compaction mid-session leaves the notice.
if /usr/bin/python3 -I -c '
import json, sys
h = json.load(open(sys.argv[1]))["hooks"]["SessionStart"]
sys.exit(0 if all(g.get("matcher") == "startup|resume|clear" for g in h) else 1)' "$here/../hooks/hooks.json"; then ok
else fail "SessionStart: not on compact"; fi

# AskUserQuestion answered on the banner (notify 0.8+, person elsewhere): every question, then one
# decision that carries the answers; anything less leaves Claude's own question to the terminal.
two='{"tool_name":"AskUserQuestion","cwd":"/x/proj","tool_input":{"questions":[{"question":"Which build?","options":[{"label":"Push","description":"d"}]},{"question":"Which steps?","multiSelect":true,"options":[{"label":"Lint"},{"label":"Test"}]}]}}'
prewait=0; keep=0
qlog="$work/calls.$((runs+1)).log"
out="$(run_hook --mark-tool "$two" FAKE_WHERE=elsewhere FAKE_VERSION=0.8.0 FAKE_ANSWER="Lint, Test")"
if printf '%s' "$out" | /usr/bin/python3 -I -c '
import json, sys
d = json.load(sys.stdin)["hookSpecificOutput"]["decision"]
u = d["updatedInput"]
sys.exit(0 if d["behavior"] == "allow" and len(u["questions"]) == 2
         and u["answers"] == {"Which build?": "Lint, Test", "Which steps?": "Lint, Test"} else 1)'; then ok
else fail "questions on the banner: allow with all answers (got: $out)"; fi
[ "$(grep -c '^ask ' "$qlog")" = 2 ] && grep -q '"multi": true' "$qlog" && grep -q 'Claude asks (2/2)' "$qlog" && ok || fail "questions on the banner: one ask each, multi marked"
[ ! -e "$marks/${sid:0:8}" ] && [ ! -s "$marks/${sid:0:8}.wait" ] && ok || fail "questions answered: nothing left waiting"
runs=$((runs+1))
out="$(run_hook --mark-tool "$two" FAKE_WHERE=elsewhere FAKE_VERSION=0.8.0)"
[ -z "$out" ] && ok || fail "questions unanswered: no decision"
out="$(run_hook --mark-tool "$two" FAKE_WHERE=watching FAKE_VERSION=0.8.0 FAKE_ANSWER=Push)"
[ -z "$out" ] && ok || fail "questions while watching the terminal: no decision"
qlog="$work/calls.$((runs+1)).log"
out="$(run_hook --mark-tool '{"tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Where?","options":[{"label":"Back"}]}]}}' FAKE_WHERE=elsewhere FAKE_VERSION=0.8.0)"
runs=$((runs+1))
log="$qlog"
posted
[ -z "$out" ] && grep -q 'Claude has a question' "$qlog" && ok || fail "a question the banner can't ask: the plain notice instead"
echo "approvals hold=0" >"$work/home/.config/notify/needs-you.on"
out="$(run_hook --mark-tool "$two" FAKE_WHERE=elsewhere FAKE_VERSION=0.8.0 FAKE_ANSWER=Push)"
[ -z "$out" ] && ok || fail "hold=0: questions are not answered from the banner"
echo approvals >"$work/home/.config/notify/needs-you.on"
# Switching over mid-question withdraws the banner. When that may not be this session ("unsure"), the
# plain notice takes its place; either way no marker is left to hold back a later notice.
switch_mid_question() {   # switch_mid_question <what presence says after 1.5 s>
  echo elsewhere >"$work/where"; new_log; rm -rf "$marks"
  printf '%s' "$two" | env -i NOTIFY_SELFTEST_LOCK="$work/no-selftest.lock" HOME="$work/home" PATH="$work/bin:/usr/bin:/bin" \
    NOTIFY_FAKE_LOG="$log" CLAUDE_CODE_SESSION_ID="$sid" FAKE_WHERE="$work/where" FAKE_VERSION=0.8.0 FAKE_DELAY=20 FAKE_ANSWER=Push \
    "$hook" --mark-tool >"$work/out" & hp=$!; t0=$(date +%s)
  sleep 1.5; echo "$1" >"$work/where"; wait "$hp"; t1=$(date +%s)
}
# The notice is posted from a detached process, into a log that already has the banner's line.
logged() { for _ in $(seq 30); do grep -q "$1" "$log" && return 0; sleep 0.1; done; return 1; }
switch_mid_question unsure
if [ $((t1 - t0)) -le 5 ] && [ ! -s "$work/out" ] && grep -q ask-killed "$log"; then ok
else fail "switched to Aero mid-question: banner withdrawn ($((t1 - t0)) s)"; fi
if logged 'Claude has a question' && [ -e "$marks/${sid:0:8}" ] && [ -e "$marks/${sid:0:8}.question" ]; then ok
else fail "unsure mid-question: the question notice takes the banner's place"; fi
switch_mid_question watching
if grep -q ask-killed "$log" && [ ! -e "$marks/${sid:0:8}" ] && [ ! -e "$marks/${sid:0:8}.question" ]; then ok
else fail "switched to the terminal mid-question: no marker left"; fi
if ! grep -q 'Claude has a question' "$log"; then ok; else fail "switched to the terminal mid-question: no notice"; fi
keep=1; run_hook "" "$prompt" FAKE_WHERE=elsewhere
if posted && grep -q '^ask .*needs-you-abcdef12' "$log"; then ok; else fail "after a withdrawn question, the reminder still comes"; fi
keep=0; prewait=1

if [ "$fails" = 0 ]; then echo "ok: $checks needs-you checks passed"; else echo "$fails of $checks needs-you checks failed"; exit 1; fi
