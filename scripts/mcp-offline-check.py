#!/usr/bin/env python3
"""mcp-offline-check.py <notify binary> — drives `notify mcp` over stdio with no Notify.app reachable
(NOTIFY_SOCKET and NOTIFY_APP point at nothing), so nothing can be posted. Checks the protocol and
that a question that can't be shown is an MCP tool error, not a "closed" answer. Exits 1 on a failure.
Run by scripts/check.sh; scripts/live/mcp_check.py (check.sh --live) covers the paths that post."""
import json, os, queue, subprocess, sys, tempfile, threading

tmp = tempfile.mkdtemp()
env = dict(os.environ, NOTIFY_SOCKET=os.path.join(tmp, "none.sock"), NOTIFY_APP=os.path.join(tmp, "None.app"))
# No session: otherwise `ask` looks it up with the real `claude agents`, which tests never run.
for k in [k for k in env if k.startswith("AERO_") or k.startswith("CLAUDE_CODE_SESSION")]:
    del env[k]
p = subprocess.Popen([sys.argv[1], "mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1, env=env)
q = queue.Queue()
threading.Thread(target=lambda: [q.put(json.loads(l)) for l in p.stdout], daemon=True).start()
fails = 0


def send(m):
    p.stdin.write(json.dumps(m) + "\n"); p.stdin.flush()


def call(i, method, params=None, t=20):
    send({"jsonrpc": "2.0", "id": i, "method": method, **({"params": params} if params is not None else {})})
    try:
        while True:
            m = q.get(timeout=t)
            if m.get("id") == i:
                return m
    except queue.Empty:
        return None


def ok(cond, what):
    global fails
    if not cond:
        fails += 1
    print(("ok   " if cond else "FAIL ") + what)


m = call(1, "initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "offline", "version": "0"}})
ok(m and m["result"]["serverInfo"]["name"] == "notify", "initialize")
send({"jsonrpc": "2.0", "method": "notifications/initialized"})
m = call(2, "ping"); ok(m and m.get("result") == {}, "ping")
m = call(3, "tools/list"); ok(m and sorted(t["name"] for t in m["result"]["tools"]) == ["ask", "notify"], "tools/list")
m = call(4, "tools/call", {"name": "nope", "arguments": {}}); ok(m and m.get("error", {}).get("code") == -32602, "unknown tool")
m = call(5, "tools/call", {"name": "ask", "arguments": {"options": ["x"]}}); ok(m and m["result"]["isError"], "ask without message: isError")
m = call(6, "tools/call", {"name": "ask", "arguments": {"message": "m", "options": ["x"], "timeout": 5}})
ok(m and m["result"]["isError"] and "Notify.app" in m["result"]["content"][0]["text"],
   "ask with Notify.app unavailable: a tool error, not status closed")
m = call(7, "tools/call", {"name": "notify", "arguments": {"message": "m"}})
ok(m and m["result"]["isError"], "notify with Notify.app unavailable: isError")
m = call(8, "bogus/method"); ok(m and m.get("error", {}).get("code") == -32601, "unknown method")
m = call(9, "ping"); ok(m and m.get("result") == {}, "server still answers after errors")
p.stdin.close()
try:
    p.wait(timeout=10); ok(p.returncode == 0, "stdin closed: exits 0")
except subprocess.TimeoutExpired:
    p.kill(); ok(False, "stdin closed: exits 0")
print(f"ok: mcp offline checks passed" if fails == 0 else f"{fails} mcp offline checks failed")
sys.exit(1 if fails else 0)
