# Notify

Native macOS notifications for scripts, Claude Code plugins, skills, mods and agents. A
notification can have buttons, an answer menu and a reply box. `notify` waits for the answer and
prints it as JSON. It's a replacement for `alerter`, whose question banners sometimes froze on
screen with no buttons and no way to close them.

- **One app, one permission.** Install Notify once and allow it once. Every caller uses it with
  no setup of its own.
- **Callers say who they are.** With `--sender-name` and `--sender-image`, a notice shows which
  plugin or agent it's from.
- **Apple's current notification API.** It uses `UNUserNotificationCenter` and shows in
  Notification Center like any app's notices. It has no Dock icon and no menu bar: it runs in the
  background.

## Install

Needs macOS 15 or later, on Apple silicon or Intel. One command:

```bash
curl -fsSL https://github.com/mustafarslan/notify/releases/latest/download/install.sh | bash
```

It downloads the latest release, checks its SHA-256, puts Notify.app in /Applications, links
`notify` into `~/.local/bin` and opens `notify setup`. Running it again updates Notify.

- **What you still click:** macOS asks once to allow notifications, and only you can switch Notify
  from Banners to Alerts (the setup window takes you there).
- **About signing:** releases are ad-hoc signed until there is a Developer ID build. A download
  with curl opens without a Gatekeeper prompt. If you download `Notify.zip` with a browser
  instead, clear the quarantine flag before opening it:
  `xattr -dr com.apple.quarantine /Applications/Notify.app`.
- **Check it:** `notify doctor` shows the permission, the style, the login item and the sender style.

**From source** (needs the Xcode Command Line Tools):

```bash
git clone https://github.com/mustafarslan/notify && cd notify
scripts/install-local.sh                              # builds Notify.app into /Applications
/Applications/Notify.app/Contents/MacOS/notify install-cli --user   # links notify into ~/.local/bin
notify setup        # once: Allow, pick Alerts, Start at login, Send a test
notify doctor       # checks all of the above
```

### One-time setup (`notify setup`)

1. **Allow** notifications.
2. **Alerts**: System Settings → Notifications → Notify → Alerts. New apps start as Banners,
   which slide away after about 5 seconds, and an app can't change this itself.
3. **Start at login**: a native login item (System Settings → General → Login Items).

## Use

```bash
notify --title "Merge #123?" --message "Approved, CI green." \
       --actions "Details…,Merge,Not yet" --sender-name pr-pulse --sender-image ~/logo.png \
       --group q --timeout 300 --json
# {"activationType":"actionClicked","activationValue":"Merge","activationValueIndex":1}

notify --title pr-pulse --message "PR #123 announced"   # plain notice; stays in Notification Center
notify --remove q                                       # takes away the notice in group q
notify doctor [--json]                                  # permission, style, login item, sender style
notify --version                                        # notify 0.3.0 (api 1)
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
    command is killed.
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
- **Details…** swaps in the longer text, with the same answers and Back.
- **Open session** brings the asking Claude session's Terminal tab forward, or attaches a
  background one. The session comes from `CLAUDE_CODE_SESSION_ID`.
  - **In a session Aero runs,** it brings forward the Aero that runs it (`AERO_HOOK_PID`), where
    that session's row is. It never opens a Terminal window there.
  - **`opened_session` means something actually came forward.** If nothing could, the question
    comes back without the button.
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

### Frozen-banner counter

A question banner sometimes stays on screen with no buttons and never goes (seen with alerter).
`notify freeze-check on` turns on a counter: while `notify ask` waits, it looks at its own banner
4 s after showing it and then every minute, and logs `ok` (all its buttons there), `partial`
(some), `frozen` (none), `not-on-screen` or `not-permitted` to `~/.config/notify/freeze.log`.
`partial` and `frozen` are rechecked 2 s later before they are logged.

- `notify freeze-check report` sums the log; `status` shows whether it is on and permitted.
- `notify freeze-check now` checks every waiting Notify question at once (asked while the counter
  was on). **Run it when you see a
  frozen banner:** the detector has never seen a real one, so its "0 frozen" is unvalidated
  until it catches one.
- **Permission:** it reads the screen through the Accessibility permission of the app that runs
  `notify ask` (Terminal, iTerm, Aero…). It never asks for it; without it the log says
  `not-permitted`.
- **Privacy:** it looks only at Notify's own banners, found by their title and message together.
  Other notifications' texts are compared and dropped, never kept or logged. Nothing is written
  while the counter is off; while a question waits, a private file (mode 600) in
  `~/Library/Application Support/notify/freeze/` holds its title, message and buttons for
  `now`, removed when the wait ends. The log holds verdicts, Notify's own
  button labels and the action names seen on its banner, never a title or message text.
- Not covered: questions asked through `notify mcp`.

### MCP server (for other apps)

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

### Claude Code plugin

`plugin/`, listed in this repo's own marketplace (`.claude-plugin/marketplace.json`). It needs
Notify.app installed (see Install):

```bash
claude plugin marketplace add mustafarslan/notify
claude plugin install notify@notify-local
```

- **`/notify:ask`** teaches agents the background-ask pattern above.
- **`/notify:needs-you on|off`** is an opt-in "Claude needs you" notice, with Open session.
  - It shows when a session needs your approval (add `idle` for "waiting for your next message").
  - **Allow / Deny on the banner** when you're at the Mac but not looking at that session's terminal.
    - Claude shows its own prompt only after the hook ends, so the banner holds it back for at
      most `hold=N` seconds (default 45; `/notify:needs-you on hold=0` turns banner answers off).
    - The hold ends at once when you switch to that terminal, and when Claude ends the hook (Esc).
    - **Allow is offered only for a request shown whole:** one short line. File writes and edits,
      long or multi-line commands get Deny and Open session only. Deny stops Claude's turn, like a
      "No" in the terminal.
    - **Questions and plans** (AskUserQuestion, ExitPlanMode) only the terminal can answer: no
      banner hold and no Allow / Deny, but a notice with the question and its choices (or the
      plan's first line) and Open session. It goes once you answer.
    - **When the banner isn't used:** with the screen locked, or that terminal (or another
      terminal, or an IDE) in front, there is no banner, and Claude's prompt shows at once.
  - **Debug log:** add the word `debug` to `~/.config/notify/needs-you.on` and each decision
    (posted, skipped and why, banner answers) is written to `~/.config/notify/needs-you.log`.
  - `notify presence [--tty PATH]` prints what decides this: locked, idle time, the front app, and
    whether that Terminal tab is in front.
  - It goes away once every request that waited has been approved and ran (a subagent's
    included), when a waiting subagent stops, when the turn ends, when you type, or when the session ends
    or restarts.
  - **After a "No" in the terminal** Claude Code fires no hook, so a posted approval notice starts
    a small watcher that follows that session's transcript for the refusal Claude writes, and
    takes the notice down within about a second.
    - **What it reads:** only lines appended after it starts, plus the file's last 256 KB once, to
      learn the names of the latest tool calls. Lines over 64 KB are skipped unparsed. From a line
      it looks only at the entry type, tool call ids and names, the error flag of a tool result,
      and whether a text starts with Claude's refusal or interrupt marker. It keeps no message
      text and logs nothing.
    - **When it stops:** one watcher per session, gone when the notice goes (an approval, a new
      prompt, the session's end), when needs-you is switched off, when claude exits, or after 1 hour.
    - `/notify:needs-you on nowatch` turns it off. The notice then stays until you type again, or
      for at most its 1-hour timeout.
  - Clicking the notice itself opens the session, the same as its Open session button.
  - It skips the Claude sessions Aero launches, because Aero shows its own banner for them. A
    session counts as Aero's when it runs in an Aero shell (`AERO_WORKTREE_ID` set,
    `AERO_HOOK_SOCKET` a live socket) and Aero launched that Claude (`AERO_SESSION=1`, or Claude
    started with `--settings` naming Aero's settings file). A `claude` you type by hand in an Aero
    shell has none of Aero's hooks, so Notify covers it.

### Who the notice is from (`--sender-name`, `--sender-image`)

- **Developer ID build:** a *communication notification*, the style Messages and Slack use. The
  sender's name and image appear on the left of the banner and in Notification Center, with
  Notify's icon as a small badge. It needs Apple's **Communication Notifications** capability.
  Apple's capability table lists it for Developer ID (checked 2026-11-13), but it's **untested
  until the Developer ID build exists**.
- **Self-signed build (today):** the sender's name leads the title ("pr-pulse · Merge #123?") and
  its image is the thumbnail on the right. macOS ignores the sender style without the capability,
  and won't even launch a self-signed app that claims it.

`notify doctor` shows which one this copy uses: "sender on the left: yes/no".

## Requirements and dependencies

**Nothing extra is installed.** It builds with what a developer Mac already has:

| What | Version used | From |
|---|---|---|
| macOS | 27.2 (minimum 15) | the Mac |
| Swift 6 (`swift build`, `swiftc`) | Apple Swift 6.4.2 | Xcode Command Line Tools (`xcode-select --install`); full Xcode not needed |
| `codesign`, `notarytool`, `stapler` | system | Command Line Tools |
| `sips`, `iconutil`, `lsregister`, `ditto` | system | macOS |

The Apple frameworks it uses all ship with macOS:

| Framework | Used for |
|---|---|
| UserNotifications | notifications |
| Intents | the sender style |
| AppKit, SwiftUI | the setup window |
| Network | the local socket between `notify` and the agent |
| ServiceManagement | the login item |
| OSLog | logging |
| Security | the entitlement check |
| CryptoKit | |

**No third-party packages:** no Swift packages, Homebrew formulas, or Python or Node modules.

**Command Line Tools limits** (why the code looks the way it does):
- SwiftUI's macros (`@State`, `@Observable`) aren't available, so the setup window uses
  `ObservableObject`.
- XCTest and Swift Testing's macros aren't available, so the tests are a plain program:
  `swift run notify-tests`.

## How it works

- **Notify.app** (`me.mustafarslan.notify`) is a background agent with no Dock icon. It posts
  the notifications, receives the clicks, takes notices away on timeout, and replaces or removes
  them by group.
- **`notify`** (inside the app, at `Contents/MacOS/notify`) is a thin command. It talks to the
  agent over a Unix socket at `~/Library/Application Support/notify/agent.sock` (Network
  framework, owner-only) and waits for the answer. If the agent isn't running, the command starts
  it through LaunchServices.
- **After an update**, the next `notify` command asks an older agent to quit and starts the new
  one. A login item that's on is re-registered from the running copy.
- **Logs:** `log show --predicate 'subsystem == "me.mustafarslan.notify"' --last 1h`.

## Releases

A tag such as `v0.7.0` (it must match `notifyVersion`) runs `.github/workflows/release.yml`: the
checks, a universal ad-hoc-signed build, and a GitHub release with `Notify.zip`, its `.sha256` and
`install.sh`. Running the workflow by hand builds without publishing.

### Developer ID + notarization

`scripts/release.sh` does the following:
1. Signs with your Developer ID Application certificate, the hardened runtime, the provisioning
   profile and `signing/Notify.entitlements` (the communication-notification capability).
2. Notarizes with Apple and staples the ticket.
3. Zips the result.

**Before the first release** (it needs an Apple Developer Program membership, $99/year):
1. In the developer portal, create the App ID `me.mustafarslan.notify` with **Communication
   Notifications** turned on, then a **Developer ID** provisioning profile for it.
2. Create the notary credentials: `xcrun notarytool store-credentials notify-notary`.
3. Fill in `signing/release.env` (template in the script's header). It's ignored by git.
4. Before publishing, check the signed build by hand: answers, Close, the Alerts style, and that
   the sender shows on the left.

Switching from the self-signed build to the Developer ID build changes the app's signature, so
macOS may ask once more to allow Notify.

## Layout

| Path | What |
|---|---|
| `Sources/NotifyCore` | requests, results, arguments, the socket (shared) |
| `Sources/NotifyAgent` | the app: notifications, sender style, setup window, login item |
| `Sources/notify` | the command |
| `Sources/notify-tests` | checks: `swift run notify-tests` |
| `scripts/` | `install.sh` (the release installer), `build-app.sh`, `install-local.sh`, `release.sh`, `check.sh` |
| `.github/workflows/` | the release build |
| `scripts/live/` | the live MCP check run by `check.sh --live` (posts real notifications) |
| `plugin/` | the Claude Code plugin: skills, hooks and their tests |
| `signing/` | entitlements, and your `release.env` (not in git) |

## License

MIT. See [LICENSE](LICENSE).
