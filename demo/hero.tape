# The README's hero GIF: Claude asks for a review of its change, the user annotates one line
# and hands it back, Claude fixes the line. Run through demo/render.sh (mise run demo), which
# builds the scratch project (demo/project.sh hero) and sets $DUET_DEMO_INIT.

Output demo/out/hero.gif

Set Shell "bash"
Set FontSize 15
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
Type 'cd /tmp/duet-demo && clear && nvim -n -u "$DUET_DEMO_INIT" greet.lua'
Enter
Wait+Screen@20s /farewell/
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
Type "Ask me to review your change."
Show

Sleep 500ms
Enter
# Claude calls request_review: the review opens in a new tab, the focus on its file panel.
Wait+Screen@90s /[+]5 -0 greet[.]lua/
# duet swallows keys for a second after a review takes the focus (review.key_guard_ms).
Sleep 1500ms
# To the diff, then the line to annotate.
Enter
Sleep 400ms
Type `/"bye`
Sleep 300ms
Enter
Sleep 400ms
Type "a"
Sleep 300ms
Type 'End with "!" as greet does.'
Sleep 400ms
Ctrl+S
Sleep 1200ms
# Hand the review back. Claude applies the annotation and asks for a review again.
Type "q"
# The new review shows the fixed line (the file panel's "? help" above it: not Claude's own diff).
Wait+Screen@90s /(?s)[?] help.*[Bb]ye.{0,20}!"/
Sleep 3s
