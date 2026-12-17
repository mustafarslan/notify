# "Claude needs you"

`/notify:needs-you on|off` turns on an opt-in notice, with Open session.

- It shows when a session needs your approval (add `idle` for "waiting for your next message").
- **Allow / Deny on the banner** when you're at the Mac but not looking at that session's terminal.
  - Claude shows its own prompt only after the hook ends, so the banner holds it back for at
    most `hold=N` seconds (default 45; `/notify:needs-you on hold=0` turns banner answers off).
  - The hold ends at once when you switch to that terminal, and when Claude ends the hook (Esc).
  - **Allow is offered only for a request shown whole:** one short line. File writes and edits,
    long or multi-line commands get Deny and Open session only. Deny stops Claude's turn, like a
    "No" in the terminal.
  - **Claude's multiple-choice questions** (AskUserQuestion, Notify 0.8 or later): the banner asks them one after
    another, with the choices and a reply box for your own answer. Claude's question stays live in the terminal, and the
    first answer wins (seen in Claude Code 2.1.351). Claude gets the answers only when every question has one. The banner
    waits up to 5 minutes and goes when you switch to that terminal. `hold=0` turns this off too.
  - **Plans** (ExitPlanMode), and questions the banner doesn't answer: a notice with the question or the plan's first
    line and Open session. It goes once you answer.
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
