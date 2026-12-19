# The README's hero GIF: Claude explains its change to the user (the explain tool) with a
# Mermaid diagram in the tour's overview; the user looks at the diagram, steps through the tour, adds
# a note on a step and hands it back, Claude answers. Run through demo/render.sh (mise run demo),
# which builds the scratch project (demo/project.sh explain: duet.nvim before PR #502, with that
# PR's change uncommitted), installs the diagram renderer and sets $DUET_DEMO_INIT.

Output demo/out/explain.gif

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
Type 'cd /tmp/duet-demo && clear && nvim -n -u "$DUET_DEMO_INIT" plugin/duet.lua'
Enter
Wait+Screen@20s /Duet toggle/
Type ":Duet"
Enter
Wait+Screen@60s /edits on/
Sleep 1s
Type "Explain your change, with a diagram in the overview."
Show

Sleep 500ms
Enter
# Claude calls explain: the review opens in a new tab, the tour in its panel (the overview,
# then the groups and their steps). The overview shows on a page over the diff, the focus in
# it, its markdown drawn and its diagram rendered in place by mmdflux. (A recording waits for
# the model; a replay does not.) Waited for by the page's title: a wide diagram widens the page
# over the panel.
Wait+Screen@300s /╭ Overview/
# duet swallows keys for a second after a review takes the focus (review.key_guard_ms).
Sleep 2500ms
# Read the page where it is: scroll it down and back up.
Ctrl+D
Sleep 1500ms
Ctrl+U
Sleep 1s
# q (or gm) closes the page for this visit of the overview, the focus back on the panel.
Type "q"
Sleep 1s
# The first step: its file at the range, the marker and its note above it.
Type "]s"
Sleep 3s
# The next step: the focus is in the diff, on the step's line.
Type "]s"
Sleep 3s
Type "a"
Sleep 300ms
# A question (it has "??"): Claude answers it rather than changing the code.
Type "Why not open in Terminal mode too??"
Sleep 400ms
Ctrl+S
Sleep 1200ms
# Hand the review back: Claude answers the note.
Type "q"
# The explanation's tab closes at once; Claude takes seconds to answer.
Sleep 1s
# Claude's turn is over once it prints its time ("done"), or it asks for a review of its change
# (a new review tab, the file panel's "? help").
Wait+Screen@300s /done \d|[?] help/
Sleep 4s
