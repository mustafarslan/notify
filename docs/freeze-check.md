# Frozen-banner counter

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
