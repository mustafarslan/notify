<p align="center">
  <img src="docs/assets/notify-logo.svg" width="112" height="112" alt="notify">
</p>

<h1 align="center">notify</h1>

<p align="center"><b>Lets your scripts and AI agents ask you a question in a macOS notification, and get the answer back.</b></p>

<p align="center">
  <img src="https://img.shields.io/badge/version-v0.8.3-d6573b" alt="v0.8.3">
  <img src="https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white" alt="Swift 6">
  <img src="https://img.shields.io/badge/platform-macOS%2015%2B-lightgrey" alt="macOS 15 or later">
  <img src="https://img.shields.io/badge/third--party%20packages-0-success" alt="No third-party packages">
</p>

---

## What notify is

An agent that needs a decision while you're elsewhere has two bad options: stop and wait in a terminal you aren't looking at,
or guess. A script has the same problem.

notify puts the question in a native macOS notification and hands the answer back:

- **Ask, don't poll.** One command shows the question, waits, and prints your answer as JSON.
- **Pick one, pick several, or type.** Up to 10 choices, checkboxes for multiple answers, and a reply box.
- **Back to the session.** Open, resume or start a Claude Code session from the notification.
- **One app, one permission.** Install Notify once; every script, plugin, skill and agent uses it.

It runs only on your machine: a background app with no Dock icon, and an owner-only local socket.

## When you need it

- A Claude Code session waits for an approval or an answer while you're in another app.
- A script or a long job needs a go/no-go.
- An MCP app (Claude Desktop, Cursor, …) should be able to ask you something.
- You used `alerter` and its question banners froze with no buttons.

## How an agent uses it

| Moment | What notify does |
|---|---|
| An agent needs a decision | `notify ask` shows the question; run in the background, it wakes the session with the answer |
| The answer has several parts | `"multi": true`: reply `1,3`, or tick boxes behind **Choose…** |
| You want to see what's going on | **Open session** brings that session's terminal or app forward |
| Claude waits for an approval (plugin) | A banner with Allow / Deny when the whole request fits, else Deny and Open session |
| Claude asks a multiple-choice question (plugin) | The banner answers it; the terminal stays live and the first answer wins |
| Nobody answers | `timeout` or `closed`, never a yes |

## Quick start

Needs macOS 15 or later, on Apple silicon or Intel.

```sh
curl -fsSL https://github.com/mustafarslan/notify/releases/latest/download/install.sh | bash
```

This downloads the [latest release](https://github.com/mustafarslan/notify/releases/latest), checks its SHA-256, puts
Notify.app in /Applications, links `notify` into `~/.local/bin` and opens the setup. `notify doctor` checks the result.

The app isn't notarized by Apple. If you download `Notify.zip` in a browser instead, macOS blocks the first launch until you
choose **Open Anyway** in System Settings → Privacy & Security.

<details>
<summary>Build from source</summary>

Needs the Xcode Command Line Tools (`xcode-select --install`).

```sh
git clone https://github.com/mustafarslan/notify && cd notify
scripts/install-local.sh                                               # builds Notify.app into /Applications
/Applications/Notify.app/Contents/MacOS/notify install-cli --user      # links notify into ~/.local/bin
notify setup        # once: Allow, pick Alerts, Start at login, Send a test
```

</details>

<details>
<summary>Banners show a grey icon instead of the bell</summary>

macOS keeps its own copy of every app's icon, and that copy can be wrong even after a restart. Clear it once, in Terminal
(it asks for your password; macOS rebuilds the folder, and banners on screen may disappear):

```sh
sudo rm -rf /Library/Caches/com.apple.iconservices.store
killall usernoted NotificationCenter
```

</details>

Pick **Alerts** in the setup: new apps start as Banners, which slide away after about 5 seconds.

Then ask something:

```sh
notify ask '{"title":"Release 2.4?","message":"Which steps?","options":["Lint","Test","Deploy"],"multi":true,"timeout":600}'
# {"answer":"Lint, Deploy","answers":["Lint","Deploy"],"indices":[0,2],"status":"answered"}
```

Claude Code plugin (skills `/notify:ask` and `/notify:needs-you`):

```sh
claude plugin marketplace add mustafarslan/notify
claude plugin install notify@notify-local
```

## Commands

| Command | What it does |
|---|---|
| `notify ask '<json>'` / `--file PATH` / stdin | Ask one question and print the answer as JSON (exit 0 for every human outcome) |
| `notify --message M [--actions a,b] [--reply hint]` | A notification with `alerter`-compatible flags |
| `notify --remove <group>` | Take a notice away |
| `notify mcp` | A stdio MCP server with the tools `ask` and `notify` |
| `notify setup` / `doctor` | Allow and configure / check permission, style, login item |
| `notify install-cli [--user]` | Link the command onto your PATH |
| `notify presence` | Whether you're at the Mac and looking at a given terminal |
| `notify freeze-check on\|off\|report\|now` | Count question banners that froze ([how](docs/freeze-check.md)) |

`notify` with no arguments prints every flag. The request fields, answers and exit codes are in [docs/usage.md](docs/usage.md).

## Updates and security

To update, run the install command again (from source: pull and run `scripts/install-local.sh`); the next command
replaces the running agent. Builds are ad-hoc signed: there is no Developer ID build yet, so a sender's name leads the title
instead of showing on the left.

- Any program running as you can ask you something, so read what a notification says before you answer it.
- **Allow** is offered only for a request the banner shows whole.
- **Resume session** and **New session** run only `claude`, only in a directory it already has a history for, and only on
  an unlocked Mac.

## Documentation

[Usage and MCP](docs/usage.md) · ["Claude needs you"](docs/needs-you.md) · [Frozen-banner counter](docs/freeze-check.md) ·
[Releases, signing and requirements](docs/development.md)

## Development

```sh
scripts/check.sh          # build, unit checks, MCP offline check, plugin hook tests; posts nothing
scripts/check.sh --live   # also posts real notifications
```

## License

MIT. See [LICENSE](LICENSE).
