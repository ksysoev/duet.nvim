# The README's drive GIF: the user asks Claude about the code, Claude opens the file at the lines
# it means (open_file) and shows an explanation in a buffer (show). Run through demo/render.sh
# (mise run demo), which builds the scratch project (demo/project.sh drive) and sets
# $DUET_DEMO_INIT.

Output demo/out/drive.gif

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

Sleep 500ms
# A question: Claude points at the lines (open_file) and explains in a buffer (show).
Type "Where is the member discount applied? Point me at it, and explain total() in a short doc."
Sleep 500ms
Enter
# Claude's turn is over once it prints its time ("done").
Wait+Screen@120s /done \d/
# Time to read the lines and the doc.
Sleep 8s
