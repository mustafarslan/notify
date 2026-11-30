-- ax-find.applescript <title>
-- Finds the on-screen notification whose text includes <title> and prints its Accessibility
-- action names, comma-separated (e.g. "AXPress,Show Details,No,Yes,Details…,Close").
-- Prints NOTFOUND when no notification with that title is on screen.
on run argv
	set wanted to item 1 of argv
	tell application "System Events" to tell process "NotificationCenter"
		if not (exists window "Notification Center") then return "NOTFOUND"
		set els to entire contents of window "Notification Center"
		repeat with e in els
			try
				if role of e is "AXGroup" then
					set texts to value of every static text of e
					if texts contains wanted then
						set names to {}
						repeat with a in (actions of e)
							set n to name of a
							if n starts with "Name:" then
								set n to text 6 thru -1 of (paragraph 1 of n)
							end if
							set end of names to n
						end repeat
						set AppleScript's text item delimiters to ","
						return names as text
					end if
				end if
			end try
		end repeat
	end tell
	return "NOTFOUND"
end run
