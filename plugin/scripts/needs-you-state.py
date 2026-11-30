"""needs-you-state.py WAIT_FILE OP [KEY] — the waiting requests of one session, under a lock.

The file holds one line per request waiting for approval: "<agent_id or main>|<tool_name>".
Several hook processes can run at once (a subagent's and the main agent's), so every change takes
an exclusive lock on WAIT_FILE.lock and rewrites the file whole.
  add KEY      a PermissionRequest: one more waiting request
  done KEY     a PostToolUse/Failure: requests with that key ran (one agent waits on one prompt
               per tool at a time, so all such lines go, stale ones from a deny included)
  agent AGENT  a SubagentStop: that subagent waits on nothing any more
  count        how many requests wait
Prints how many requests are left waiting. Never raises: on any error prints nothing.
"""
import fcntl, os, sys


def main():
    path, op = sys.argv[1], sys.argv[2]
    arg = sys.argv[3] if len(sys.argv) > 3 else ""
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path + ".lock", "a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        os.utime(lock.fileno())   # in use: SessionStart's sweep of week-old files leaves it alone
        try:
            lines = [l for l in open(path).read().splitlines() if l.strip()]
        except FileNotFoundError:
            lines = []
        before = list(lines)
        if op == "add" and arg:
            lines.append(arg)
        elif op == "done":
            lines = [l for l in lines if l != arg]
        elif op == "agent":
            lines = [l for l in lines if l.split("|", 1)[0] != arg]
        if lines != before:
            if lines:
                tmp = path + ".tmp"
                with open(tmp, "w") as f:
                    f.write("".join(l + "\n" for l in lines))
                os.replace(tmp, path)
            else:
                try: os.unlink(path)
                except FileNotFoundError: pass
        print(len(lines))


if __name__ == "__main__":
    try:
        main()
    except Exception:
        pass
