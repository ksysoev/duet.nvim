# The review loop: Claude asks for a review of its change (PR #554 on duet.nvim itself), the user
# annotates one line and hands it back, Claude fixes the line and asks again. Run through
# demo/render.sh (mise run demo review), which builds the scene (demo/project.sh review), starts
# the mock of the Messages API and sets $DUET_DEMO_INIT.

Output demo/out/review.gif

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

# Off camera: the editor on the scene, Claude started in duet's terminal.
Hide
Type 'cd /tmp/duet-demo && clear && nvim -n -u "$DUET_DEMO_INIT" lua/duet/review/annotate.lua'
Enter
Wait+Screen@20s /Annotations in a review/
Type ":Duet"
Enter
Wait+Screen@60s /edits on/
Sleep 1s
Type "Ask me to review your change, and again once you have fixed what I note."
Show

Sleep 500ms
Enter
# Claude calls request_review: the review opens in a new tab, the focus on its file panel.
Wait+Screen@90s /[+]3 -1/
# duet swallows keys for a second after a review takes the focus (review.key_guard_ms).
Sleep 1500ms
# To the diff, then the line to annotate.
Enter
Sleep 400ms
Type `/if not (input`
Sleep 300ms
Enter
Sleep 400ms
Type "a"
Sleep 300ms
Type "Name this condition: a local `own`, the input's own autocmd, then `if not own`."
Sleep 400ms
Ctrl+S
Sleep 1200ms
# Hand the review back. Claude applies the note and asks for a review again.
Type "q"
# The new review shows the fixed line (the file panel's "? help" above it: not Claude's own diff).
Wait+Screen@90s /(?s)[?] help.*if not own then/
Sleep 3s
