# Releases, signing and requirements

## Who the notice is from (`--sender-name`, `--sender-image`)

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

A tag such as `v0.8.0` (it must match `notifyVersion`) runs `.github/workflows/release.yml`: the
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
| `Sources/NotifyCore` | requests, results, arguments, launch guards, the socket (shared) |
| `Sources/NotifyAgent` | the app: notifications, the multi-select panel, sender style, setup window, login item |
| `Sources/notify` | the command, including opening, resuming and starting sessions |
| `Sources/notify-tests` | checks: `swift run notify-tests` |
| `scripts/` | `install.sh` (the release installer), `build-app.sh`, `install-local.sh`, `release.sh`, `check.sh` |
| `.github/workflows/` | the release build |
| `scripts/live/` | the live MCP check run by `check.sh --live` (posts real notifications) |
| `plugin/` | the Claude Code plugin: skills, hooks and their tests |
| `docs/` | usage, needs-you, the freeze counter and this page |
| `signing/` | entitlements, and your `release.env` (not in git) |
