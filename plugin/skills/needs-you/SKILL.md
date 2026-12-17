---
name: needs-you
description: Turn notify's "Claude needs you" notices on or off - a native macOS notification with Open session when any Claude Code session waits for input or a permission approval. Use when the user says "/notify:needs-you on|off|status", "notify me when Claude is waiting", or "stop the waiting notices".
allowed-tools: Bash(${CLAUDE_PLUGIN_ROOT}/scripts/needs-you-switch.sh *)
---

# "Claude needs you" notices

This plugin's Notification hook shows a notice through Notify when a session waits for input
(`idle_prompt`, only if asked for) or for a permission (`permission_prompt`). The notice has an
**Open session** button. It covers every session. It goes away when you approve and that tool
runs, when the turn ends (also after a deny), or when you type in that session. It's **off** by
default.

When Claude asks a multiple-choice question and you're away from that terminal, the banner can
answer it (Notify 0.8 or later): pick a choice, several, or type your own. The terminal question
stays live too, and the first answer wins.

Use the plugin's switch script; it prints the new state, which you repeat in one line:

- **on** (approvals only, the default): `${CLAUDE_PLUGIN_ROOT}/scripts/needs-you-switch.sh on`
- **on with idle** (also when a session finishes and waits for your next message):
  `${CLAUDE_PLUGIN_ROOT}/scripts/needs-you-switch.sh on idle`
- **extra words** after `on`, any order: `hold=N` (the banner's hold in seconds, 0 = no Allow /
  Deny and no question answers on the banner), `nowatch` (no transcript watcher: after a "No" in the terminal the notice
  stays until the next prompt), `debug` (decision log in `~/.config/notify/needs-you.log`).
  Example: `${CLAUDE_PLUGIN_ROOT}/scripts/needs-you-switch.sh on idle hold=0`
- **off:** `${CLAUDE_PLUGIN_ROOT}/scripts/needs-you-switch.sh off`
- **status:** `${CLAUDE_PLUGIN_ROOT}/scripts/needs-you-switch.sh status`

Notify must be installed and set up (`notify doctor`).
