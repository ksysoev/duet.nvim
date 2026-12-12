# The README's walkthrough GIF: Claude walks the user through its change (the walkthrough tool),
# the user steps through the tour, adds a note and hands it back, Claude answers. Run through
# demo/render.sh (mise run demo), which builds the scratch project (demo/project.sh walkthrough)
# and sets $DUET_DEMO_INIT.

Output demo/out/walkthrough.gif

Set Shell "bash"
Set FontSize 14
Set Width 1280
Set Height 720
Set Padding 12
# The editor's colours (Tokyo Night, night: demo/init.lua) and the font demo/deps.sh pins.
Set Theme "tokyonight"
Set FontFamily "JetBrainsMono Nerd Font Mono"
Set TypingSpeed 45ms
Set CursorBlink false

# Off camera: the editor on the scratch project, Claude started in duet's terminal.
Hide
Type 'cd /tmp/duet-demo && clear && nvim -n -u "$DUET_DEMO_INIT" cart.lua'
Enter
Wait+Screen@20s /discount/
Type ":Duet"
Enter
# A new folder asks for trust first: Down and Enter take "Yes" there, and do nothing on an
# empty prompt.
Wait+Screen@60s /trust this folder|edits on/
Sleep 1s
Down
Enter
Wait+Screen@60s /edits on/
Sleep 1s
Type "Walk me through your change."
Show

Sleep 500ms
Enter
# Claude calls walkthrough: the review opens in a new tab, the tour in its panel (the overview,
# then the groups and their steps), the focus on the panel.
Wait+Screen@120s /(?s)Overview.*1[.]1 /
# duet swallows keys for a second after a review takes the focus (review.key_guard_ms).
Sleep 1500ms
# The first step: its file at the range, the marker above it.
Type "]s"
Sleep 2500ms
# The next step: the focus is in the diff, on the step's line.
Type "]s"
Sleep 2500ms
Type "a"
Sleep 300ms
Type "Clamp the coupon at 100%."
Sleep 400ms
Ctrl+S
Sleep 1200ms
# Hand the review back: Claude acts on the note.
Type "q"
# The walkthrough's tab closes at once; Claude takes seconds to answer.
Sleep 1s
# Claude's turn is over once it prints its time ("done"), or it asks for a review of its fix (a
# new review tab, the file panel's "? help").
Wait+Screen@120s /done \d|[?] help/
Sleep 4s
