#!/usr/bin/env bash
# needs-you.sh — Notification hook (permission_prompt|idle_prompt): a "Claude needs you" notice
# with Open session, through Notify. Opt-in: does nothing until `/notify:needs-you on`.
#   Switch: ~/.config/notify/needs-you.on — its words choose the kinds: "approvals" (default)
#   and/or "idle".
# The other modes track which requests wait for approval, so the notice goes once none does:
# needs-you.sh --mark-tool — PermissionRequest: one more waiting request, "<agent>|<tool>" (agent:
#   agent_id inside a subagent, else main). Its input has no tool_use_id (Claude Code 2.1.325),
#   and Claude normalizes tool_input after the permission step, so agent and tool name are what
#   PostToolUse can match.
#   Then, when the person is at the Mac but not looking at this session's terminal, it asks on a
#   banner: Allow / Deny / Open session, for at most the hold ("hold=N" in the switch file, default
#   45 s, 0 = never). Claude shows its own prompt only after this hook exits, so the hold is short,
#   and it ends at once when the person switches to that terminal or Claude ends the hook (Esc).
#   Allow or Deny answers Claude; anything else lets Claude's own prompt appear.
# needs-you.sh --clear-tool — PostToolUse/PostToolUseFailure: that request was approved and ran.
#   Another agent's call, or another tool, finishing meanwhile leaves the notice up.
# needs-you.sh --clear-agent — SubagentStop: that subagent waits on nothing any more.
# needs-you.sh --clear — UserPromptSubmit (you typed), Stop (the turn ended), SessionEnd (claude
#   exited) and SessionStart (a resume or /clear): all of it goes.
#   After a "No" in the terminal nothing else fires: the turn ends as an interrupt (no Stop, no
#   PostToolUseFailure). So a posted approval notice starts needs-you-watch.py, which follows the
#   session transcript for the refusal Claude writes and runs --clear or --clear-tool (it reads
#   only appended lines, keeps no message text; see its header). "nowatch" in the switch file
#   turns it off: the notice then stays until you next type, or its 1-hour timeout.
# Runs after every tool call, so it must be cheap: with nothing waiting or showing it exits at once.
# Never breaks the session: every failure exits 0 quietly. It never holds Claude either: a
# PermissionRequest hook that waits delays Claude's own prompt until it exits.
# Sessions run by Aero are skipped: Aero posts its own banners for them, and a second one from
# Notify would only double it. Aero's sessions have AERO_WORKTREE_ID set and AERO_HOOK_SOCKET
# naming Aero's live socket; the socket check keeps a stale export elsewhere from silencing Notify.
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
cfg="$HOME/.config/notify"
on="$cfg/needs-you.on"
marks="$cfg/needs-you.sessions"
sid="${CLAUDE_CODE_SESSION_ID:-}"
input=""

# Aero's GUI self-test needs the screen: while its lock exists, Notify posts nothing at all.
selftest_lock="${NOTIFY_SELFTEST_LOCK:-/tmp/aero-selftest-$(id -u).lock}"
quiet() { [ -e "$selftest_lock" ]; }

# Aero banners only the Claude it launched itself, so only that one is skipped. A `claude` typed by
# hand in an Aero shell inherits the AERO_* variables but none of Aero's hooks: Notify covers it.
# Aero's own launch: AERO_SESSION=1 (newer Aero builds put it in their launch settings), or, on
# every build, the nearest `claude` ancestor started with `--settings` naming one of Aero's
# settings files (claude-hooks.json for rows, lane-settings.json, pr-run-settings.json; the
# self-test's usage-/rooms-test-settings.json). Only that process's command line is read, never
# its environment (Aero's hook token lives there and is never read).
# Only here: Aero.inAeroTerminal (Open session in Swift) keeps the worktree-id + socket rule.
aero_launched() {
  local p=$PPID i args
  for i in 1 2 3 4 5 6; do
    [ -n "$p" ] && [ "$p" -gt 1 ] || return 1
    # -ww: never truncated (a long settings path would be cut off without it).
    args="$(ps -ww -o args= -p "$p" 2>/dev/null)"
    # claude itself, or an npm install's node running claude-code's cli.js.
    if printf '%s' "$args" | grep -Eq '(^|[ /])claude( |$)|claude-code/cli\.m?js( |$)'; then
      aero_seen="claude pid $p, settings: $(printf '%s' "$args" | grep -Eo -- '--settings[ =]([^ ]| [^-])*' | sed -E 's#.*/##; s#^--settings[ =]##' | head -1)"
      # The --settings value only (it may hold spaces, e.g. Application Support; it ends at the next " -").
      printf '%s' "$args" | grep -Eq -- '--settings[ =]([^ ]| [^-])*/(claude-hooks|lane-settings|pr-run-settings|usage-test-settings|rooms-test-settings)\.json( |$)'
      return
    fi
    p="$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' ')"
  done
  return 1
}
aero_seen="no claude ancestor found"
# The pid of the nearest `claude` ancestor, or nothing.
claude_pid() {
  local p=$PPID i args
  for i in 1 2 3 4 5 6; do
    [ -n "$p" ] && [ "$p" -gt 1 ] || return 1
    args="$(ps -ww -o args= -p "$p" 2>/dev/null)"
    printf '%s' "$args" | grep -Eq '(^|[ /])claude( |$)|claude-code/cli\.m?js( |$)' && { echo "$p"; return 0; }
    p="$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' ')"
  done
  return 1
}
aero_marked() { [ -n "${AERO_WORKTREE_ID:-}" ] && { [ "${AERO_SESSION:-}" = 1 ] || aero_launched; }; }
# A crashed Aero leaves its socket's file behind: with its pid known, that process must still run.
aero_alive() { case "${AERO_HOOK_PID:-}" in ''|*[!0-9]*) return 0 ;; *) kill -0 "$AERO_HOOK_PID" 2>/dev/null ;; esac; }
in_aero() { aero_marked && [ -S "${AERO_HOOK_SOCKET:-}" ] && aero_alive; }

# Opt-in debug log: the word "debug" in the switch file writes each decision to needs-you.log.
note() { case "$(cat "$on" 2>/dev/null)" in *debug*) printf '%s %s %s\n' "$(date +%T)" "${sid:0:8}" "$*" >>"$cfg/needs-you.log" 2>/dev/null ;; esac; return 0; }
read_input() { input="$(cat 2>/dev/null || true)"; }
field() { printf '%s' "$input" | /usr/bin/python3 -I -c 'import json,sys; print(json.load(sys.stdin).get(sys.argv[1]) or "")' "$1" 2>/dev/null; }
# The session: from the environment, else from the hook's input (read once).
need_sid() { [ -n "$sid" ] || { [ -n "$input" ] || read_input; sid="$(field session_id)"; }; [ -n "$sid" ]; }
notify_bin() { command -v notify 2>/dev/null || echo /Applications/Notify.app/Contents/MacOS/notify; }
state() { /usr/bin/python3 -I "$here/needs-you-state.py" "$marks/${sid:0:8}.wait" "$@" 2>/dev/null; }
key() { local t a; t="$(field tool_name)"; [ -n "$t" ] || return 1; a="$(field agent_id)"; printf '%s|%s' "${a:-main}" "$t"; }

# The banner's hold in seconds: "hold=N" in the switch file, default 45, at most 300 (hooks.json
# gives PermissionRequest 330 s).
hold_seconds() {
  local h; h="$(tr ' ' '\n' <"$on" 2>/dev/null | sed -n 's/^hold=\([0-9][0-9]*\)$/\1/p' | tail -1)"
  h="${h:-45}"; [ "$h" -gt 300 ] && h=300; echo "$h"
}
# The session's terminal: the first ancestor with a controlling tty.
session_tty() {
  local p=$PPID t i
  for i in 1 2 3 4 5; do
    [ -n "$p" ] && [ "$p" -gt 1 ] || break
    t="$(ps -o tty= -p "$p" 2>/dev/null | tr -d ' ')"
    if [ -n "$t" ] && [ "$t" != "??" ]; then echo "/dev/$t"; return; fi
    p="$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' ')"
  done
}
# where: away | watching | elsewhere (notify presence's verdict), or nothing when it can't tell.
# "watching unsure": maybe not looking at this session (another terminal app in front than the one its
# environment names, an Aero in front of an Aero session, or a multiplexer).
# Callers act only on a definite answer: the banner holds only for "elsewhere" (and goes for either
# "watching"), and the notices that hold nothing back are skipped only for a plain "watching".
where() { /usr/bin/perl -e 'alarm 3; exec @ARGV' "$1" presence ${2:+--tty "$2"} 2>/dev/null | /usr/bin/python3 -I -c 'import json,sys; d=json.load(sys.stdin); v=d.get("verdict",""); print(v + " unsure" if v=="watching" and d.get("unsure") else v)' 2>/dev/null; }

# Asks on a banner while Claude's prompt is held back; prints Claude's decision for Allow or Deny.
ask_on_banner() {
  local nb="$1" tty="$2" hold="$3" k="$4" req out apid
  req="$(printf '%s' "$input" | SID="$sid" GROUP="needs-you-${sid:0:8}" HOLD="$hold" PID="$$" /usr/bin/python3 -I -c '
import json, os, sys
d = json.load(sys.stdin)
tool, ti = d.get("tool_name") or "a tool", d.get("tool_input") or {}
# Allow is offered only when the banner shows the whole request: one shown field (plus harmless
# ones), short, on one line. File writes and edits carry contents a banner cannot show: never.
shown_keys = ("command", "file_path", "url", "path", "pattern")
key = next((k for k in shown_keys if ti.get(k)), None)
what = str(ti.get(key)) if key else ""
rest = {k: v for k, v in ti.items() if k != key and k not in ("description", "timeout")}
whole = (key is not None and not rest and len(what) <= 240 and "\n" not in what
         and tool not in ("Write", "Edit", "MultiEdit", "NotebookEdit"))
flat = " ".join(what.split()) if what else json.dumps(ti, ensure_ascii=False)
if len(flat) > 240: flat = flat[:237] + "…"
folder = os.path.basename(d.get("cwd") or "")
who = " (a subagent)" if d.get("agent_id") else ""
msg = f"{tool}{who}: {flat}" if flat and flat != "{}" else f"{tool}{who}"
if not whole: msg += "\nOpen the session to see all of it."
details = json.dumps(ti, indent=1, ensure_ascii=False)
print(json.dumps({"title": "Claude needs your approval", "message": msg + (f"\n{folder}" if folder else ""),
                  "options": ["Allow", "Deny"] if whole else ["Deny"], "allow_text": False,
                  "details": details[:2000] if whole and len(details) > 120 else None,
                  "timeout": int(os.environ["HOLD"]), "group": os.environ["GROUP"] + "-ask-" + os.environ["PID"], "sound": True,
                  "session": {"id": os.environ["SID"]}, "open_session": True}))
' 2>/dev/null)" || return 0
  [ -n "$req" ] || return 0
  quiet && { note "PermissionRequest: no banner, Aero self-test started"; return 0; }
  out="$(mktemp -t needs-you)" || return 0
  local up="$marks/${sid:0:8}.banner.$$"; : >"$up"   # the reminder stays away while this is up
  # NOTIFY_PARENT_PID: if this hook dies, even by SIGKILL, notify ask takes the banner away itself.
  NOTIFY_PARENT_PID=$$ "$nb" ask "$req" >"$out" 2>/dev/null </dev/null &
  apid=$!
  # Esc (Claude ends this hook): the banner goes with it (a killed `notify ask` takes its question away).
  trap 'kill "$apid" 2>/dev/null; rm -f "$out" "$up"; exit 0' TERM HUP INT
  while kill -0 "$apid" 2>/dev/null; do
    sleep 1
    # Switched to this terminal meanwhile: withdraw the banner, let Claude's prompt show.
    case "$(where "$nb" "$tty")" in watching*) kill "$apid" 2>/dev/null; break ;; esac
  done
  wait "$apid" 2>/dev/null
  rm -f "$up"
  trap - TERM HUP INT
  note "banner ended: $(tr -d '\n' <"$out" 2>/dev/null)"
  case "$(/usr/bin/python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("answer","") if d.get("status")=="answered" else "")' "$out" 2>/dev/null)" in
    Allow)
      state done "$k" >/dev/null
      printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}' ;;
    Deny)
      state done "$k" >/dev/null
      printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"The person denied this from the Notify banner. Stop and wait for their next message.","interrupt":true}}}' ;;
  esac
  rm -f "$out"
}

# Starts the "No" watcher for this session (one per session; "nowatch" turns it off).
start_watcher() {
  case "$(cat "$on" 2>/dev/null)" in *nowatch*) return 0 ;; esac
  local tp; tp="$(field transcript_path)"; [ -n "$tp" ] || return 0
  nohup /usr/bin/python3 -I "$here/needs-you-watch.py" "$here/needs-you.sh" "$sid" "$tp" "$marks" "$(claude_pid)" \
    >/dev/null 2>&1 </dev/null &
  note "watching for a No"
}

# Banner answers for AskUserQuestion need notify 0.8 (multi-select).
can_answer() { "$1" --version 2>/dev/null | grep -Eq '^notify ([1-9][0-9]*\.|0\.([89]|[1-9][0-9]+)\.)'; }

# AskUserQuestion from the banner: the questions one after another, each with its choices and a
# reply box. Claude Code (seen in 2.1.351) shows its own question in the terminal while this hook
# runs and takes whichever answer comes first, so the banner may wait up to 5 minutes. It goes when
# the person switches to that terminal, answers there (PostToolUse) or says no (the watcher).
# Prints the answers only when every question got one. Returns 1 when the banner can't ask these
# questions at all, so the caller posts the plain notice instead.
answer_on_banner() {
  local nb="$1" tty="$2" k="$3" i=0 req out answers apid left up w withdrawn=""
  local end=$(( $(date +%s) + 300 )) group="needs-you-${sid:0:8}" helper="$here/needs-you-question.py"
  mkdir -p "$marks" || return 0
  out="$(mktemp -t needs-you)" || return 0
  answers="$(mktemp -t needs-you)" || { rm -f "$out"; return 0; }
  : >"$marks/${sid:0:8}"; : >"$marks/${sid:0:8}.question"
  up="$marks/${sid:0:8}.banner.$$"; : >"$up"
  apid=""
  trap 'kill "$apid" 2>/dev/null; rm -f "$out" "$answers" "$up"; exit 0' TERM HUP INT
  start_watcher
  while :; do
    left=$(( end - $(date +%s) ))
    req="$(printf '%s' "$input" | SID="$sid" GROUP="$group" /usr/bin/python3 -I "$helper" request "$i" "$left" 2>/dev/null)"
    if [ -z "$req" ] && [ "$i" = 0 ]; then
      trap - TERM HUP INT
      rm -f "$out" "$answers" "$up" "$marks/${sid:0:8}" "$marks/${sid:0:8}.question"
      return 1
    fi
    if [ -z "$req" ]; then
      # No question left: hand over the answers (the helper refuses an incomplete set).
      if printf '%s' "$input" | /usr/bin/python3 -I "$helper" decision "$answers" 2>/dev/null; then
        state done "$k" >/dev/null
        rm -f "$marks/${sid:0:8}" "$marks/${sid:0:8}.question"
        note "question: answered on the banner"
      fi
      break
    fi
    [ "$left" -gt 0 ] || break                              # out of time, questions left
    quiet && break
    [ -e "$marks/${sid:0:8}.question" ] || break            # cleared meanwhile: answered in the terminal
    NOTIFY_PARENT_PID=$$ "$nb" ask "$req" >"$out" 2>/dev/null </dev/null &
    apid=$!
    while kill -0 "$apid" 2>/dev/null; do
      sleep 1
      w="$(where "$nb" "$tty")"
      case "$w" in watching*) withdrawn="$w"; kill "$apid" 2>/dev/null; break ;; esac
    done
    wait "$apid" 2>/dev/null
    note "question $((i + 1)) ended: $(tr -d '\n' <"$out" 2>/dev/null | cut -c1-80)"
    /usr/bin/python3 -I "$helper" collect "$answers" <"$out" 2>/dev/null || break
    withdrawn=""                                            # answered all the same
    i=$((i + 1))
  done
  trap - TERM HUP INT
  rm -f "$out" "$answers" "$up"
  # Withdrawn unanswered, and not cleared meanwhile: the markers go, or they would hold back every later
  # notice. When it may not be this session they look at, the plain notice takes the banner's place.
  if [ -n "$withdrawn" ] && [ -e "$marks/${sid:0:8}.question" ]; then
    rm -f "$marks/${sid:0:8}" "$marks/${sid:0:8}.question"
    [ "$withdrawn" = watching ] || question_notice "$nb"
  fi
  return 0                                                  # asked: the caller posts no second notice
}

# A plan, and a question the banner can't answer: a readable notice with Open session, in the
# session's notice group, so the usual clearing takes it down.
question_notice() {
  local nb="$1" req
  [ "$(where "$nb" "$(session_tty)")" = watching ] && { note "question: no notice, watching"; return 0; }
  req="$(printf '%s' "$input" | SID="$sid" GROUP="needs-you-${sid:0:8}" /usr/bin/python3 -I -c '
import json, os, sys
d = json.load(sys.stdin)
tool, ti = d.get("tool_name"), d.get("tool_input") or {}
sys.stdout.reconfigure(encoding="utf-8")   # hooks may run without a UTF-8 locale
def short(t, n):
    t = " ".join(str(t).split())
    return t if len(t) <= n else t[:n - 1] + "…"
if tool == "AskUserQuestion":
    qs = [q for q in (ti.get("questions") or []) if isinstance(q, dict)]
    q = qs[0] if qs else {}
    title = "Claude has a question"
    msg = short(q.get("question") or "Claude is asking you something.", 200)
    labels = [short(o.get("label", ""), 40) for o in (q.get("options") or []) if isinstance(o, dict) and o.get("label")]
    if labels: msg += "\n" + " · ".join(labels)
    if len(qs) > 1: msg += f"\n(+{len(qs) - 1} more)"
else:
    title = "Claude has a plan for you to review"
    lines = [l.strip().lstrip("#").strip() for l in str(ti.get("plan") or "").splitlines()]
    msg = short(next((l for l in lines if l), "The plan is waiting in the terminal."), 200)
folder = os.path.basename(d.get("cwd") or "")
print(json.dumps({"title": title, "message": msg + (f"\n{folder}" if folder else ""),
                  "options": [], "allow_text": False, "timeout": 3600, "group": os.environ["GROUP"],
                  "sound": True, "session": {"id": os.environ["SID"]}, "open_session": True}, ensure_ascii=False))
' 2>/dev/null)"
  [ -n "$req" ] || return 0
  quiet && { note "question: no notice, Aero self-test started"; return 0; }
  mkdir -p "$marks" || return 0
  : >"$marks/${sid:0:8}"; : >"$marks/${sid:0:8}.question"
  nohup "$nb" ask "$req" >/dev/null 2>&1 </dev/null &
  note "question: notice posted"
  start_watcher
}

# Takes the notice away. A notice still being posted (the Notification hook runs async) can land
# after the first removal, so it is removed again twice, unless a newer notice was posted since.
take_down() {
  local m="$marks/${sid:0:8}"
  rm -f "$m" "$m.question"
  nohup /bin/sh -c '"$1" --remove "$2"; for d in 2 3; do sleep $d; [ -e "$3" ] && exit 0; "$1" --remove "$2"; done' \
    _ "$(notify_bin)" "needs-you-${sid:0:8}" "$m" >/dev/null 2>&1 </dev/null &
}
# Nothing of this session waiting or showing? Then there is nothing to do (the cheap exit).
idle() { [ ! -f "$marks/${sid:0:8}.wait" ] && [ ! -f "$marks/${sid:0:8}" ]; }

case "${1:-}" in
  --mark-tool)
    [ -f "$on" ] || exit 0
    in_aero && { note "PermissionRequest: skipped, an Aero session"; exit 0; }
    read_input; need_sid || exit 0
    k="$(key)" || exit 0
    state add "$k" >/dev/null
    if [ -n "${AERO_WORKTREE_ID:-}" ]; then note "PermissionRequest: waiting $k (an Aero shell, but not Aero's launch: ${aero_seen:-not checked})"
    else note "PermissionRequest: waiting $k"; fi
    quiet && { note "PermissionRequest: no banner, Aero self-test running"; exit 0; }
    case "$k" in *"|AskUserQuestion"|*"|ExitPlanMode")
      nb="$(notify_bin)"; "$nb" --version 2>/dev/null | grep -q '(api 1)' || exit 0
      # "hold=0" turns banner answers off, for questions too.
      case "$k" in *"|AskUserQuestion")
        if [ "$(hold_seconds)" -gt 0 ] && can_answer "$nb"; then
          tty="$(session_tty)"
          if [ "$(where "$nb" "$tty")" = elsewhere ]; then answer_on_banner "$nb" "$tty" "$k" && exit 0; fi
        fi ;;
      esac
      question_notice "$nb"; exit 0 ;;
    esac
    hold="$(hold_seconds)"; [ "$hold" -gt 0 ] || exit 0
    nb="$(notify_bin)"; "$nb" --version 2>/dev/null | grep -q '(api 1)' || exit 0
    tty="$(session_tty)"
    w="$(where "$nb" "$tty")"
    [ "$w" = elsewhere ] || { note "PermissionRequest: no banner (${w:-unknown}; tty ${tty:-none})"; exit 0; }
    note "PermissionRequest: banner, hold ${hold}s"
    ask_on_banner "$nb" "$tty" "$hold" "$k"
    exit 0 ;;
  --clear-tool|--clear-agent)
    if [ -n "$sid" ]; then idle && exit 0; read_input; else need_sid || exit 0; idle && exit 0; fi
    if [ "$1" = --clear-tool ]; then k="$(key)" || exit 0; left="$(state done "$k")"
    else a="$(field agent_id)"; [ -n "$a" ] || exit 0; left="$(state agent "$a")"; fi
    [ "$left" = 0 ] && [ -f "$marks/${sid:0:8}" ] && take_down
    exit 0 ;;
  --clear|--start|--end)
    if [ -z "$sid" ]; then need_sid || exit 0; fi
    if ! idle; then
      rm -f "$marks/${sid:0:8}.wait" "$marks/${sid:0:8}.question"
      [ -f "$marks/${sid:0:8}" ] && take_down
    fi
    [ -d "$marks" ] || exit 0
    case "$1" in
      # SessionEnd: this session's lock and banner files go too.
      --end) rm -f "$marks/${sid:0:8}.wait.lock" "$marks/${sid:0:8}.watch.lock" "$marks/${sid:0:8}".banner.* ;;
      # SessionStart: sweep what sessions that ended without SessionEnd (a crash, a kill) left: any
      # file a week untouched. Locks in use are touched on every use (the watcher each second, the
      # state lock on each open). A session waiting at one prompt for over a week loses its marker
      # and lines: its next notice still comes, the reminder just won't be taken down by itself.
      --start) find "$marks" -type f -mtime +7 -delete 2>/dev/null ;;
    esac
    exit 0 ;;
esac

[ -f "$on" ] || exit 0                                            # off: nothing else runs
in_aero && { note "Notification: skipped, an Aero session"; exit 0; }   # Aero banners it
quiet && { note "Notification: skipped, Aero self-test running"; exit 0; }
read_input
kind="$(field notification_type)"
want="$(cat "$on" 2>/dev/null)"; [ -n "$want" ] || want="approvals"
case "$kind" in
  permission_prompt) case "$want" in *approval*) ;; *) exit 0 ;; esac ;;
  idle_prompt)       case "$want" in *idle*) ;; *) exit 0 ;; esac ;;
  *) exit 0 ;;
esac
need_sid || exit 0
nb="$(notify_bin)"
"$nb" --version 2>/dev/null | grep -q '(api 1)' || exit 0

# A banner of this session is up (its hook still runs): it already asks; no second notice.
for f in "$marks/${sid:0:8}".banner.*; do
  [ -e "$f" ] && kill -0 "${f##*.}" 2>/dev/null && { note "Notification: skipped, a banner is up"; exit 0; }
done
# A question notice of this session is up (AskUserQuestion, ExitPlanMode): it says more already.
[ -e "$marks/${sid:0:8}.question" ] && [ -e "$marks/${sid:0:8}" ] && { note "Notification: skipped, a question notice is up"; exit 0; }
# Looking at this session's terminal already: no reminder needed.
[ "$(where "$nb" "$(session_tty)")" = watching ] && exit 0
mkdir -p "$marks" || exit 0
# The marker first, then the check: an approval racing this hook either sees the marker and takes
# the notice down, or ran before the check and this hook says nothing.
: >"$marks/${sid:0:8}"
if [ "$kind" = permission_prompt ] && [ "$(state count)" = 0 ]; then
  rm -f "$marks/${sid:0:8}"; exit 0                               # answered already
fi

group="needs-you-${sid:0:8}"
req="$(printf '%s' "$input" | SID="$sid" GROUP="$group" /usr/bin/python3 -I -c '
import json, os, sys
d = json.load(sys.stdin)
kind = d.get("notification_type", "")
title = "Claude needs your approval" if kind == "permission_prompt" else "Claude is waiting for you"
msg = (d.get("message") or "").strip() or "This session is waiting for you."
folder = os.path.basename(d.get("cwd") or "")
print(json.dumps({"title": title, "message": msg + (f"\n{folder}" if folder else ""),
                  "options": [], "allow_text": False, "timeout": 3600, "group": os.environ["GROUP"],
                  "sound": True, "session": {"id": os.environ["SID"]}, "open_session": True}))
' 2>/dev/null)"
[ -n "$req" ] || { rm -f "$marks/${sid:0:8}"; exit 0; }
# The self-test may have started while this hook ran (presence, python): check again just before posting.
quiet && { rm -f "$marks/${sid:0:8}"; note "Notification: skipped, Aero self-test started"; exit 0; }
# Detach, so the notice outlives this hook process.
nohup "$nb" ask "$req" >/dev/null 2>&1 </dev/null &
note "Notification: $kind notice posted"
# A "No" in the terminal fires no hook: watch the transcript for it (one watcher per session).
[ "$kind" = permission_prompt ] && start_watcher
exit 0
