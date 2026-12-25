# Using notify

```bash
notify --title "Merge #123?" --message "Approved, CI green." \
       --actions "Details…,Merge,Not yet" --sender-name pr-pulse --sender-image ~/logo.png \
       --group q --timeout 300 --json
# {"activationType":"actionClicked","activationValue":"Merge","activationValueIndex":1}

notify --title pr-pulse --message "PR #123 announced"   # plain notice; stays in Notification Center
notify --remove q                                       # takes away the notice in group q
notify doctor [--json]                                  # permission, style, login item, sender style
notify --version                                        # notify 0.8.1 (api 1)
```

- **`activationType`** is one of:
  - `actionClicked` (with `activationValue` and `activationValueIndex`)
  - `replied` (with `--reply "placeholder"`)
  - `closed`
  - `timeout`
  - `contentsClicked`
  - `removed`
- **Flags from alerter still work**, so an alerter script only changes the binary name:
  `--subtitle`, `--close-label`, `--dropdown-label`, `--app-icon` (shown as the thumbnail) and
  `--sound default`.
- **What happens to notices:**
  - A **question** (one with buttons or a reply) goes away once it's answered, times out, or its
    command is killed. If its reply box is open at that moment, macOS keeps the banner on screen. An
    answer sent from it doesn't reach the caller; for 10 minutes Notify tells you so and shows what you
    typed. For that time a silent "This question has ended" entry stays in Notification Center.
  - A **plain notice** stays in Notification Center.
  - A new notice in the same `--group` replaces the old one.
- **Exit codes:** 0 for an answer, 2 for bad arguments, 3 when Notify.app is unavailable, 4 for
  an error from macOS.

### For agents: `notify ask`

One JSON request in, one JSON answer out. It **exits 0 for every human outcome**, so a Claude
Code session can run it in the background and be woken with the answer:

```bash
notify ask '{"title":"Deploy?","message":"Build 412 is green.","options":["Deploy","Not yet"],
             "details":"3 migrations…","timeout":1800,"sender":{"name":"release-skill"}}'
# {"status":"answered","answer":"Deploy","index":0,"session":"…"}
```

- **`status`** is one of `answered` (with `answer` and `index`), `typed`, `closed`, `timeout`,
  `opened_session` or `removed`.
- **Options:** up to 10. Commas are fine.
- **Several answers** (`"multi": true`): the body lists the options by number. Reply `1,3`, or press **Choose…** for
  checkboxes and an "Other" field (⌘↩ sends). The answer adds `answers` (labels, any "Other" text last) and `indices`;
  `answer` holds the labels joined with ", ". Text that isn't a list of numbers is asked for once more, then handed over
  as `typed` (with `"allow_text": true` it is handed over at once).
- **Details…** swaps in the longer text, with the same answers and Back.
- **Open session**, or a click on the body of the notification, brings the asking Claude session forward. The session comes from `session.id`, else
  `CLAUDE_CODE_SESSION_ID`.

  | Where the session runs | What comes forward |
  |---|---|
  | Terminal.app | its window and tab |
  | VS Code | the window that has its folder open (or a new one for that folder), not one terminal inside it |
  | Claude desktop and other apps (iTerm2, Ghostty, Warp: untested) | the app, not one tab or conversation |
  | [Aero](https://github.com/mustafarslan/aero) | the Aero that runs it, with the asking worktree selected (a worktree's main shell; elsewhere only Aero) |
  | in the background | a new Terminal window with `claude attach` |

  `opened_session` means something actually came forward. If nothing could, the question comes back without the button.
- **Resume session** is offered when `session.id` names a session that has ended (never the one `notify ask` runs in). It
  runs `claude --resume <id>` in Terminal, in that session's directory.
- **New session** is offered for `"session": {"new_in": "/dir"}`. It runs `claude` there, with no prompt and no flags.
- Both launch buttons show the directory, need an unlocked Mac, and appear only for a directory Claude Code already has
  a history for. A click runs `claude` in that directory, with its project settings and hooks.
- **Input:** the request can also come from `--file PATH` or stdin.

### Customization

- **`--sound NAME`** (or `"sound": "Glass"`): a named system sound instead of the default.
- **`--level passive|active|time-sensitive`:**
  - `passive` notices arrive quietly, and a question can't be passive;
  - `time-sensitive` breaks through Focus only in a Developer ID build with that permission.
    Otherwise it is shown as active.
- **Caller profiles** in `~/.config/notify/profiles/<id>.json`, used with `--profile ID` or
  `"profile"`:

  ```json
  {"sender": {"name": "pr-pulse", "image": "~/logo.png"}, "sound": "Glass", "level": "active", "timeout": 300}
  ```

  Anything the call states itself wins.

## MCP server (for other apps)

`notify mcp` is a stdio MCP server with two tools:
- **`ask`:** the same fields and answer as `notify ask`. It waits for the person and sends a
  progress notification every minute, so a client's idle timeout doesn't end it. A cancelled call
  takes its question off the screen.
- **`notify`:** a plain notice.

It's for MCP apps that can't run a background shell, such as Claude Desktop or Cursor. Inside
Claude Code, `notify ask` in the background is better. Add it to an app's MCP config:

```json
{"mcpServers": {"notify": {"command": "/Applications/Notify.app/Contents/MacOS/notify", "args": ["mcp"]}}}
```
