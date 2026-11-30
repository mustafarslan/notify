#!/usr/bin/env python3
"""mcp_check.py <notify binary> — drives `notify mcp` over stdio like an MCP client would."""
import json, subprocess, sys, threading, time, queue

p = subprocess.Popen([sys.argv[1], "mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1)
q = queue.Queue()
threading.Thread(target=lambda: [q.put(json.loads(l)) for l in p.stdout], daemon=True).start()
def send(m): p.stdin.write(json.dumps(m) + "\n"); p.stdin.flush()
def wait_id(i, t=30):
    end = time.time() + t; seen = []
    while time.time() < end:
        try: m = q.get(timeout=end - time.time())
        except queue.Empty: break
        if m.get("id") == i: return m, seen
        seen.append(m)
    return None, seen
ok = lambda c, what: print(("ok   " if c else "FAIL ") + what)

send({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "check", "version": "0"}}})
m, _ = wait_id(1); ok(m and m["result"]["serverInfo"]["name"] == "notify", "initialize")
send({"jsonrpc": "2.0", "method": "notifications/initialized"})
send({"jsonrpc": "2.0", "id": 2, "method": "tools/list"})
m, _ = wait_id(2); ok(m and sorted(t["name"] for t in m["result"]["tools"]) == ["ask", "notify"], "tools/list: ask, notify")
send({"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "notify", "arguments": {"title": "MCP check", "message": "plain notice from notify mcp", "timeout": 5, "group": "mcp-check-plain"}}})
m, _ = wait_id(3); ok(m and not m["result"]["isError"] and "shown" in m["result"]["content"][0]["text"], "notify tool")
send({"jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": {"name": "ask", "arguments": {"title": "MCP check", "message": "times out in 5 s, no click", "options": ["A", "B"], "timeout": 5}}})
m, _ = wait_id(4, 30); ok(m and json.loads(m["result"]["content"][0]["text"])["status"] == "timeout", "ask: timeout comes back as status timeout")
send({"jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": {"name": "ask", "arguments": {"title": "MCP cancel check", "message": "cancelled by the client in 3 s", "options": ["A"], "timeout": 120}}})
time.sleep(3); send({"jsonrpc": "2.0", "method": "notifications/cancelled", "params": {"requestId": 5, "reason": "test"}})
m, _ = wait_id(5, 8); ok(m is None, "cancelled call gets no response")
gone = subprocess.run(["osascript", sys.argv[2] if len(sys.argv) > 2 else "/dev/null", "MCP cancel check"], capture_output=True, text=True).stdout.strip()
ok(gone == "NOTFOUND", f"cancelled question left the screen ({gone})")
send({"jsonrpc": "2.0", "id": 6, "method": "tools/call", "params": {"name": "nope", "arguments": {}}})
m, _ = wait_id(6); ok(m and m.get("error", {}).get("code") == -32602, "unknown tool is an error")
send({"jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": {"name": "ask", "arguments": {"options": ["x"]}}})
m, _ = wait_id(7); ok(m and m["result"]["isError"], "bad ask arguments: isError, server keeps running")
send({"jsonrpc": "2.0", "id": 8, "method": "tools/call", "params": {"name": "ask", "_meta": {"progressToken": "t8"}, "arguments": {"title": "MCP progress check", "message": "waits 70 s, no click", "options": ["A"], "timeout": 70}}})
m, seen = wait_id(8, 100)
prog = [s for s in seen if s.get("method") == "notifications/progress" and s["params"]["progressToken"] == "t8"]
ok(m and json.loads(m["result"]["content"][0]["text"])["status"] == "timeout" and len(prog) >= 1, f"progress pings while waiting ({len(prog)} in 70 s)")
p.stdin.close(); p.wait(timeout=10)
# A plain notice stays in Notification Center by design: the check takes its own away.
subprocess.run([sys.argv[1], "--remove", "mcp-check-plain"], capture_output=True, timeout=30)
