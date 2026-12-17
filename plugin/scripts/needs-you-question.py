# needs-you-question.py — the banner side of Claude's AskUserQuestion, for needs-you.sh.
#   request I SECONDS  < hook input   the `notify ask` request for question I (nothing: no such one)
#   collect ANSWERS    < ask result   appends the answer; exit 1 when the person didn't answer
#   decision ANSWERS   < hook input   the hook's reply that hands Claude all the answers
import json
import os
import sys

sys.stdout.reconfigure(encoding="utf-8")   # hooks may run without a UTF-8 locale
sys.stdin.reconfigure(encoding="utf-8")


def questions(tool_input):
    qs = tool_input.get("questions")
    ok = isinstance(qs, list) and all(isinstance(q, dict) and q.get("question") for q in qs)
    return qs if ok else []


def askable(q):
    """Whether `notify ask` accepts these options (its limit and reserved labels)."""
    reserved = {"Back", "Details…", "Open session", "Resume session"}
    labels = [str(o.get("label") or "") for o in q.get("options") or [] if isinstance(o, dict)]
    return len(labels) <= 10 and all(x.strip() and x not in reserved for x in labels)


def request(index, seconds):
    data = json.load(sys.stdin)
    qs = questions(data.get("tool_input") or {})
    if index >= len(qs) or not all(askable(q) for q in qs):
        return
    q = qs[index]
    options = [o for o in q.get("options") or [] if isinstance(o, dict) and o.get("label")]
    labels = [str(o["label"]) for o in options]
    title = "Claude asks" + (f" ({index + 1}/{len(qs)})" if len(qs) > 1 else "")
    folder = os.path.basename(data.get("cwd") or "")
    details = "\n".join(f"{o['label']}: {o['description']}" for o in options if o.get("description"))
    print(json.dumps({
        "title": title, "message": str(q["question"]) + (f"\n{folder}" if folder else ""),
        "options": labels, "multi": bool(q.get("multiSelect")) and bool(labels), "allow_text": True,
        "reply_placeholder": "Numbers like 1,3, or your own answer" if q.get("multiSelect") else "Your own answer…",
        "details": f"{q['question']}\n{details}" if details else None,
        "timeout": seconds, "group": os.environ["GROUP"], "sound": index == 0,
        "session": {"id": os.environ["SID"]}, "open_session": True}, ensure_ascii=False))


def collect(path):
    result = json.load(sys.stdin)
    answer = result.get("answer")
    if result.get("status") not in ("answered", "typed") or not isinstance(answer, str) or not answer.strip():
        sys.exit(1)
    with open(path, "a", encoding="utf-8") as f:
        f.write(json.dumps(answer, ensure_ascii=False) + "\n")


def decision(path):
    tool_input = json.load(sys.stdin).get("tool_input") or {}
    qs = questions(tool_input)
    with open(path, encoding="utf-8") as f:
        answers = [json.loads(line) for line in f if line.strip()]
    if not qs or len(answers) != len(qs):
        sys.exit(1)                        # never a half-answered set
    updated = dict(tool_input, answers={q["question"]: a for q, a in zip(qs, answers)})
    print(json.dumps({"hookSpecificOutput": {"hookEventName": "PermissionRequest",
                      "decision": {"behavior": "allow", "updatedInput": updated}}}, ensure_ascii=False))


mode = sys.argv[1]
if mode == "request":
    request(int(sys.argv[2]), int(sys.argv[3]))
elif mode == "collect":
    collect(sys.argv[2])
elif mode == "decision":
    decision(sys.argv[2])
