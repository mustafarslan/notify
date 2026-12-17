---
name: ask
description: Ask the person a question through a native macOS notification (Notify.app) and get the answer back as JSON, without blocking this session. Use when an agent, skill, plugin or session needs a decision or a short typed answer from the person while they may be away from the terminal - "ask me via notification", "notify me and wait for my answer", "/notify:ask" - or when a long task needs a go/no-go. Not for plain status updates.
allowed-tools: Bash(notify ask *), Bash(notify --remove *), Bash(notify doctor*), Bash(/Applications/Notify.app/Contents/MacOS/notify *)
---

# Ask through a notification

`notify ask` shows a native macOS notification and prints the person's answer as one JSON line.
**Always run it with the Bash tool's `run_in_background: true`.** You keep working, and this
session is woken with the answer when they reply. Never run it in the foreground, because that
blocks the session until they answer.

## 1. Check once per session

Run `notify doctor`. If `notify` is missing, or the permission isn't `authorized`, say in one
line: "Notify isn't set up: run `notify setup`". Then ask in the chat instead. If the style isn't
`alert`, warn that the question slides away after a few seconds.

## 2. Ask

Pass one JSON request as the single argument, in single quotes. The command then stays one simple
call:

```bash
notify ask '{"title": "Deploy to staging?", "message": "Build 412 is green. 3 migrations.", "options": ["Deploy", "Not yet"], "details": "Migrations: …", "timeout": 1800, "sender": {"name": "release-skill"}}'
```

**Fields** (only `message` is required):

| Field | What it does |
|---|---|
| `title` | Short, the question itself. Defaults to the sender name, else "Question" |
| `message` | 1–3 short lines: the facts needed to decide |
| `options` | Up to 10 answers, in order. Commas are fine. Don't use "Details…", "Open session" or "Back" |
| `multi` | `true` lets them pick several `options`: checkboxes behind "Choose…", or numbers like `1,3` in the reply box |
| `allow_text` | `true` adds a reply box. Default: `true` when there are no options |
| `details` | Longer text, shown when they pick "Details…" (it's listed first, so a stray click never answers) |
| `timeout` | Seconds before it gives up (`0` = never). Use a real value: 300–3600 |
| `sender` | `{"name": "<your plugin or skill>", "image": "<png path>"}`: who is asking |
| `group` | A new question with the same group replaces the old one |
| `sound` | `true`, `false`, or a sound name such as `"Glass"` |
| `level` | `"active"` (default) or `"timeSensitive"` (breaks through Focus in Developer ID builds) |
| `profile` | A caller profile in `~/.config/notify/profiles/<id>.json`: sender, sound, level, timeout |
| `session` | `{"id": "…"}` offers Open (or, for an ended session, Resume); `{"new_in": "/dir"}` offers New session in a directory Claude has worked in |
| `open_session` | Defaults to `true`: offers "Open session", which brings this session's Terminal forward (in an Aero session: Aero) |

If a request can't be written as one quoted argument, write it to a file and run
`notify ask --file /path/req.json`.

## 3. Read the answer

When the background task finishes, read its output: one JSON line. **Exit 0 for every answer**:

| `status` | Meaning | What to do |
|---|---|---|
| `answered` | They picked an option: `answer`, plus `index` into your `options` | Act on it |
| `typed` | They typed `answer` | Act on it |
| `answered` with `multi` | `answers` (labels, any "Other" text last) and `indices` | Act on all of them |
| `closed` | They closed it without answering | Don't act. Ask in the chat, or wait |
| `timeout` | No answer in time | Don't act. Say so in one line |
| `opened_session` | They clicked "Open session" and are coming to this terminal | Ask your question in the chat |
| `removed` | It was replaced or removed | Don't act |

A non-zero exit means Notify itself failed: 2 for a bad request (fix it), 3 when Notify.app
isn't available, 4 when macOS refused. Say what happened, then ask in the chat.

## Rules

- **One question at a time per session.** Don't stack several notices. Use `group` to replace one.
- **Never treat a timeout or close as a yes.**
- **Keep it short:** a title, 1–3 lines, clear options. Long context goes in `details`.
- Don't ask through a notification for anything the person is already looking at in the chat.
