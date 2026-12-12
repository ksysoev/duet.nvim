# PR review: the user asks Claude to review PR #572 with `:Duet review-pr PR 572`. Claude reads the
# PR with gh (the demo's fake, demo/gh.lua: recorded output, offline, never a write), fetches its
# head and walks the user through it ordered by risk, its concerns verified first. The user steps
# through the tour, annotates a step and hands it back with `q`; Claude opens its draft PR review
# for approval, where the clip ends: nothing is posted. Run through demo/render.sh (mise run demo
# review-pr), which builds the scene (demo/project.sh review-pr: duet.nvim at the PR's base, its
# origin a local repository with the PR's head), sets up the fake gh and $DUET_DEMO_INIT.

Output demo/out/review-pr.gif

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

# Off camera: the editor on the scene. Claude is not started yet: :Duet review-pr starts it.
Hide
Type 'cd /tmp/duet-demo && clear && nvim -n -u "$DUET_DEMO_INIT" lua/duet/tools/open_file.lua'
Enter
Wait+Screen@20s /The `open_file` MCP tool/
Show

Sleep 1s
Type ":Duet review-pr PR 572"
Sleep 600ms
Enter
# Claude starts in duet's terminal and takes the review-pr protocol: it reads the PR with gh,
# fetches its head, checks its concerns and calls walkthrough. The tour opens in a new tab: the
# overview, then the groups ordered by risk. (A recording waits for the model; a replay does not.)
Wait+Screen@900s /(?s)Overview.*1[.]1 /
# duet swallows keys for a second after a review takes the focus (review.key_guard_ms).
Sleep 3s
# The first step: its file at the range, the marker and its note above it.
Type "]s"
Sleep 3500ms
# The next step: the focus is in the diff, on the step's line.
Type "]s"
Sleep 3s
Type "a"
Sleep 300ms
Type "The error should say what the path is (a directory, a FIFO), not only that it is not a file."
Sleep 400ms
Ctrl+S
Sleep 1500ms
# Hand the review back: Claude turns the annotation into a draft PR review and opens it with
# review_document, for approval. The clip ends there: nothing is posted.
Type "q"
Sleep 1s
Wait+Screen@600s /document: /
Sleep 2500ms
Type "G"
Sleep 3s
