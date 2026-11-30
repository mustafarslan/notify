"""needs-you-watch.py HOOK SID TRANSCRIPT MARKS CLAUDE_PID — takes the "Claude needs you" notice
down after a "No" in the terminal.

After a "No" no hook fires (the turn ends as an interrupt: no Stop, no PostToolUseFailure), so the
notice would stay until the next prompt. Claude does write the refusal to the session transcript,
so this watcher, started by needs-you.sh when it posts the notice, follows that file:
  - "[Request interrupted by user for tool use]" (the turn ended) → needs-you.sh --clear
  - a refused tool_result (is_error, "The user doesn't want to proceed with this tool use", a "No"
    with feedback, where the turn goes on) → needs-you.sh --clear-tool for that tool
Privacy: it acts only on lines appended after it starts. At start it reads the last TAIL bytes
once, only to learn the names of the latest tool calls (the call is written before the prompt).
It skips lines longer than MAX_LINE without parsing them, and from a parsed line looks only at the
entry type, tool_use ids and names, the is_error flag and whether a text starts with one of the
two markers. It keeps no message text (only tool ids and names) and logs nothing.
One watcher per session (an exclusive lock on MARKS/<sid8>.watch.lock). It exits when the notice is
gone (any other hook took it down, SessionEnd included), when the switch file is removed or names
kinds without "approvals", when claude exits, when the plugin's hook script is gone, or after CAP
seconds (the notice's own timeout).
Never raises: any error ends it quietly.
"""
import fcntl, json, os, subprocess, sys, time

MAX_LINE = 64 * 1024
TAIL = 256 * 1024
CAP = 3600
REFUSED = "The user doesn't want to proceed with this tool use"
INTERRUPTED = "[Request interrupted by user for tool use]"


def texts(content):
    """The text pieces of a message's content (a string or a list of blocks)."""
    if isinstance(content, str):
        yield content
    elif isinstance(content, list):
        for b in content:
            if isinstance(b, dict) and b.get("type") == "text" and isinstance(b.get("text"), str):
                yield b["text"]


def scan(entry, names, act=True):
    """('clear', None), ('tool', name) or None for one transcript entry. With act=False it only
    learns tool names."""
    if not isinstance(entry, dict):
        return None
    msg = entry.get("message")
    content = msg.get("content") if isinstance(msg, dict) else None
    kind = entry.get("type")
    if kind == "assistant" and isinstance(content, list):
        for b in content:
            if isinstance(b, dict) and b.get("type") == "tool_use":
                i, n = b.get("id"), b.get("name")
                if isinstance(i, str) and isinstance(n, str):
                    names[i] = n
        return None
    if kind != "user" or not act:
        return None
    for t in texts(content):
        if t.startswith(INTERRUPTED):
            return ("clear", None)
    if isinstance(content, list):
        for b in content:
            if isinstance(b, dict) and b.get("type") == "tool_result" and b.get("is_error"):
                c = b.get("content")
                if any(t.startswith(REFUSED) for t in texts(c)):
                    n = names.get(b.get("tool_use_id"))
                    if n:
                        return ("tool", n)
    return None


def alive(pid):
    if pid <= 1:
        return True                  # unknown: the other exits still apply
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def run_hook(hook, sid, arg, stdin):
    env = dict(os.environ, CLAUDE_CODE_SESSION_ID=sid)
    subprocess.run(["/bin/bash", hook, arg], input=stdin.encode(), env=env,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=30)


def main():
    hook, sid, path, marks, cpid = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], int(sys.argv[5] or 0)
    s8 = sid[:8]
    marker = os.path.join(marks, s8)
    switch = os.path.join(os.path.dirname(marks), "needs-you.on")
    lockpath = os.path.join(marks, s8 + ".watch.lock")
    lock = open(lockpath, "a")
    # A watcher that just saw the notice go may still hold the lock for a moment: wait that out.
    for _ in range(20):
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            break
        except OSError:
            time.sleep(0.1)
    else:
        return                       # a watcher of this session runs already
    if not path.endswith(".jsonl") or not os.path.isfile(path):
        return
    names, buf, skipping = {}, b"", False
    f = open(path, "rb")
    # The tool call was written before the prompt (and this watcher): learn the tool names of
    # the last tool_use ids from the tail. Nothing in it is acted on.
    end = f.seek(0, os.SEEK_END)
    if end:
        f.seek(max(0, end - TAIL))
        tail = f.read(end - f.tell()).split(b"\n")
        for line in tail[1 if end > TAIL else 0:]:
            if 0 < len(line) <= MAX_LINE and b'"tool_use"' in line:
                try:
                    scan(json.loads(line), names, act=False)
                except ValueError:
                    pass
    ino = os.fstat(f.fileno()).st_ino
    start = time.monotonic()
    while time.monotonic() - start < CAP:
        time.sleep(1)
        if not os.path.exists(marker) or not os.path.exists(hook) or not alive(cpid):
            return
        try:
            want = open(switch).read()
        except OSError:
            return
        if want.strip() and "approval" not in want:
            return
        try:
            os.utime(lockpath)       # in use: the hook's sweep of old *.lock files leaves it alone
            st = os.stat(path)
        except OSError:
            return
        if st.st_ino != ino or st.st_size < f.tell():
            f.close()                # replaced or cut: follow the new file from its end
            f = open(path, "rb")
            f.seek(0, os.SEEK_END)
            ino, buf, skipping = os.fstat(f.fileno()).st_ino, b"", False
        chunk = f.read(4 * MAX_LINE)
        while chunk:
            buf += chunk
            while True:
                nl = buf.find(b"\n")
                if nl < 0:
                    if len(buf) > MAX_LINE:
                        buf, skipping = b"", True   # too long: drop it up to its end
                    break
                line, buf = buf[:nl], buf[nl + 1:]
                if skipping:
                    skipping = False
                    continue
                if len(line) > MAX_LINE:
                    continue
                try:
                    hit = scan(json.loads(line), names)
                except ValueError:
                    continue
                if hit and hit[0] == "clear":
                    run_hook(hook, sid, "--clear", "")
                    return
                if hit:
                    run_hook(hook, sid, "--clear-tool", json.dumps({"session_id": sid, "tool_name": hit[1]}))
                    if not os.path.exists(marker):
                        return
            chunk = f.read(4 * MAX_LINE)


if __name__ == "__main__":
    try:
        main()
    except Exception:
        pass
