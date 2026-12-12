# Plan review: Claude, in plan mode, plans issue #453 (the MCP tool set_quickfix) on duet.nvim
# itself; when it calls ExitPlanMode, duet's plan hook opens the plan as a document review. The user
# annotates a line of the plan and `q` denies it with the note; Claude revises the plan, and the
# revision opens in a review again. Run through demo/render.sh (mise run demo plan), which builds
# the scene (demo/project.sh plan), starts the mock of the Messages API and sets $DUET_DEMO_INIT.

Output demo/out/plan.gif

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

# Off camera: the editor on the scene, Claude started in plan mode in duet's terminal.
Hide
Type 'cd /tmp/duet-demo && clear && DUET_DEMO_PERMISSION_MODE=plan nvim -n -u "$DUET_DEMO_INIT" lua/duet/broker/builtin.lua'
Enter
Wait+Screen@20s /The built-in MCP tools/
Type ":Duet"
Enter
Wait+Screen@60s /plan mode on/
Sleep 1s
Type "Plan issue #453: a new MCP tool, set_quickfix, that puts the agent's findings (path, line, text) in the quickfix list. Read the code yourself, no subagents."
Show

Sleep 500ms
Enter
# Claude reads the code, writes its plan and calls ExitPlanMode: duet's plan hook opens the plan
# as a document review in a new tab, its header across the top. (A recording waits for the model;
# a replay does not.)
Wait+Screen@300s /Plan review: annotate/
# duet swallows keys for a second after a review takes the focus (review.key_guard_ms).
Sleep 2500ms
# The plan's line that names the tool.
Type `/set_quickfix`
Sleep 300ms
Enter
Sleep 600ms
Type "a"
Sleep 300ms
Type "Also take a `target`: quickfix (the default) or location, the code window's location list."
Sleep 400ms
Ctrl+S
Sleep 1500ms
# Hand the review back: the hook denies ExitPlanMode with the note, and Claude stays in plan mode.
Type "q"
Sleep 1s
# Claude revises the plan and calls ExitPlanMode again: the revision opens in a review.
Wait+Screen@300s /Plan review: annotate/
Sleep 2500ms
# Where the revision took the note.
Type `/location`
Sleep 300ms
Enter
Sleep 4s
