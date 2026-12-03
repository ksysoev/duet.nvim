# The README's walkthrough video: the user asks Claude about the code, Claude opens the file at
# the lines it means (open_file) and shows an explanation in a buffer (show); the user asks for a
# change, Claude makes it and asks for a review (request_review); the user annotates a line,
# Claude applies it. Run through demo/render.sh (mise run demo), which builds the scratch project
# (demo/project.sh walkthrough) and sets $DUET_DEMO_INIT.

Output demo/out/walkthrough.mp4

Set Shell "bash"
Set FontSize 16
Set Width 1600
Set Height 900
Set Padding 12
Set Theme "Builtin Dark"
Set TypingSpeed 55ms
Set CursorBlink false

# Off camera: the editor on the scratch project, Claude started in duet's terminal.
Hide
Type 'cd /tmp/duet-demo && clear && nvim -n -u "$DUET_DEMO_INIT" cart.lua'
Enter
Wait+Screen@20s /line_price/
# The cursor away from the lines Claude will point at.
Type "G"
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
Show

Sleep 800ms
# 1. A question: Claude points at the lines (open_file) and explains in a buffer (show).
Type "Where is the member discount applied? Point me at it, and explain total() in a short doc."
Sleep 500ms
Enter
# Claude's turn is over once it prints its time ("done").
Wait+Screen@120s /done \d/
# Time to read the lines and the doc.
Sleep 8s

# 2. A change, with a review.
Type "Round the total to cents, then ask me to review."
Sleep 500ms
Enter
# The review opens in a new tab, the focus on its file panel.
Wait+Screen@120s /[?] help/
# duet swallows keys for a second after a review takes the focus (review.key_guard_ms); and a
# moment to see the change.
Sleep 4s
# To the diff (its first change), and a note on that line.
Enter
Sleep 800ms
Type "a"
Sleep 300ms
Type "Add a comment saying why we round here."
Sleep 500ms
Ctrl+S
Sleep 1500ms
# Hand the review back: back to the editor while Claude works.
Type "q"
Wait+Screen@30s /TERMINAL/

# 3. Claude applies the note and asks for a review again: the new review shows it.
Wait+Screen@120s /[?] help/
Sleep 1500ms
Enter
Sleep 7s
