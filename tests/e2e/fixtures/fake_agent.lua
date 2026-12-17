-- A fake agent TUI for the acceptance suite, written in Lua and run as
-- `nvim --clean -l tests/e2e/fixtures/fake_agent.lua` in duet's agent terminal.
--
-- It puts its tty in raw mode, draws a prompt line, `fake> ` followed by what has been typed
-- or pasted, and on Enter prints `echo: <input>` and the prompt again. Input is parsed as a
-- byte stream, so a paste and the Enter after it can arrive in one read, or a marker split
-- across two reads:
-- - `ESC [200~` … `ESC [201~` is a bracketed paste: its content goes into the input as is,
--   newlines included;
-- - `\r` outside a paste submits the input; a submitted `/exit` exits with code 0, and
--   `/exit <code>` (one space) with <code>, 0 to 255; any other input that starts with
--   `/exit` (`/exit 256`, `/exitx`, `/exit  3`) is a warning on stderr, and no exit;
-- - a submitted file command (below) changes files, as an agent does;
-- - DEL or Backspace deletes the last character of the input;
-- - other escape sequences (CSI, SS3, Alt+key, a lone ESC) and control bytes are ignored.
-- The prompt line wraps over as many rows as it needs; it is drawn again, over all of them,
-- when the input changes or the terminal is resized (SIGWINCH).
--
-- File commands, in both modes, run by the agent's own process once the line is submitted
-- (after the echo; in the Claude-like mode, when the prompt is taken in, so their events can
-- come before its `submit`), with paths relative to its cwd (the project). Each one, done, is
-- an event `done <verb> <path>` (e.g. `done write a.txt`); one that fails writes the error
-- to stderr and is an event `fs error`. In <text>, `\n` (a backslash and n) is a newline;
-- <text> cannot hold ` && `, which splits the line. A line that starts with a file command
-- but has a part that is not one runs nothing: a warning on stderr and an event `fs error`.
--   /write <path> <text>     write <path> in place (the same inode): <text> and a newline
--   /replace <path> <text>   write <text> and a newline to a temporary file beside <path>,
--                            then rename it over <path> (a new inode)
--   /mkdir <path>            create the directory and its parents (nothing may follow <path>)
--   /rm <path>               remove a file, or a directory and all in it (the same)
--   <cmd> && <cmd> …         run the commands in order, at once
--   /later <ms> <cmds>       run <cmds> (the rest of the line, `&&` included) <ms> from now
--
-- The test scripts it through the environment:
--   FAKE_AGENT_RECORD=<path>          append every byte read to <path>
--   FAKE_AGENT_EVENTS=<path>          append a line to <path> for each event: `ready`, `submit`,
--                                     `escape dropped` (an escape sequence that never ended),
--                                     `escape kept` (a start of the paste marker, waited for)
--   FAKE_AGENT_PRINT=<text>           print <text> at start ("\n" becomes "\r\n")
--   FAKE_AGENT_VERSION_LINE=<text>    outside the Claude-like mode, `--version` (the first
--                                     argument) prints <text> and exits 0 (Kiro CLI's)
--   FAKE_AGENT_WRITE=<path>           write (replace) <path> at start, with
--   FAKE_AGENT_WRITE_CONTENT=<text>   this content (default empty)
--   FAKE_AGENT_EXIT=<code>            exit with <code> at start, after the print and the write
--   FAKE_AGENT_READY_DELAY_MS=<n>     wait <n> ms before drawing the prompt (being ready)
--   FAKE_AGENT_READY_FILE=<path>      draw the prompt only once <path> exists (polled), after
--                                     FAKE_AGENT_READY_DELAY_MS: the test says when it is ready
--   FAKE_AGENT_NEVER_READY=1          never draw the prompt
--   FAKE_AGENT_DROP_EARLY=1           drop the bytes read before the prompt is drawn (event
--                                     `input before ready`), as a TUI that is not up yet loses
--                                     them (the full-screen modes below always do)
--   FAKE_AGENT_ANIMATE_MS=<n>         draw a spinner frame every <n> ms, from the start and
--                                     forever, at the first row's last column (the cursor
--                                     saved and restored): its output never goes quiet
--   FAKE_AGENT_INFO=<path>            write (replace) <path> at start, before the print, with
--                                     a JSON object: `args` (the script's arguments), `env`
--                                     (its environment), `cwd`, `pid`, and the terminal's
--                                     `rows` and `columns` at start
--
-- Claude-like mode (FAKE_AGENT_MODE=claude): instead of `fake> `, it draws the screens of
-- Claude Code 2.1.332 (tests/e2e/fixtures/claude_screen.lua has the rows), so the real Claude
-- adapter can read them. It draws the whole screen from its top on every change, and again
-- on a resize (event `resized <columns>x<rows>`). The events `ready`, `dialog`, `dialog
-- closed`, `resized`, `submit`, `menu above` / `menu below` (the slash-command menu's
-- selected row, above or below the box's prompt line) and `summary` (a paste summary) are
-- written once the screen that goes with them is drawn (`submit` after the prompt is saved
-- in the prompts file); so is `later drawn`, once the commands of a `/later` have run and
-- the screen is drawn again over what they wrote. The logo shows at once; the input box (or the dialog of
-- FAKE_AGENT_DIALOG) after FAKE_AGENT_READY_DELAY_MS and FAKE_AGENT_READY_FILE, and bytes
-- read before it are dropped (event `input before ready`). In the box:
-- - typed bytes go into the input (a tab shows as a space, other control characters in
--   caret notation); `\` then Enter is a newline; Enter submits (event `submit`): the box is
--   emptied and the prompt goes into the transcript;
-- - a paste of 3 newlines (4 lines) or more, or a very long line, shows as
--   `[Pasted text #N +k lines]` (`[Pasted text #N]`) and is submitted as its text;
--   Backspace right after a summary deletes all of it;
-- - while the input is `/` and a word, the slash-command menu shows above the box (below it
--   with FAKE_AGENT_MENU=below, as Claude Code 2.1.330 drew it); Enter submits its selected
--   command. Input with a space after the word (`/write a.lua x`, `/exit 3`) has no menu and
--   is submitted as it is (what Claude Code does with a command it does not know is not
--   imitated);
-- - a submitted `/exit` or `/exit <code>`, and the file commands, act as in the `fake> ` mode;
--   their warnings (and all others in this mode) are not written to the terminal, where
--   they would scroll the screen, but are events `warning <msg>`.
-- A dialog replaces the box (event `dialog`) and takes the input until it is answered
-- (event `dialog closed`). The trust dialog takes Up and Down (move the selection) and Enter
-- (`No, exit` exits with 1); the permission question takes a digit 1 to 4 and Enter, which
-- answer it. The teach-auto-mode dialog (FAKE_AGENT_TEACH) does not replace the box but shows
-- above it, as Claude Code 2.1.332 draws it; it takes a digit 1 to 3 and Enter (choice 1),
-- and drops a paste (event `paste dropped`). Other keys are ignored there, and Esc in the
-- trust and teach dialogs: the fake does not imitate them. The event `ready` comes when the
-- box shows the first time.
-- After the prompt FAKE_AGENT_WORK, the agent works (event `working`, once drawn), as Claude
-- Code 2.1.337 draws it: no reply yet, a spinner row above the box and `esc to interrupt` in
-- the footer, until a lone Esc (the Escape key: an ESC that no byte follows within the escape
-- timeout) interrupts it. Esc also interrupts the permission question (event `dialog closed`).
-- Either way the prompt's reply is `  ⎿  Interrupted · What should Claude do instead?`, the
-- box is back without the spinner and the hint, and the event `interrupted` comes once that is
-- drawn (after the event `escape dropped` of the Esc).
-- A prompt submitted while it works is queued, as Claude Code 2.1.337 does: saved in the
-- prompts file (event `submit`, then `queued`), shown below the transcript with `⎿  Queued ·
-- …` under it, and the empty box shows the placeholder `Press up to edit queued messages`. An
-- interrupt takes the queued prompts in, each with its reply (Claude Code's handling of them
-- then is not imitated).
-- It sets its terminal title (OSC 0, with a frame) as Claude Code 2.1.337 does: `✳ Claude Code`
-- once the box shows; with FAKE_AGENT_TITLE=<task>, a prompt sets `◐ <task>` while the agent
-- works on it (FAKE_AGENT_WORK) and `✳ <task>` otherwise, and an interrupt `✳ <task>` (Claude
-- Code's spinner turns, `◐ ◓ ◑ ◒`, are not imitated).
--
-- Two knobs make it slower than Claude Code 2.1.332 is: they are NOT what it does (it takes
-- a paste in at once and queues an Enter that comes right after, and takes a slash command
-- in within some 30 ms), but stand for an agent that takes a paste or a command in late,
-- which is what duet's waits guard against:
-- - FAKE_AGENT_PASTE_DELAY_MS: a paste shows that long after it is read, and an Enter read
--   before then is dropped (event `enter dropped`); keys typed meanwhile go in after it;
-- - FAKE_AGENT_COMMAND_DELAY_MS: a submitted slash command stays in the box that long, more
--   input joins it (an Enter is dropped), and what the box holds then is submitted.
--   FAKE_AGENT_MODE=claude            the Claude-like mode
--   FAKE_AGENT_PROMPTS=<path>         append each submitted prompt to <path>, a JSON string a line
--   FAKE_AGENT_DIALOG=trust|permission  show this dialog instead of the box at start (opencode-like:
--                                     whats-new)
--   FAKE_AGENT_ASK=<text>             ask a permission question after the prompt <text>
--   FAKE_AGENT_WORK=<text>            work after the prompt <text>, until an Esc (see above; in
--                                     the Codex-like, opencode-like and pi-like modes too;
--                                     Copilot-like: until a Ctrl+C; Kiro-like: until an Esc or
--                                     a Ctrl+C)
--   FAKE_AGENT_TITLE=<task>           the task in the terminal title a prompt sets (see above)
--   FAKE_AGENT_TEACH=<text>           show the teach-auto-mode dialog above the box after the
--                                     prompt <text>
--   FAKE_AGENT_ASK_ON_PASTE=<text>    ask a permission question when a paste that contains
--                                     <text> is read: the paste stays in the input, behind it
--   FAKE_AGENT_STATUS_LINE=<text>     a status line below the box
--   FAKE_AGENT_MENU=below             the slash-command menu below the box
--   FAKE_AGENT_PASTE_LINES=<n>        newlines that make a paste a summary (default 3)
--   FAKE_AGENT_PASTE_DELAY_MS=<n>     see above (default 0)
--   FAKE_AGENT_COMMAND_DELAY_MS=<n>   see above (default 0)
--   FAKE_AGENT_OSC9=<message>         the Codex-like mode's turn-end notification (see below)
--   FAKE_AGENT_FEATURES=<text>        what the Codex-like mode's `features list` prints (see
--                                     below)
--   FAKE_AGENT_VERSION=<x.y.z>        what `--version` (the first argument) prints before
--                                     ` (Claude Code)`, then it exits 0 (default 2.1.332)
--   FAKE_AGENT_LOST=<id>              started with `--resume <id>`, the Claude-like mode says that
--                                     there is no such conversation and exits with 1 (once
--                                     FAKE_AGENT_READY_FILE exists, when it is set)
--   FAKE_AGENT_DRAFT=<text>           the box holds <text> when it first shows, as typed (no
--                                     placeholder): the user's draft, or a prompt the agent put
--                                     back after an interrupt (in the opencode-like mode too)
--   FAKE_AGENT_DRAFT_MS=<n>           the user clears the draft <n> ms after the box shows, if
--                                     the box still holds just it (event `draft cleared`, once
--                                     drawn); unset: it stays
-- In this mode the arguments `--name <name>` (as Claude Code's) label the box's top rule with
-- the name at its right end, `…─── <name> ─` (cut with `…` when too long; see
-- claude_screen.lua's named_rule).
--
-- Codex-like mode (FAKE_AGENT_MODE=codex): it draws a screen like Codex CLI 0.173.0's (see
-- lua/duet/agents/codex/screen.lua and tests/captures/codex), so the real Codex adapter can
-- read it, from its top on every change: the transcript (each prompt as `› ` rows, then
-- `• echo: <its first line>`), the composer `› ` with the input (or the placeholder
-- `Ask Codex to do anything`), its later lines and wrapped rows indented by two spaces, a
-- blank row and the footer `  ? for shortcuts`. A paste of more than 1000 characters shows
-- as `[Pasted Content N chars]` (` #2`, ` #3`, … for more of one size in the draft, as Codex
-- numbers them) and is submitted as its text. With FAKE_AGENT_DIALOG=trust, the folder-trust
-- question (`› 1. Trust and continue`, `  2. Quit`, `  enter continue · esc cancel`) shows
-- first (event `dialog`): Up and Down move, Enter or a digit answers (event `dialog closed`;
-- 1 shows the composer, 2 exits with 1), a paste is dropped (event `paste dropped`). Enter submits (event `submit`,
-- once drawn, after the prompt is saved in FAKE_AGENT_PROMPTS); bytes read before the
-- composer shows (event `ready`) are dropped (event `input before ready`). `/exit` and the
-- file commands act as in the other modes, and warnings are events, as in the Claude-like
-- mode. After the prompt FAKE_AGENT_WORK, the agent works (event `working`, once drawn): no
-- reply yet, and Codex's status row `• Working (0s • esc to interrupt)` above the composer,
-- until a lone Esc interrupts it; the reply is then `■ Conversation interrupted - tell the
-- model what to do differently.`, the status row gone, and the event `interrupted` comes once
-- that is drawn. It has no other dialogs, no popups and no Shift+Enter.
-- With FAKE_AGENT_OSC9=<message>, a turn's end (the frame that first shows the reply to a
-- prompt, not one FAKE_AGENT_WORK works on) also writes Codex's desktop notification, after
-- that frame, at the composer's cursor (the empty composer's input, where Codex leaves it):
-- `ESC ] 9 ; <message> BEL`, wrapped in tmux's DCS passthrough (`ESC P tmux;`, the sequence
-- with each ESC doubled, `ESC \`) when its own env has a non-empty `TMUX` or `TMUX_PANE`
-- (codex-rs/tui/src/notifications/osc.rs, terminal_capabilities.rs). Nothing redraws over it
-- until the next change. Event `notified` once written (`notified tmux` when wrapped).
-- `--version` (the first argument) prints FAKE_AGENT_VERSION_LINE, default `codex-cli 0.173.0`
-- (duet turns its Codex hooks on from 0.150.0), and exits 0. `features list` (the two arguments
-- in a row, any before them, as Codex's `-c`) prints FAKE_AGENT_FEATURES, default
-- `hooks  stable  true` (one row per feature: name, stage, value), and exits 0.
--
-- opencode-like mode (FAKE_AGENT_MODE=opencode): it draws a screen like opencode 1.19.6's (see
-- lua/duet/agents/opencode/screen.lua and tests/captures/opencode), so the real opencode adapter
-- can read it, from its top on every change: the transcript (each prompt's first line as `  ┃`
-- rows, then `     echo: <its first line>`), the input box (`  ┃`, the input's rows `  ┃  <row>`
-- or, before the first prompt, the placeholder `Ask anything… "Fix broken tests"` (after it, a
-- blank `  ┃`), `  ┃`, the model's row, the edge `  ╹▀…`) and the footer `   ctrl+p commands`. A
-- paste of 3 lines or more, or of more than 150 characters, shows as `[Pasted ~N lines]` (N its
-- lines), as opencode's does, and is submitted as its text. Enter submits (event `submit`, once drawn, after the
-- prompt is saved in FAKE_AGENT_PROMPTS); bytes read before the box shows (event `ready`) are
-- dropped (event `input before ready`). With FAKE_AGENT_DIALOG=whats-new, opencode 2.5.1's
-- What's new dialog shows first (event `dialog`), drawn over the screen: its title row
-- (`What's new in 2.5.1  …  esc`) and the box's edge broken. After the prompt FAKE_AGENT_ASK, a
-- permission request replaces the box (event `dialog`). Enter or a lone Esc closes either (event
-- `dialog closed`; then `ready` after What's new); a paste is dropped meanwhile (event `paste
-- dropped`). After the prompt FAKE_AGENT_WORK, the agent works (event `working`): no reply, and
-- the footer's progress bar and `esc interrupt`, until a lone Esc (event `interrupted`).
-- FAKE_AGENT_PASTE_DELAY_MS (default 0) shows a paste that long after it is read, and drops an
-- Enter read before then (event `enter dropped`): it stands for a TUI that takes a paste in
-- late. FAKE_AGENT_MODEL_DELAY_MS (default 0) draws the box's model row empty for that long
-- after the box shows, as opencode 2.5.1 does on a cold start (event `model shown` once it is
-- drawn); an Enter before then submits nothing (event `enter without a model`: the real one
-- opens the dialog to connect a provider). `/exit` and the file commands act as in the other
-- modes, and warnings are events.
--
-- Copilot-like mode (FAKE_AGENT_MODE=copilot): it draws a screen like GitHub Copilot CLI 1.0.125's
-- (see lua/duet/agents/copilot/screen.lua and tests/captures/copilot), so the real Copilot adapter
-- can read it, from its top on every change: the transcript (each prompt's first line as
-- `  ❯ <line>`, then ` echo: <line>`), the input box (`╻▄…`, the input's rows `┃ <row>`, or `┃`
-- when empty, the edge `╹▀…`) and the footer ` Interactive · Manual Approval · / commands`.
-- Enter submits (event `submit`, once drawn, after the prompt is saved in FAKE_AGENT_PROMPTS);
-- bytes read before the box shows (event `ready`) are dropped (event `input before ready`).
-- With FAKE_AGENT_DIALOG=trust, the folder-trust dialog (`╭──╮`, `│ Confirm folder trust │`, …,
-- `esc to cancel`) shows first instead of the box (event `dialog`). After the prompt
-- FAKE_AGENT_ASK, the permission request (`Do you want to run this command?`) replaces the box
-- (event `dialog`), FAKE_AGENT_DIALOG_DELAY_MS (default 0) after it is submitted (the box and
-- the footer ` ● Working ctrl+c interrupt` show meanwhile: Copilot CLI 1.0.125 runs its
-- Notification hook mid-turn, before it draws the dialog). Enter
-- closes either (event `dialog closed`; then `ready` after the folder trust). A lone Esc declines
-- the folder trust (its `3. No (Esc)`: event `trust declined`, exit 1), and closes the
-- permission request and cancels its turn (events `dialog closed`, `interrupted`; ` ● Operation
-- cancelled by user` in the transcript); a paste is dropped meanwhile (event `paste dropped`).
-- With FAKE_AGENT_ASK_WORK=1, Enter on the permission request allows it and the agent works on
-- its prompt (event `working`), as after FAKE_AGENT_WORK: the allowed tool runs (no hook: the
-- test runs them). After the prompt FAKE_AGENT_WORK, the agent works (event `working`): no reply, and
-- the footer ` ● Working ctrl+c interrupt`, until Ctrl+C (byte 0x03, which the other modes
-- ignore) cancels it (event `interrupted`, the transcript as after an Esc). No Stop or other hook
-- runs: the test runs them. `/exit` and the file commands act as in the other modes, and
-- warnings are events.
--
-- Kiro-like mode (FAKE_AGENT_MODE=kiro): the Copilot-like mode's behaviour (the events, knobs and
-- keys above) on a screen like Kiro CLI 3.10.2's (see lua/duet/agents/kiro/screen.lua and
-- tests/captures/kiro), so the real Kiro adapter can read it: each prompt's first line under a
-- rule (`  <line>`), then `• echo: <line>` and `▸ Credits: … | Time: 1s`; the box (a rule, the
-- status row `duet-nvim · auto · ◔ 1%`, the cwd's row, a blank row, the prompt row `›  ask a
-- question or describe a task ↵`, or the input `› <row>` and `  <row>`s). Until it is ready
-- (FAKE_AGENT_READY_DELAY_MS, FAKE_AGENT_READY_FILE) the box shows at once with `•
-- Initializing...` above it and `›  Initializing · type to queue a message`, and bytes are
-- dropped (event `input before ready`). The folder trust (FAKE_AGENT_DIALOG=trust: `Trust this
-- workspace?`, `❯ Trust, continue`; Enter accepts, a lone Esc exits with 1) and the permission
-- request (FAKE_AGENT_ASK: `Run a command requires approval`, `❯ Allow once`, …) replace the
-- box. While FAKE_AGENT_WORK's turn runs, or FAKE_AGENT_ASK's before its request is drawn, the
-- prompt row is `›  Kiro is working · 1s · …`; a lone Esc or Ctrl+C cancels it (event
-- `interrupted`), its reply `▸ Time: 1s`, as an Esc on the permission request does.
--
-- pi-like mode (FAKE_AGENT_MODE=pi): it draws a screen like pi 1.10.0's (see
-- lua/duet/agents/pi/screen.lua and tests/captures/pi), so the real pi adapter can read it, from
-- its top on every change: the transcript (each prompt's first line as ` <line>`, then ` echo:
-- <line>`), the input box (a rule of `─` across the width, the input's rows from the first
-- column or a blank row when empty, a rule) and two footer rows (`~/project (main)`, the stats).
-- The screen is blank until it is ready (FAKE_AGENT_READY_DELAY_MS, FAKE_AGENT_READY_FILE), and
-- bytes read before then are dropped (event `input before ready`). A paste of more than 10
-- lines shows as `[paste #N +L lines]`, of more than 1000 characters as `[paste #N C chars]`, and
-- is submitted as its text. Enter submits (event `submit`, once drawn, after the prompt is saved
-- in FAKE_AGENT_PROMPTS). After the prompt FAKE_AGENT_ASK, an extension's select (` Allow?`,
-- ` → Yes`, `   No`, its key hint) replaces the box (event `dialog`); Enter or a lone Esc closes
-- it (event `dialog closed`), a paste is dropped meanwhile (event `paste dropped`). After the
-- prompt FAKE_AGENT_WORK, the agent works (event `working`): no reply, and the top rule
-- `── ⠋ Working ───…`, until a lone Esc (event `interrupted`; the reply ` Operation aborted`).
-- No hook runs: the test runs them. `/exit` and the file commands act as in the other modes,
-- and warnings are events.
--
-- stdout belongs to the terminal: diagnostics go to stderr.

local uv = vim.uv
-- Read once: vim.env is not allowed in the fast callbacks below.
local env = {}
local NAMES = {
  "RECORD",
  "EVENTS",
  "PRINT",
  "WRITE",
  "WRITE_CONTENT",
  "EXIT",
  "READY_DELAY_MS",
  "READY_FILE",
  "NEVER_READY",
  "DROP_EARLY",
  "ANIMATE_MS",
  "INFO",
  "MODE",
  "PROMPTS",
  "DIALOG",
  "ASK",
  "WORK",
  "TITLE",
  "TEACH",
  "ASK_ON_PASTE",
  "STATUS_LINE",
  "MENU",
  "PASTE_LINES",
  "PASTE_DELAY_MS",
  "COMMAND_DELAY_MS",
  "VERSION",
  "VERSION_LINE",
  "OSC9",
  "MODEL_DELAY_MS",
  "DIALOG_DELAY_MS",
  "ASK_WORK",
  "FEATURES",
  "LOST",
  "DRAFT",
  "DRAFT_MS",
}
for _, name in ipairs(NAMES) do
  env["FAKE_AGENT_" .. name] = os.getenv("FAKE_AGENT_" .. name)
end
-- tmux's, which Codex reads to wrap its escapes (FAKE_AGENT_OSC9).
env.TMUX = os.getenv("TMUX")
env.TMUX_PANE = os.getenv("TMUX_PANE")

---Whether the Claude-like mode is on (see the header).
local claude = env.FAKE_AGENT_MODE == "claude"
---Whether the Codex-like mode is on (see the header).
local codex = env.FAKE_AGENT_MODE == "codex"
---Whether the opencode-like mode is on (see the header).
local opencode = env.FAKE_AGENT_MODE == "opencode"
---Whether the Copilot-like mode is on (see the header).
local copilot = env.FAKE_AGENT_MODE == "copilot"
---Whether the Kiro-like mode is on (see the header).
local kiro = env.FAKE_AGENT_MODE == "kiro"
---Whether the pi-like mode is on (see the header).
local pi = env.FAKE_AGENT_MODE == "pi"
---Whether the mode draws a whole screen (Claude-like, Codex-like, opencode-like, Copilot-like,
---Kiro-like or pi-like), not a `fake> ` line.
local full_screen = claude or codex or opencode or copilot or kiro or pi

-- `--version` as its first argument, in the Claude-like mode: say the version, as Claude Code
-- does, and exit (duet asks it before the first session: duet.launch's agent_version()).
-- selene: allow(global_usage)
if claude and (_G.arg or {})[1] == "--version" then
  io.write((env.FAKE_AGENT_VERSION or "2.1.332") .. " (Claude Code)\n")
  os.exit(0)
end
-- `--resume <id>` of a conversation that is not on disk, as Claude Code 2.1.348 answers it.
if claude and env.FAKE_AGENT_LOST then
  -- selene: allow(global_usage)
  local args = _G.arg or {}
  for i = 1, #args - 1 do
    if args[i] == "--resume" and args[i + 1] == env.FAKE_AGENT_LOST then
      while env.FAKE_AGENT_READY_FILE and not vim.uv.fs_stat(env.FAKE_AGENT_READY_FILE) do
        vim.uv.sleep(20) -- wait-ok: the fake's own poll, before its event loop runs
      end
      io.write("No conversation found with session ID: " .. env.FAKE_AGENT_LOST .. "\r\n")
      os.exit(1)
    end
  end
end
-- In another mode, with FAKE_AGENT_VERSION_LINE: print that line and exit (Kiro CLI's
-- `kiro-cli 3.10.2`).
-- selene: allow(global_usage)
if not claude and env.FAKE_AGENT_VERSION_LINE and (_G.arg or {})[1] == "--version" then
  io.write(env.FAKE_AGENT_VERSION_LINE .. "\n")
  os.exit(0)
end
-- In the Codex-like mode, always (Codex CLI's `codex-cli 0.173.0`).
-- selene: allow(global_usage)
if env.FAKE_AGENT_MODE == "codex" and (_G.arg or {})[1] == "--version" then
  io.write("codex-cli 0.173.0\n")
  os.exit(0)
end
-- In the Codex-like mode, `features list` (any arguments before it): FAKE_AGENT_FEATURES.
if codex then
  -- selene: allow(global_usage)
  local args = _G.arg or {}
  for i = 1, #args - 1 do
    if args[i] == "features" and args[i + 1] == "list" then
      io.write((env.FAKE_AGENT_FEATURES or "hooks  stable  true") .. "\n")
      os.exit(0)
    end
  end
end

-- FAKE_AGENT_DRAFT (the Claude-like and opencode-like modes): text in the input box when it first
-- shows, as typed, and FAKE_AGENT_DRAFT_MS: how long after that the user clears it.
local DRAFT = env.FAKE_AGENT_DRAFT ~= "" and env.FAKE_AGENT_DRAFT or nil
local DRAFT_MS = tonumber(env.FAKE_AGENT_DRAFT_MS)

---With a draft that the user clears (FAKE_AGENT_DRAFT_MS), call `clear` that long from now.
---@param clear fun()
local function clear_draft_later(clear)
  if not DRAFT or not DRAFT_MS then
    return
  end
  local timer = assert(uv.new_timer())
  timer:start(DRAFT_MS, 0, function()
    timer:close()
    clear()
  end)
end

local PROMPT = "fake> "
local PASTE_START = "\27[200~"
local PASTE_END = "\27[201~"

local input = "" -- the input box: what has been typed or pasted since the last submit
local pending = "" -- bytes read but not parsed yet: the start of an escape sequence
local pasting = false
local paste = "" -- the text of the paste being read
local ready = false
local exit_code = nil ---@type integer|nil

local function out(text)
  io.write(text)
  io.flush()
end

---Note an event in the events file, for a test to wait on.
---@param name string
local function event(name)
  local path = env.FAKE_AGENT_EVENTS
  if not path or path == "" then
    return
  end
  local file = io.open(path, "ab")
  if file then
    file:write(name .. "\n")
    file:close()
  end
end

---Report a problem on stderr: stdout is the terminal. The Claude-like and Codex-like modes
---draw a full screen, which a line on the terminal would scroll into the scrollback, so there
---it is an event `warning <msg>` instead.
---@param msg string
local function warn(msg)
  if full_screen then
    event("warning " .. msg)
    return
  end
  -- selene: allow(incorrect_standard_library_use)
  io.stderr:write("fake_agent: " .. msg .. "\n")
end

local width = 80 -- the terminal's columns, read at start and on SIGWINCH
local height = 24 -- and its rows
local drawn = 0 -- cells of the prompt line as drawn last: it wraps over several rows

---Read the terminal's size (`stty` reads stdin, the terminal).
local function read_width()
  local stty = io.popen("stty size 2>/dev/null")
  if not stty then
    return
  end
  local rows, columns = (stty:read("*a") or ""):match("^%s*(%d+)%s+(%d+)")
  stty:close()
  rows, columns = tonumber(rows), tonumber(columns)
  if columns and columns > 0 then
    width = columns
  end
  if rows and rows > 0 then
    height = rows
  end
end

---Write the info file (FAKE_AGENT_INFO), with the terminal's size now. It is written beside,
---then renamed over it, so a reader never sees half of it.
local function write_info()
  local path = env.FAKE_AGENT_INFO
  if not path or path == "" then
    return
  end
  local info = {
    -- selene: allow(global_usage)
    args = vim.list_slice(_G.arg or {}),
    env = vim.fn.environ(),
    cwd = uv.cwd(),
    pid = uv.os_getpid(),
    rows = height,
    columns = width,
  }
  -- Beside it and per process: two agents (e.g. an exit, then a restart) never share it.
  local tmp = ("%s.%d.tmp"):format(path, uv.os_getpid())
  local file, err = io.open(tmp, "wb")
  if not file then
    warn("cannot write the info: " .. tostring(err))
    return
  end
  file:write(vim.json.encode(info))
  file:close()
  local renamed, rename_err = uv.fs_rename(tmp, path)
  if not renamed then
    uv.fs_unlink(tmp)
    warn("cannot write the info: " .. tostring(rename_err))
  end
end

---Cells `text` takes: its UTF-8 characters, all taken as one cell wide.
---@param text string
---@return integer
local function cells(text)
  return #text:gsub("[\128-\191]", "")
end

---`text` with its control characters, but newlines and tabs, in caret notation (`^[` for
---ESC, `^?` for DEL): written as is, they would act on the terminal.
---@param text string
---@return string
local function carets(text)
  return (text:gsub("[%z\1-\8\11-\31\127]", function(c)
    return "^" .. string.char((c:byte() + 64) % 128)
  end))
end

---`line` cut into rows of at most `n` characters (UTF-8 characters, each one cell), for the
---Codex-like and opencode-like modes.
---@param line string
---@param n integer
---@return string[]
local function wrap(line, n)
  local rows, row, count = {}, "", 0
  for char in line:gmatch("[%z\1-\127\192-\255][\128-\191]*") do
    if count == n then
      rows[#rows + 1] = row
      row, count = "", 0
    end
    row, count = row .. char, count + 1
  end
  rows[#rows + 1] = row
  return rows
end

---The input as the prompt line shows it, one row of cells: newlines and tabs as spaces,
---other control characters in caret notation (see carets), so each cell is counted.
---@param text string
---@return string
local function display(text)
  return (carets(text):gsub("[\n\t]", " "))
end

---Draw the prompt line again, over all the rows it took: the prompt and the input (see
---display).
local function redraw()
  -- Exiting: drawing the prompt again would look ready.
  if not ready or exit_code ~= nil then
    return
  end
  local line = PROMPT .. display(input)
  local up = math.max(1, math.ceil(drawn / width)) - 1
  out("\r" .. (up > 0 and ("\27[" .. up .. "A") or "") .. "\27[J" .. line)
  drawn = cells(line)
end

local function record(data)
  local path = env.FAKE_AGENT_RECORD
  if not path or path == "" then
    return
  end
  local file, err = io.open(path, "ab")
  if not file then
    warn("cannot record: " .. tostring(err))
    return
  end
  file:write(data)
  file:close()
end

---What the parser hands keys and pastes to: the `fake> ` prompt's, or the Claude-like
---mode's (below). Declared here for the file commands, which draw the screen again.
local keys

-- File commands (see the header). They run in fast callbacks, so they use libuv and io
-- only, not vim.fn.

---Write `text` to `path`, replacing what it held, in place.
---@param path string
---@param text string
---@return boolean ok, string? err
local function write_text(path, text)
  local file, err = io.open(path, "wb")
  if not file then
    return false, err
  end
  file:write(text)
  file:close()
  return true
end

---Create `path` and its parents.
---@param path string
---@return boolean ok, string? err
local function mkdir_p(path)
  local stat = uv.fs_stat(path)
  if stat then
    return stat.type == "directory", path .. ": not a directory"
  end
  local parent = path:match("^(.*)/[^/]+$")
  if parent and parent ~= "" then
    local ok, err = mkdir_p(parent)
    if not ok then
      return false, err
    end
  end
  local ok, err = uv.fs_mkdir(path, 493) -- 0755
  return ok ~= nil, err
end

---Remove a file, or a directory and all in it.
---@param path string
---@return boolean ok, string? err
local function rm_r(path)
  local stat, stat_err = uv.fs_lstat(path)
  if not stat then
    return false, stat_err
  end
  if stat.type == "directory" then
    local dir, err = uv.fs_scandir(path)
    if not dir then
      return false, err
    end
    while true do
      local name = uv.fs_scandir_next(dir)
      if not name then
        break
      end
      local ok, rm_err = rm_r(path .. "/" .. name)
      if not ok then
        return false, rm_err
      end
    end
    local ok, rmdir_err = uv.fs_rmdir(path)
    return ok ~= nil, rmdir_err
  end
  local ok, err = uv.fs_unlink(path)
  return ok ~= nil, err
end

local FILE_COMMANDS = {
  write = function(path, text)
    return write_text(path, text .. "\n")
  end,
  replace = function(path, text)
    local dir, base = path:match("^(.-)([^/]*)$")
    local tmp = dir .. "." .. base .. ".fake_agent.tmp"
    local ok, err = write_text(tmp, text .. "\n")
    if not ok then
      return false, err
    end
    local renamed, rename_err = uv.fs_rename(tmp, path)
    if not renamed then
      uv.fs_unlink(tmp)
    end
    return renamed ~= nil, rename_err
  end,
  mkdir = function(path, text)
    if text ~= "" then
      return false, "takes a path only"
    end
    return mkdir_p(path)
  end,
  rm = function(path, text)
    if text ~= "" then
      return false, "takes a path only"
    end
    return rm_r(path)
  end,
}

---Run one file command, e.g. `/write a.txt v2`.
---@param line string
local function file_command(line)
  local verb, path, text = line:match("^/(%a+) (%S+) ?(.*)$")
  local ok, err = FILE_COMMANDS[verb](path, (text:gsub("\\n", "\n")))
  if ok then
    event(("done %s %s"):format(verb, path))
  else
    warn(("%s: %s"):format(line, tostring(err)))
    event("fs error")
  end
end

---Run `line` as file commands joined by ` && `, or `/later <ms> <commands>`. Returns false,
---running nothing, unless each part is a file command; when the first part is one, that is
---a warning and an event `fs error` (a mistyped chain).
---@param line string
---@return boolean
local function file_commands(line)
  local ms, rest = line:match("^/later (%d+) (.+)$")
  if ms then
    local timer = assert(uv.new_timer())
    timer:start(tonumber(ms) --[[@as integer]], 0, function()
      timer:close()
      -- Off the prompt line: a warning goes on rows of its own, and the prompt below it.
      -- The Claude-like and Codex-like modes draw their whole screen again instead.
      if not full_screen then
        local up = math.max(1, math.ceil(drawn / width)) - 1
        out("\r" .. (up > 0 and ("\27[" .. up .. "A") or "") .. "\27[J")
        drawn = 0
      end
      -- A chain that starts with a file command has been reported.
      if not file_commands(rest) and not FILE_COMMANDS[rest:match("^/(%a+) %S") or ""] then
        warn(("%q: not file commands"):format(rest))
        event("fs error")
      end
      if full_screen then
        keys.announce("later drawn")
      end
      keys.redraw()
    end)
    return true
  end
  local parts = vim.split(line, " && ", { plain = true })
  for i, part in ipairs(parts) do
    local verb = part:match("^/(%a+) %S")
    if not (verb and FILE_COMMANDS[verb]) then
      if i > 1 then
        warn(("%q: %q is not a file command, nothing run"):format(line, part))
        event("fs error")
      end
      return false
    end
  end
  for _, part in ipairs(parts) do
    file_command(part)
  end
  return true
end

---Act on a submitted line, in either mode: run its file commands, or exit on `/exit` or
---`/exit <code>`.
---@param text string
---@return boolean exiting
local function act_on(text)
  file_commands(text)
  if text == "/exit" then
    exit_code = 0
    return true
  end
  local code = tonumber(text:match("^/exit (%d+)$"))
  -- An exit status is a byte: 256 would wrap to 0.
  if code and code <= 255 then
    exit_code = code
    return true
  elseif vim.startswith(text, "/exit") then
    warn(("%q: not `/exit` or `/exit <code>` with <code> 0 to 255, no exit"):format(text))
  end
  return false
end

local function submit()
  local text = input
  input = ""
  out("\r\n" .. "echo: " .. carets(text):gsub("\n", "\r\n") .. "\r\n")
  drawn = 0
  event("submit")
  if not act_on(text) then
    redraw()
  end
end

---How many bytes at the end of `data` could start `marker`.
---@param data string
---@param marker string
---@return integer
local function partial_tail(data, marker)
  for n = math.min(#marker - 1, #data), 1, -1 do
    if data:sub(-n) == marker:sub(1, n) then
      return n
    end
  end
  return 0
end

---`text` without its last UTF-8 character: its lead byte and continuation bytes.
---@param text string
---@return string
local function drop_last(text)
  local last = text:find("[%z\1-\127\192-\255][\128-\191]*$") or (#text + 1)
  return text:sub(1, last - 1)
end

keys = {
  ---A printable byte.
  ---@param c string
  char = function(c)
    input = input .. c
  end,
  enter = submit,
  delete = function()
    input = drop_last(input)
  end,
  ---An escape sequence, e.g. an arrow key (`ESC [ B`); ignored.
  ---@param _ string
  escape = function(_) end,
  ---A whole bracketed paste, without its markers.
  ---@param text string
  paste = function(text)
    input = input .. text
  end,
  redraw = redraw,
  become_ready = function()
    ready = true
    redraw()
    event("ready")
  end,
}
if env.FAKE_AGENT_DROP_EARLY == "1" then
  ---Whether the prompt is drawn: input before it is dropped (FAKE_AGENT_DROP_EARLY).
  keys.started = function()
    return ready
  end
end

-- The Claude-like mode (see the header). -------------------------------------

---Append `text` to the prompts file, a JSON string on a line.
---@param text string
local function save_prompt(text)
  local path = env.FAKE_AGENT_PROMPTS
  if not path or path == "" then
    return
  end
  local file, err = io.open(path, "ab")
  if not file then
    warn("cannot save the prompt: " .. tostring(err))
    return
  end
  file:write(vim.json.encode(text) .. "\n")
  file:close()
end

---Write all of `data` to the terminal. The terminal's file is non-blocking once stdin is
---read through libuv (stdin and stdout share it), so a write larger than the pty takes at
---once comes back short, or with EAGAIN: write the rest until it is all written.
---@param data string
local function write_all(data)
  io.flush()
  local deadline = uv.hrtime() + 5e9
  while data ~= "" do
    local n, err, name = uv.fs_write(1, data)
    if n then
      data = data:sub(n + 1)
    elseif name ~= "EAGAIN" or uv.hrtime() > deadline then
      warn("cannot write to the terminal: " .. tostring(err))
      return
    else
      uv.sleep(1) -- wait-ok: the fake's own process, retrying a full pty
    end
  end
end

if claude then
  local own_dir = debug.getinfo(1, "S").source:sub(2):match("^(.*)/[^/]*$") or "."
  local screen = dofile(own_dir .. "/claude_screen.lua")
  local PASTE_LINES = tonumber(env.FAKE_AGENT_PASTE_LINES) or screen.PASTE_LINES
  local PASTE_DELAY_MS = tonumber(env.FAKE_AGENT_PASTE_DELAY_MS) or 0
  local COMMAND_DELAY_MS = tonumber(env.FAKE_AGENT_COMMAND_DELAY_MS) or 0

  ---@type duet.e2e.ClaudeState
  local state = {
    cwd = uv.cwd() or "",
    home = os.getenv("HOME"),
    started = false,
    transcript = {},
    input = DRAFT or "",
    placeholder = DRAFT == nil,
    summary = false,
    menu_below = env.FAKE_AGENT_MENU == "below",
  }
  if env.FAKE_AGENT_STATUS_LINE and env.FAKE_AGENT_STATUS_LINE ~= "" then
    state.status_line = env.FAKE_AGENT_STATUS_LINE
  end
  -- `--name <name>`, as Claude Code takes it: the name labels the box's top rule.
  -- selene: allow(global_usage)
  local args = _G.arg or {}
  for i = 1, #args - 1 do
    if args[i] == "--name" then
      state.name = args[i + 1]
    end
  end
  local box_shown = false -- the box has shown: `ready` came
  local pastes = {} -- summary -> the pasted text
  local paste_count = 0
  -- Pastes still to show in the box, and the keys typed after them, in order: a string is
  -- text to add, false a delete.
  local arriving = nil ---@type (string|false)[]|nil
  local announced = {} -- events of the screen being drawn, written once it is (see draw)
  local menu_seen = false -- the menu has been drawn since the last prompt (event `menu …`)
  local summary_seen = false -- a paste summary has (event `summary`)
  local taking_command = false -- a slash command is being taken in
  local paste_timer = assert(uv.new_timer())
  local command_timer = assert(uv.new_timer())
  -- The terminal title (OSC 0), as Claude Code 2.1.337 sets it: `✳ Claude Code` once the box
  -- shows; with FAKE_AGENT_TITLE, a spinner and that task while it works, `✳` and the task
  -- after. Written with the next frame when it changed.
  local title = nil ---@type string|nil
  local title_written = nil ---@type string|nil

  ---Note an event of the screen being drawn: it is written once the screen is (see draw),
  ---so a test that waits on it finds the screen drawn.
  ---@param name string
  local function announce(name)
    announced[#announced + 1] = name
  end
  keys.announce = announce

  ---Draw the whole screen from its top, in one write. Each row is cleared before it is
  ---written, then the screen below the last one. No newline follows the last row, which
  ---never fills the last column (see claude_screen.render), so nothing scrolls.
  local function draw()
    -- Exiting: drawing the box again would look ready.
    if exit_code == nil then
      local frame = screen.render(state, width, height)
      local rows = {}
      for i, row in ipairs(frame) do
        rows[i] = "\27[2K" .. row
      end
      local osc = ""
      if title and title ~= title_written then
        title_written = title
        osc = "\27]0;" .. title .. "\7"
      end
      write_all(osc .. "\27[H" .. table.concat(rows, "\r\n") .. "\27[J")
      -- What the frame shows, for a test to check it was drawn: the slash-command menu and
      -- where its selected row is, above or below the box's prompt line; a paste summary.
      local menu_at, prompt_at
      for i, row in ipairs(frame) do
        if not menu_at and vim.startswith(row, screen.MENU_SELECTED .. "/") then
          menu_at = i
        elseif vim.startswith(row, screen.PROMPT) then
          prompt_at = i
        end
      end
      if menu_at and prompt_at and not menu_seen then
        menu_seen = true
        announce("menu " .. (menu_at < prompt_at and "above" or "below"))
      end
      if state.summary and not summary_seen then
        summary_seen = true
        announce("summary")
      end
    end
    local names = announced
    announced = {}
    for _, name in ipairs(names) do
      event(name)
    end
  end

  local function show_box()
    if not box_shown then
      box_shown = true
      title = title or "✳ Claude Code"
      announce("ready")
      clear_draft_later(function()
        if state.input == DRAFT then
          state.input = ""
        end
        announce("draft cleared")
        draw()
      end)
    end
  end

  ---@param kind "trust"|"permission"|"teach"
  local function open_dialog(kind)
    state.dialog = { kind = kind, selected = 1 }
    announce("dialog")
  end

  local function close_dialog()
    state.dialog = nil
    announce("dialog closed")
    show_box()
  end

  ---Answer the dialog with its choice `n`.
  ---@param n integer
  local function choose(n)
    if state.dialog.kind == "trust" and n == 1 then
      exit_code = 1 -- No, exit
      return
    end
    close_dialog()
  end

  ---The prompt with each paste summary replaced by its text.
  ---@param text string
  ---@return string
  local function expand(text)
    for summary, full in pairs(pastes) do
      local s, e = text:find(summary, 1, true)
      while s do
        text = text:sub(1, s - 1) .. full .. text:sub(e + 1)
        s, e = text:find(summary, s + #full, true)
      end
    end
    return text
  end

  ---Take a prompt in: into the transcript, the box emptied.
  ---@param text string
  local function take_in(text)
    text = expand(text)
    state.input = ""
    state.placeholder = false
    state.summary = false
    pastes = {}
    menu_seen, summary_seen = false, false
    if state.working then
      -- Queued until the turn ends; the empty box shows the queued-messages placeholder.
      state.queued = state.queued or {}
      state.queued[#state.queued + 1] = text
      save_prompt(text)
      announce("submit")
      announce("queued")
      return
    end
    state.transcript[#state.transcript + 1] = text
    save_prompt(text)
    announce("submit")
    local task = env.FAKE_AGENT_TITLE ~= "" and env.FAKE_AGENT_TITLE or nil
    if task then
      title = "✳ " .. task
    end
    if act_on(text) then
      return
    elseif env.FAKE_AGENT_WORK and text == env.FAKE_AGENT_WORK then
      title = task and "◐ " .. task or title
      state.working = #state.transcript
      announce("working")
    elseif env.FAKE_AGENT_ASK and text == env.FAKE_AGENT_ASK then
      open_dialog("permission")
    elseif env.FAKE_AGENT_TEACH and text == env.FAKE_AGENT_TEACH then
      open_dialog("teach")
    end
  end

  ---Whether the box holds a paste summary (the footer then says so).
  local function update_summary()
    state.summary = false
    for summary in pairs(pastes) do
      state.summary = state.summary or state.input:find(summary, 1, true) ~= nil
    end
  end

  ---@param text string
  local function add_input(text)
    state.input = state.input .. text
    state.placeholder = false
    update_summary()
  end

  ---Delete the last character, or the whole paste summary the input ends with.
  local function delete_input()
    for summary in pairs(pastes) do
      if vim.endswith(state.input, summary) then
        state.input = state.input:sub(1, #state.input - #summary)
        update_summary()
        return
      end
    end
    state.input = drop_last(state.input)
    update_summary()
  end

  ---Show the pastes still arriving, and the keys typed after them, in order.
  local function take_arriving()
    if not arriving then
      return
    end
    paste_timer:stop()
    local items = arriving
    arriving = nil
    for _, item in ipairs(items) do
      if item then
        add_input(item)
      else
        delete_input()
      end
    end
  end

  keys.char = function(c)
    if state.dialog then
      -- The trust dialog takes no digits.
      local n = tonumber(c)
      local spec = ({ permission = screen.PERMISSION, teach = screen.TEACH })[state.dialog.kind]
      if spec and n and n >= 1 and n <= #spec.choices then
        choose(n)
      end
      return
    elseif arriving then
      arriving[#arriving + 1] = c -- after the paste still arriving
      return
    end
    add_input(c)
  end

  keys.enter = function()
    if state.dialog then
      choose(state.dialog.selected)
      return
    elseif arriving or taking_command then
      event("enter dropped")
      return
    elseif state.input:sub(-1) == "\\" then
      state.input = state.input:sub(1, -2) .. "\n"
      return
    end
    local menu = screen.menu(state.input)
    if #menu > 0 then
      state.input = menu[1].name
    end
    if vim.trim(state.input) == "" then
      return
    elseif state.input:sub(1, 1) == "/" and COMMAND_DELAY_MS > 0 then
      -- Until it is taken in, the command stays in the box, and more input joins it.
      taking_command = true
      command_timer:start(COMMAND_DELAY_MS, 0, function()
        taking_command = false
        -- A paste that came after the command joins it, even if it hasn't shown yet.
        take_arriving()
        take_in(state.input)
        draw()
      end)
      return
    end
    take_in(state.input)
  end

  keys.delete = function()
    if state.dialog then
      return
    elseif arriving then
      arriving[#arriving + 1] = false
      return
    end
    delete_input()
  end

  keys.escape = function(seq)
    local dialog = state.dialog
    if not dialog or dialog.kind ~= "trust" then
      return
    end
    local move = ({ A = -1, B = 1 })[seq:sub(-1)]
    if move then
      dialog.selected = math.min(#screen.TRUST.choices, math.max(1, dialog.selected + move))
    end
  end

  ---The Escape key: interrupts the work on a prompt, or the permission question. Nothing
  ---elsewhere.
  ---@return boolean acted
  keys.lone_escape = function()
    local dialog = state.dialog
    local prompt = state.working
    if dialog and dialog.kind == "permission" then
      prompt = #state.transcript
      close_dialog()
    elseif dialog or not prompt then
      return false
    end
    state.working = nil
    if env.FAKE_AGENT_TITLE and env.FAKE_AGENT_TITLE ~= "" then
      title = "✳ " .. env.FAKE_AGENT_TITLE
    end
    local interrupted = state.interrupted or {}
    interrupted[prompt] = true
    state.interrupted = interrupted
    -- The queued prompts are taken in now, each with its reply.
    vim.list_extend(state.transcript, state.queued or {})
    state.queued = nil
    announce("interrupted")
    return true
  end

  keys.paste = function(text)
    if state.dialog then
      if state.dialog.kind == "teach" then
        event("paste dropped")
      end
      return
    end
    if env.FAKE_AGENT_ASK_ON_PASTE and text:find(env.FAKE_AGENT_ASK_ON_PASTE, 1, true) then
      -- A question that comes while the paste goes in: it is in the input once answered.
      open_dialog("permission")
    end
    local _, newlines = text:gsub("\n", "")
    local shown = text
    if newlines >= PASTE_LINES or #text >= screen.PASTE_LONG then
      paste_count = paste_count + 1
      if newlines > 0 then
        shown = screen.PASTE_SUMMARY:format(paste_count, newlines)
      else
        shown = screen.PASTE_SUMMARY_LONG:format(paste_count)
      end
      pastes[shown] = text
    end
    local delay = PASTE_DELAY_MS
    if delay <= 0 and not arriving then
      add_input(shown)
      return
    end
    if arriving then
      arriving[#arriving + 1] = shown
      return
    end
    arriving = { shown }
    paste_timer:start(delay, 0, function()
      take_arriving()
      draw()
    end)
  end

  keys.redraw = draw

  keys.become_ready = function()
    state.started = true
    local kind = env.FAKE_AGENT_DIALOG
    if kind == "trust" or kind == "permission" then
      open_dialog(kind)
    else
      show_box()
    end
    draw()
  end

  ---Whether the box (or a dialog) is up: input before it is dropped.
  keys.started = function()
    return state.started
  end
end

-- The Codex-like mode (see the header). --------------------------------------

if codex then
  local PROMPT_ROW = "\226\128\186 " -- `› `
  local PLACEHOLDER = "Ask Codex to do anything"
  local FOOTER = "  ? for shortcuts"
  local PASTE_LONG = 1000 -- a longer paste shows as a summary, as Codex's does
  local shown = false -- the composer has shown: `ready` came
  local text = "" -- the composer's input
  local transcript = {} ---@type string[] prompts taken in, oldest first
  local working = nil ---@type integer|nil the prompt (its index in transcript) worked on
  local interrupted = {} ---@type table<integer, boolean> prompts whose work Esc interrupted
  local pastes = {} -- summary -> the pasted text, pending in the draft
  local announced = {}
  -- FAKE_AGENT_OSC9: the notification the next frame writes, at a turn's end.
  local notify = nil ---@type string|nil
  -- FAKE_AGENT_DIALOG=trust: the folder-trust question (onboarding/trust_directory.rs) before the
  -- composer; its selected option (1 or 2), nil once answered.
  local trust = env.FAKE_AGENT_DIALOG == "trust" and 1 or nil
  local TRUST_HEAD = {
    "",
    "  Folder access",
    "",
    "  Trust this folder? Codex can read, edit, and run files here.",
    "",
  }
  local TRUST_OPTIONS = { "Trust and continue", "Quit" }
  local TRUST_HINT = "  enter continue · esc cancel"
  -- Codex's status row while a turn runs (status_indicator_widget.rs), and its reply to an
  -- interrupted turn (chatwidget's interrupted_turn snapshots).
  local WORKING_ROW = "• Working (0s • esc to interrupt)"
  local INTERRUPTED = "■ Conversation interrupted - tell the model what to do differently."

  keys.announce = function(name)
    announced[#announced + 1] = name
  end

  ---The rows of `body` after `first` (`› `) and two spaces on later rows: its lines, each
  ---wrapped so no row fills the last column (nothing scrolls).
  ---@param rows string[]
  ---@param body string
  local function add_rows(rows, body)
    local first = true
    for _, line in ipairs(vim.split(carets(body):gsub("\t", " "), "\n", { plain = true })) do
      for _, part in ipairs(wrap(line, math.max(1, width - 3))) do
        rows[#rows + 1] = (first and PROMPT_ROW or "  ") .. part
        first = false
      end
    end
  end

  local function draw()
    if (shown or trust) and exit_code == nil then
      local rows = {}
      if trust then
        rows = vim.deepcopy(TRUST_HEAD)
        for n, option in ipairs(TRUST_OPTIONS) do
          rows[#rows + 1] = (n == trust and PROMPT_ROW or "  ") .. ("%d. %s"):format(n, option)
        end
        rows[#rows + 1] = ""
        rows[#rows + 1] = TRUST_HINT
      end
      for n, prompt in ipairs(trust and {} or transcript) do
        add_rows(rows, prompt)
        rows[#rows + 1] = ""
        if interrupted[n] then
          rows[#rows + 1] = INTERRUPTED
          rows[#rows + 1] = ""
        elseif n ~= working then
          -- Codex's reply: `• ` in the first column, wrapped rows indented.
          local echo = "echo: " .. carets(vim.split(prompt, "\n", { plain = true })[1])
          for i, part in ipairs(wrap(echo, math.max(1, width - 3))) do
            rows[#rows + 1] = (i == 1 and "• " or "  ") .. part
          end
          rows[#rows + 1] = ""
        end
      end
      if working and not trust then
        rows[#rows + 1] = WORKING_ROW
        rows[#rows + 1] = ""
      end
      local composer ---@type integer|nil the composer's row in `rows`
      if not trust then
        composer = #rows + 1
        add_rows(rows, text == "" and PLACEHOLDER or text)
        rows[#rows + 1] = ""
        rows[#rows + 1] = FOOTER
      end
      -- The bottom of it, as a TUI shows it.
      local frame = {}
      local top = math.max(1, #rows - height + 1)
      for i = top, #rows do
        frame[#frame + 1] = "\27[2K" .. rows[i]
      end
      write_all("\27[H" .. table.concat(frame, "\r\n") .. "\27[J")
      if notify and composer and text == "" then
        -- FAKE_AGENT_OSC9: at the empty composer's cursor, after the `› `.
        local osc = "\27]9;" .. notify .. "\7"
        local tmux = (env.TMUX or "") ~= "" or (env.TMUX_PANE or "") ~= ""
        if tmux then
          osc = "\27Ptmux;" .. (osc:gsub("\27", "\27\27")) .. "\27\\"
        end
        write_all(("\27[%d;3H"):format(composer - top + 1) .. osc)
        keys.announce(tmux and "notified tmux" or "notified")
      end
      notify = nil
    end
    local names = announced
    announced = {}
    for _, name in ipairs(names) do
      event(name)
    end
  end

  ---The prompt with each paste summary replaced by its text, the longest first: `[…] #2`
  ---before the `[…]` it starts with.
  ---@param prompt string
  ---@return string
  local function expand(prompt)
    local summaries = vim.tbl_keys(pastes)
    table.sort(summaries, function(a, b)
      return #a > #b
    end)
    for _, summary in ipairs(summaries) do
      local full = pastes[summary]
      local s, e = prompt:find(summary, 1, true)
      while s do
        prompt = prompt:sub(1, s - 1) .. full .. prompt:sub(e + 1)
        s, e = prompt:find(summary, s + #full, true)
      end
    end
    return prompt
  end

  ---Answer the trust question with option `n`: 1 shows the composer, 2 quits (exit 1).
  ---@param n integer
  local function answer(n)
    trust = nil
    keys.announce("dialog closed")
    if n == 2 then
      exit_code = 1
      return
    end
    shown = true
    keys.announce("ready")
  end

  keys.char = function(c)
    if trust then
      local n = tonumber(c)
      if n == 1 or n == 2 then
        answer(n)
      end
      return
    end
    text = text .. c
  end

  keys.enter = function()
    if trust then
      answer(trust)
      return
    elseif vim.trim(text) == "" then
      return
    end
    local prompt = expand(text)
    text = ""
    pastes = {}
    transcript[#transcript + 1] = prompt
    save_prompt(prompt)
    keys.announce("submit")
    if not act_on(prompt) and env.FAKE_AGENT_WORK and prompt == env.FAKE_AGENT_WORK then
      working = #transcript
      keys.announce("working")
    elseif env.FAKE_AGENT_OSC9 and env.FAKE_AGENT_OSC9 ~= "" then
      notify = env.FAKE_AGENT_OSC9
    end
  end

  ---The Escape key: interrupts the work on a prompt. Nothing elsewhere.
  ---@return boolean acted
  keys.lone_escape = function()
    if trust or not working then
      return false
    end
    interrupted[working] = true
    working = nil
    keys.announce("interrupted")
    return true
  end

  keys.delete = function()
    if trust then
      return
    end
    for summary in pairs(pastes) do
      if vim.endswith(text, summary) then
        text = text:sub(1, #text - #summary)
        return
      end
    end
    text = drop_last(text)
  end

  ---Up and Down move the trust question's selection; other sequences are ignored.
  ---@param seq string
  keys.escape = function(seq)
    local move = ({ A = -1, B = 1 })[seq:sub(-1)]
    if trust and move then
      trust = math.min(#TRUST_OPTIONS, math.max(1, trust + move))
    end
  end

  keys.paste = function(pasted)
    if trust then
      event("paste dropped") -- Codex's onboarding takes no paste
      return
    end
    -- Characters, as Codex counts them: UTF-8 lead bytes (cells() counts the same way).
    local chars = cells(pasted)
    if chars > PASTE_LONG then
      -- As Codex numbers them (chat_composer.rs, next_large_paste_placeholder): the first
      -- pending paste of a size has no suffix, the next ones ` #2`, ` #3`, … after the largest
      -- suffix pending; a submit clears them.
      local base = ("[Pasted Content %d chars]"):format(chars)
      local max = 0
      for placeholder in pairs(pastes) do
        if placeholder == base then
          max = math.max(max, 1)
        elseif vim.startswith(placeholder, base .. " #") then
          max = math.max(max, tonumber(placeholder:sub(#base + 3)) or 0)
        end
      end
      local summary = max == 0 and base or ("%s #%d"):format(base, max + 1)
      pastes[summary] = pasted
      pasted = summary
    end
    text = text .. pasted
  end

  keys.redraw = draw

  keys.become_ready = function()
    if trust then
      keys.announce("dialog")
    else
      shown = true
      keys.announce("ready")
    end
    draw()
  end

  ---Whether the composer (or the trust question) is up: input before it is dropped.
  keys.started = function()
    return shown or trust ~= nil
  end
end

-- The opencode-like mode (see the header). -----------------------------------

if opencode then
  local BAR = "  \226\148\131" -- `  ┃`
  local PLACEHOLDER = 'Ask anything\226\128\166 "Fix broken tests"'
  local MODEL = BAR .. "  Build \194\183 Big Pickle OpenCode"
  local CORNER, HALF = "\226\149\185", "\226\150\128" -- `╹`, `▀`
  local IDLE = "   ctrl+p commands"
  local WORKING =
    "   \226\172\157\226\172\157\226\172\157\226\172\157\226\150\160\226\150\160\226\150\160\226\150\160  esc interrupt"
  -- The permission request that replaces the box, as opencode 1.19.6 draws it.
  local PERMISSION = {
    BAR,
    BAR .. "  \226\150\179 Permission required",
    BAR .. "    \226\134\144 Access external directory /etc",
    BAR,
    BAR .. "   Allow once   Allow always   Reject          enter confirm",
    BAR,
  }
  local PASTE_DELAY_MS = tonumber(env.FAKE_AGENT_PASTE_DELAY_MS) or 0
  local MODEL_DELAY_MS = tonumber(env.FAKE_AGENT_MODEL_DELAY_MS) or 0
  local model_shown = MODEL_DELAY_MS <= 0 -- the box's model row names the model
  local shown = false -- the box has shown: `ready` came
  local text = DRAFT or "" -- the box's input
  local transcript = {} ---@type string[] prompts taken in, oldest first
  local working = nil ---@type integer|nil the prompt (its index in transcript) worked on
  local interrupted = {} ---@type table<integer, boolean> prompts whose work Esc interrupted
  -- The dialog up: v2's What's new at start (FAKE_AGENT_DIALOG=whats-new), over the box, or the
  -- permission request of FAKE_AGENT_ASK, instead of it.
  local dialog = env.FAKE_AGENT_DIALOG == "whats-new" and "whats-new" or nil ---@type string|nil
  local arriving = nil ---@type string[]|nil pastes and keys still to show (FAKE_AGENT_PASTE_DELAY_MS)
  local pastes = {} ---@type { summary: string, text: string }[] summaries in the input, in order
  local paste_timer = assert(uv.new_timer())
  local announced = {}

  keys.announce = function(name)
    announced[#announced + 1] = name
  end

  ---Add `rows` of `body` to `rows`: `  ┃  ` and each wrapped row of its lines (a blank line `  ┃`).
  ---@param rows string[]
  ---@param body string
  local function add_rows(rows, body)
    for _, line in ipairs(vim.split(carets(body):gsub("\t", " "), "\n", { plain = true })) do
      for _, part in ipairs(wrap(line, math.max(1, width - 6))) do
        rows[#rows + 1] = part == "" and BAR or (BAR .. "  " .. part)
      end
    end
  end

  local function draw()
    if (shown or dialog) and exit_code == nil then
      local rows = {}
      for n, prompt in ipairs(transcript) do
        rows[#rows + 1] = BAR
        add_rows(rows, vim.split(prompt, "\n", { plain = true })[1])
        rows[#rows + 1] = BAR
        rows[#rows + 1] = ""
        if interrupted[n] then
          rows[#rows + 1] = "     Interrupted"
          rows[#rows + 1] = ""
        elseif n ~= working then
          local echo = "echo: " .. carets(vim.split(prompt, "\n", { plain = true })[1])
          for _, part in ipairs(wrap(echo, math.max(1, width - 6))) do
            rows[#rows + 1] = "     " .. part
          end
          rows[#rows + 1] = ""
        end
      end
      if dialog == "permission" then
        vim.list_extend(rows, PERMISSION)
      else
        rows[#rows + 1] = BAR
        -- The placeholder only on the home screen, before the first prompt.
        add_rows(rows, (text == "" and #transcript == 0) and PLACEHOLDER or text)
        rows[#rows + 1] = BAR
        rows[#rows + 1] = model_shown and MODEL or BAR
        -- A session's box ends two columns short of the right edge, as in opencode 2.5.1's
        -- captures (115 of `▀` at 120 columns, tests/captures/opencode/real-2.5.1-prompt-put-back).
        -- The home screen's box is drawn the same: its centred, narrower box is not modelled.
        local edge = "  " .. CORNER .. HALF:rep(math.max(1, width - 5))
        if dialog == "whats-new" then
          -- The dialog's body is drawn over the edge: it breaks.
          edge = "  " .. CORNER .. HALF:rep(6) .. "    Faster desktop tab strip    " .. HALF:rep(8)
        end
        rows[#rows + 1] = edge
        rows[#rows + 1] = working and WORKING or IDLE
      end
      -- The bottom of it, as a TUI shows it.
      local top = math.max(1, #rows - height + 1)
      local frame = {}
      for i = top, #rows do
        frame[#frame + 1] = rows[i]
      end
      if dialog == "whats-new" then
        -- Over the first rows: its title row and its button.
        while #frame < 4 do
          frame[#frame + 1] = ""
        end
        frame[1] = "          What's new in 2.5.1          esc"
        frame[3] = "                              ok enter"
      end
      for i, row in ipairs(frame) do
        frame[i] = "\27[2K" .. row
      end
      write_all("\27[H" .. table.concat(frame, "\r\n") .. "\27[J")
    end
    local names = announced
    announced = {}
    for _, name in ipairs(names) do
      event(name)
    end
  end

  local function close_dialog()
    local was = dialog
    dialog = nil
    keys.announce("dialog closed")
    if was == "whats-new" then
      shown = true
      keys.announce("ready")
    end
  end

  ---Show the pastes still arriving, and the keys typed after them.
  local function take_arriving()
    if arriving then
      text = text .. table.concat(arriving)
      arriving = nil
    end
  end

  keys.char = function(c)
    if dialog then
      return
    elseif arriving then
      arriving[#arriving + 1] = c
      return
    end
    text = text .. c
  end

  keys.enter = function()
    if dialog then
      close_dialog()
      return
    elseif arriving then
      event("enter dropped")
      return
    elseif not model_shown then
      -- opencode 2.5.1 opens the dialog to connect a provider: the prompt is not submitted.
      event("enter without a model")
      return
    elseif vim.trim(text) == "" then
      return
    end
    -- Each summary in the input is submitted as the text it stands for.
    local prompt = text
    for _, item in ipairs(pastes) do
      local s, e = prompt:find(item.summary, 1, true)
      if s then
        prompt = prompt:sub(1, s - 1) .. item.text .. prompt:sub(e + 1)
      end
    end
    pastes = {}
    text = ""
    transcript[#transcript + 1] = prompt
    save_prompt(prompt)
    keys.announce("submit")
    if act_on(prompt) then
      return
    elseif env.FAKE_AGENT_WORK and prompt == env.FAKE_AGENT_WORK then
      working = #transcript
      keys.announce("working")
    elseif env.FAKE_AGENT_ASK and prompt == env.FAKE_AGENT_ASK then
      dialog = "permission"
      keys.announce("dialog")
    end
  end

  ---The Escape key: closes a dialog, or interrupts the work on a prompt.
  ---@return boolean acted
  keys.lone_escape = function()
    if dialog then
      close_dialog()
      return true
    elseif not working then
      return false
    end
    interrupted[working] = true
    working = nil
    keys.announce("interrupted")
    return true
  end

  keys.delete = function()
    if not dialog then
      text = drop_last(text)
    end
  end

  keys.paste = function(pasted)
    if dialog then
      event("paste dropped")
      return
    end
    -- As opencode shows a paste of 3 lines or more, or of more than 150 characters.
    local _, newlines = pasted:gsub("\n", "")
    if newlines >= 2 or cells(pasted) > 150 then
      local summary = ("[Pasted ~%d lines]"):format(newlines + 1)
      pastes[#pastes + 1] = { summary = summary, text = pasted }
      pasted = summary
    end
    if PASTE_DELAY_MS <= 0 and not arriving then
      text = text .. pasted
      return
    elseif arriving then
      arriving[#arriving + 1] = pasted
      return
    end
    arriving = { pasted }
    paste_timer:start(PASTE_DELAY_MS, 0, function()
      take_arriving()
      draw()
    end)
  end

  keys.redraw = draw

  keys.become_ready = function()
    if dialog then
      keys.announce("dialog")
    else
      shown = true
      keys.announce("ready")
      clear_draft_later(function()
        if text == DRAFT then
          text = ""
        end
        keys.announce("draft cleared")
        draw()
      end)
    end
    if not model_shown then
      local timer = assert(uv.new_timer())
      timer:start(MODEL_DELAY_MS, 0, function()
        timer:close()
        model_shown = true
        keys.announce("model shown")
        draw()
      end)
    end
    draw()
  end

  ---Whether the box (or the dialog) is up: input before it is dropped.
  keys.started = function()
    return shown or dialog ~= nil
  end
end

-- The Copilot-like and Kiro-like modes (see the header): one state machine, each its rows. --

if copilot or kiro then
  local TOP = "\226\149\187" -- `╻`, then a run of `▄`
  local LOWER = "\226\150\132"
  local BAR = "\226\148\131" -- `┃`
  local CORNER, HALF = "\226\149\185", "\226\150\128" -- `╹`, `▀`
  local PROMPT_ROW = "  \226\157\175 " -- `  ❯ `
  local IDLE = " Interactive \194\183 Manual Approval \194\183 / commands"
  local WORKING = " \226\151\143 Working ctrl+c interrupt"
  local CANCELLED = " \226\151\143 Operation cancelled by user"
  local HINT = "\226\134\145/\226\134\147 to navigate \194\183 enter to select \194\183 esc to cancel"

  ---A dialog box as Copilot CLI 1.0.125 draws one: `╭──╮`, `│ <row> │` each, `╰──╯`, `w` wide.
  ---@param body string[]
  ---@param w integer
  ---@return string[]
  local function dialog_box(body, w)
    local inner = math.max(1, w - 4)
    local rows = { "\226\149\173" .. ("\226\148\128"):rep(w - 2) .. "\226\149\174" }
    for _, row in ipairs(body) do
      row = wrap(row, inner)[1]
      rows[#rows + 1] = "\226\148\130 " .. row .. (" "):rep(inner - cells(row)) .. " \226\148\130"
    end
    rows[#rows + 1] = "\226\149\176" .. ("\226\148\128"):rep(w - 2) .. "\226\149\175"
    return rows
  end

  -- The folder-trust dialog at start and the permission request, as 1.0.125 draws them.
  local TRUST = {
    "Confirm folder trust",
    "",
    "Do you trust the files in this folder?",
    "",
    "\226\157\175 1. Yes",
    "  2. Yes, and remember this folder for future sessions",
    "  3. No (Esc)",
    "",
    HINT,
  }
  local PERMISSION = {
    "Run a command",
    "",
    "Do you want to run this command?",
    "",
    "\226\157\175 1. Yes",
    "  2. No, and tell Copilot what to do differently (Esc to stop)",
    "",
    HINT,
  }
  local DIALOG_DELAY_MS = tonumber(env.FAKE_AGENT_DIALOG_DELAY_MS) or 0

  -- Kiro CLI 3.10.2's rows (see lua/duet/agents/kiro/screen.lua and tests/captures/kiro).
  local K_RULE = "\226\148\128" -- `─`
  local K_PROMPT = "\226\128\186" -- `›`
  local K_DOT = " \194\183 " -- ` · `
  local K_STATUS = "duet-nvim" .. K_DOT .. "auto" .. K_DOT .. "\226\151\148 1%"
  local K_IDLE = K_PROMPT .. "  ask a question or describe a task \226\134\181"
  local K_WORKING = K_PROMPT
    .. "  Kiro is working"
    .. K_DOT
    .. "1s"
    .. K_DOT
    .. "Type to steer"
    .. K_DOT
    .. "Ctrl+S to queue"
  local K_STARTING = K_PROMPT .. "  Initializing" .. K_DOT .. "type to queue a message"
  local K_KEYS = "\226\134\145\226\134\147 to navigate" .. K_DOT .. "\226\134\181 to select" -- `↑↓ …`, `↵ …`
  local K_TRUST = {
    " Trust this workspace?",
    "",
    " \226\157\175 Trust, continue",
    "   Don't trust, exit",
    "",
    " esc to exit" .. K_DOT .. K_KEYS,
  }

  local shown = false -- the box has shown: `ready` came
  local text = "" -- the box's input
  local transcript = {} ---@type string[] prompts taken in, oldest first
  local working = nil ---@type integer|nil the prompt (its index in transcript) worked on
  local cancelled = {} ---@type table<integer, boolean> prompts whose turn was cancelled
  -- FAKE_AGENT_ASK's turn runs and its permission request is not drawn yet (DIALOG_DELAY_MS):
  -- the footer shows the turn working.
  local asking = false
  -- The dialog up, instead of the box: the folder trust at start (FAKE_AGENT_DIALOG=trust), or
  -- the permission request of FAKE_AGENT_ASK.
  local dialog = env.FAKE_AGENT_DIALOG == "trust" and "trust" or nil ---@type string|nil
  local announced = {}

  keys.announce = function(name)
    announced[#announced + 1] = name
  end

  ---The Copilot-like screen's rows, top to bottom.
  ---@return string[]
  local function copilot_rows()
    local rows = {}
    for n, prompt in ipairs(transcript) do
      local first = carets(vim.split(prompt, "\n", { plain = true })[1])
      rows[#rows + 1] = PROMPT_ROW .. wrap(first, math.max(1, width - 6))[1]
      if cancelled[n] then
        rows[#rows + 1] = CANCELLED
      elseif n ~= working then
        rows[#rows + 1] = " " .. wrap("echo: " .. first, math.max(1, width - 2))[1]
      end
      rows[#rows + 1] = ""
    end
    if dialog then
      vim.list_extend(rows, dialog_box(dialog == "trust" and TRUST or PERMISSION, math.max(6, width - 1)))
    else
      rows[#rows + 1] = TOP .. LOWER:rep(math.max(1, width - 2))
      for _, line in ipairs(vim.split(carets(text):gsub("\t", " "), "\n", { plain = true })) do
        for _, part in ipairs(wrap(line, math.max(1, width - 3))) do
          rows[#rows + 1] = part == "" and BAR or (BAR .. " " .. part)
        end
      end
      rows[#rows + 1] = CORNER .. HALF:rep(math.max(1, width - 2))
      rows[#rows + 1] = (working or asking) and WORKING or IDLE
    end
    return rows
  end

  ---The Kiro-like screen's rows, top to bottom: each prompt under a rule, then its reply (`•
  ---echo: <line>` and the turn's end; `▸ Time: 1s` when cancelled; none while it runs); then
  ---the folder trust or the permission request instead of the box, or the box: a rule, the
  ---status and folder rows, a blank row, the prompt row (a placeholder, or the input: `› ` on
  ---its first row, two spaces on the others). Before the box shows, `• Initializing...` and
  ---the start-up placeholder.
  ---@return string[]
  local function kiro_rows()
    local rule = K_RULE:rep(math.max(20, width))
    local rows = {}
    for n, prompt in ipairs(transcript) do
      local first = carets(vim.split(prompt, "\n", { plain = true })[1])
      vim.list_extend(rows, { rule, "  " .. wrap(first, math.max(1, width - 2))[1], "" })
      local runs = n == working or (n == #transcript and (asking or dialog == "permission"))
      if cancelled[n] then
        vim.list_extend(rows, { "\226\150\184 Time: 1s", "" }) -- `▸ Time: 1s`
      elseif not runs then
        local echo = wrap("\226\128\162 echo: " .. first, math.max(1, width))[1] -- `• echo: …`
        local summary = "\226\150\184 Credits: turn 0.01 \226\128\162 session 0.01 | Time: 1s"
        vim.list_extend(rows, { echo, "", summary, "" })
      end
    end
    if dialog == "trust" then
      return vim.list_extend(rows, K_TRUST)
    elseif dialog then
      local ask = carets(transcript[#transcript] or "")
      return vim.list_extend(rows, {
        "\226\134\147 Shell " .. ask, -- `↓ Shell …`
        "    \226\148\148 waiting for your approval", -- `└ …`
        "",
        rule,
        " Run a command requires approval",
        " shell \226\134\146 " .. ask, -- `shell → …`
        "",
        " \226\157\175 Allow once", -- `❯ Allow once`
        "   Deny once",
        rule,
        " esc to close" .. K_DOT .. K_KEYS .. K_DOT .. "Tab to edit",
      })
    end
    if not shown then
      vim.list_extend(rows, { "\226\128\162 Initializing...", "" }) -- `• Initializing...`
    end
    rows[#rows + 1] = rule
    rows[#rows + 1] = K_STATUS
    vim.list_extend(rows, wrap(uv.cwd() .. K_DOT .. "(main)", math.max(1, width)))
    rows[#rows + 1] = ""
    if not shown then
      rows[#rows + 1] = K_STARTING
    elseif text == "" then
      rows[#rows + 1] = (working or asking) and K_WORKING or K_IDLE
    else
      local prefix = K_PROMPT .. " "
      for _, line in ipairs(vim.split(carets(text):gsub("\t", " "), "\n", { plain = true })) do
        for _, part in ipairs(wrap(line, math.max(1, width - 2))) do
          rows[#rows + 1] = prefix .. part
          prefix = "  "
        end
      end
    end
    return rows
  end

  local function draw()
    -- Kiro draws its box at once, with the start-up placeholder; Copilot nothing before it.
    if (kiro or shown or dialog) and exit_code == nil then
      local rows = kiro and kiro_rows() or copilot_rows()
      -- The bottom of it, as a TUI shows it.
      local top = math.max(1, #rows - height + 1)
      local frame = {}
      for i = top, #rows do
        frame[#frame + 1] = "\27[2K" .. rows[i]
      end
      write_all("\27[H" .. table.concat(frame, "\r\n") .. "\27[J")
    end
    local names = announced
    announced = {}
    for _, name in ipairs(names) do
      event(name)
    end
  end

  ---Close the dialog up. The permission request: its turn is cancelled with `cancel` (Esc).
  ---@param cancel boolean
  local function close_dialog(cancel)
    local was = dialog
    dialog = nil
    keys.announce("dialog closed")
    if was == "trust" then
      shown = true
      keys.announce("ready")
    elseif cancel then
      cancelled[#transcript] = true
      keys.announce("interrupted")
    elseif was == "permission" and env.FAKE_AGENT_ASK_WORK == "1" then
      -- Allowed: the tool runs.
      working = #transcript
      keys.announce("working")
    end
  end

  keys.char = function(c)
    if not dialog then
      text = text .. c
    end
  end

  keys.enter = function()
    if dialog then
      close_dialog(false)
      return
    elseif vim.trim(text) == "" then
      return
    end
    local prompt = text
    text = ""
    transcript[#transcript + 1] = prompt
    save_prompt(prompt)
    keys.announce("submit")
    if act_on(prompt) then
      return
    elseif env.FAKE_AGENT_WORK and prompt == env.FAKE_AGENT_WORK then
      working = #transcript
      keys.announce("working")
    elseif env.FAKE_AGENT_ASK and prompt == env.FAKE_AGENT_ASK then
      if DIALOG_DELAY_MS <= 0 then
        dialog = "permission"
        keys.announce("dialog")
        return
      end
      asking = true
      local timer = assert(uv.new_timer())
      timer:start(DIALOG_DELAY_MS, 0, function()
        timer:close()
        asking = false
        if exit_code == nil then
          dialog = "permission"
          keys.announce("dialog")
          draw()
        end
      end)
    end
  end

  ---Ctrl+C: cancels the turn being worked on.
  local function interrupt()
    if dialog or not working then
      return
    end
    cancelled[working] = true
    working = nil
    keys.announce("interrupted")
  end

  ---The Escape key: declines the folder trust (exits), or closes the permission request and
  ---cancels its turn; Kiro-like, it also cancels the turn being worked on, as Ctrl+C does.
  ---@return boolean acted
  keys.lone_escape = function()
    if kiro and not dialog and working then
      interrupt()
      return true
    elseif not dialog then
      return false
    elseif dialog == "trust" then
      event("trust declined")
      exit_code = 1
      return true
    end
    close_dialog(true)
    return true
  end

  keys.interrupt = interrupt

  keys.delete = function()
    if not dialog then
      text = drop_last(text)
    end
  end

  keys.paste = function(pasted)
    if dialog then
      event("paste dropped")
      return
    end
    text = text .. pasted
  end

  keys.redraw = draw

  keys.become_ready = function()
    if dialog then
      keys.announce("dialog")
    else
      shown = true
      keys.announce("ready")
    end
    draw()
  end

  ---Whether the box (or the dialog) is up: input before it is dropped.
  keys.started = function()
    return shown or dialog ~= nil
  end
end

-- The pi-like mode (see the header). ---------------------------------------

if pi then
  local RULE = "\226\148\128" -- `─`
  local SPINNER = "\226\160\139" -- `⠋`
  local FOOTER = { "~/project (main)", "$0.000 (sub) 0.0%/272k (auto)" }
  -- The select of an extension's ctx.ui.select (permission-gate.ts), as pi 1.10.0 draws it.
  local SELECT = {
    "",
    " Allow?",
    "",
    " \226\134\146 Yes", -- ` → Yes`
    "   No",
    "",
    " \226\134\145\226\134\147 navigate  enter select  escape/ctrl+c cancel", -- ` ↑↓ …`
    "",
  }
  local shown = false -- the box has shown: `ready` came
  local text = "" -- the box's input
  local transcript = {} ---@type string[] prompts taken in, oldest first
  local working = nil ---@type integer|nil the prompt (its index in transcript) worked on
  local aborted = {} ---@type table<integer, boolean> prompts whose work Esc aborted
  local dialog = false -- FAKE_AGENT_ASK's select is up
  local pastes = {} ---@type { summary: string, text: string }[] summaries in the input, in order
  local pasted_count = 0 -- the summaries so far: pi numbers them from 1 for the whole session
  local announced = {}

  keys.announce = function(name)
    announced[#announced + 1] = name
  end

  ---The pi-like screen's rows, top to bottom: each prompt (` <its first line>`) and its reply
  ---(` echo: <line>`, ` Operation aborted` after an Esc, none while it is worked on); then the
  ---select instead of the box, or the box: the top rule (`── ⠋ Working ───…` while a prompt is
  ---worked on), the input's rows (a blank row when empty), the bottom rule; then the footer.
  ---@return string[]
  local function pi_rows()
    local rule = RULE:rep(math.max(10, width))
    local rows = {}
    for n, prompt in ipairs(transcript) do
      local first = carets(vim.split(prompt, "\n", { plain = true })[1])
      vim.list_extend(rows, { "", " " .. wrap(first, math.max(1, width - 1))[1], "" })
      if aborted[n] then
        vim.list_extend(rows, { " Operation aborted", "" })
      elseif n ~= working then
        vim.list_extend(rows, { " " .. wrap("echo: " .. first, math.max(1, width - 1))[1], "" })
      end
    end
    if dialog then
      rows[#rows + 1] = rule
      vim.list_extend(rows, SELECT)
      rows[#rows + 1] = rule
    else
      local head = "\226\148\128\226\148\128 " .. SPINNER .. " Working " -- `── ⠋ Working `
      rows[#rows + 1] = working and (head .. RULE:rep(math.max(1, width - cells(head)))) or rule
      for _, line in ipairs(vim.split(carets(text):gsub("\t", " "), "\n", { plain = true })) do
        vim.list_extend(rows, wrap(line, math.max(1, width - 1)))
      end
      rows[#rows + 1] = rule
    end
    return vim.list_extend(rows, FOOTER)
  end

  local function draw()
    -- pi's screen is blank until it is up.
    if (shown or dialog) and exit_code == nil then
      local rows = pi_rows()
      -- The bottom of it, as a TUI shows it.
      local top = math.max(1, #rows - height + 1)
      local frame = {}
      for i = top, #rows do
        frame[#frame + 1] = "\27[2K" .. rows[i]
      end
      write_all("\27[H" .. table.concat(frame, "\r\n") .. "\27[J")
    end
    local names = announced
    announced = {}
    for _, name in ipairs(names) do
      event(name)
    end
  end

  keys.char = function(c)
    if not dialog then
      text = text .. c
    end
  end

  keys.enter = function()
    if dialog then
      dialog = false
      keys.announce("dialog closed")
      return
    elseif vim.trim(text) == "" then
      return
    end
    -- Each summary in the input is submitted as the text it stands for.
    local prompt = text
    for _, item in ipairs(pastes) do
      local s, e = prompt:find(item.summary, 1, true)
      if s then
        prompt = prompt:sub(1, s - 1) .. item.text .. prompt:sub(e + 1)
      end
    end
    pastes = {}
    text = ""
    transcript[#transcript + 1] = prompt
    save_prompt(prompt)
    keys.announce("submit")
    if act_on(prompt) then
      return
    elseif env.FAKE_AGENT_WORK and prompt == env.FAKE_AGENT_WORK then
      working = #transcript
      keys.announce("working")
    elseif env.FAKE_AGENT_ASK and prompt == env.FAKE_AGENT_ASK then
      dialog = true
      keys.announce("dialog")
    end
  end

  ---The Escape key: closes the select, or aborts the work on a prompt.
  ---@return boolean acted
  keys.lone_escape = function()
    if dialog then
      dialog = false
      keys.announce("dialog closed")
      return true
    elseif not working then
      return false
    end
    aborted[working] = true
    working = nil
    keys.announce("interrupted")
    return true
  end

  keys.delete = function()
    if not dialog then
      text = drop_last(text)
    end
  end

  keys.paste = function(pasted)
    if dialog then
      event("paste dropped")
      return
    end
    -- As pi 1.10.0 shows a paste of more than 10 lines, or of more than 1000 characters.
    local _, newlines = pasted:gsub("\n", "")
    local summary
    if newlines + 1 > 10 then
      summary = ("[paste #%d +%d lines]"):format(pasted_count + 1, newlines + 1)
    elseif #pasted > 1000 then
      summary = ("[paste #%d %d chars]"):format(pasted_count + 1, #pasted)
    end
    if summary then
      pasted_count = pasted_count + 1
      pastes[#pastes + 1] = { summary = summary, text = pasted }
      pasted = summary
    end
    text = text .. pasted
  end

  keys.redraw = draw

  keys.become_ready = function()
    shown = true
    keys.announce("ready")
    draw()
  end

  ---Whether the box is up: input before it is dropped.
  keys.started = function()
    return shown
  end
end

---Parse `pending` as far as it goes; an incomplete escape sequence stays in it. Keys and
---pastes go to `keys`.
local function parse()
  while pending ~= "" do
    if pasting then
      local s, e = pending:find(PASTE_END, 1, true)
      if s then
        local text = paste .. pending:sub(1, s - 1)
        paste = ""
        pending = pending:sub(e + 1)
        pasting = false
        keys.paste(text)
      else
        local keep = partial_tail(pending, PASTE_END)
        paste = paste .. pending:sub(1, #pending - keep)
        pending = pending:sub(#pending - keep + 1)
        return
      end
    else
      local byte = pending:byte(1)
      if byte == 27 then
        if #pending == 1 then
          return
        elseif pending:sub(2, 2) == "[" then
          local seq = pending:match("^\27%[[0-?]*[ -/]*[@-~]")
          if not seq then
            if pending:match("^\27%[[0-?]*[ -/]*$") then
              return -- the rest of the sequence is still to come
            end
            seq = "\27["
          end
          pending = pending:sub(#seq + 1)
          pasting = seq == PASTE_START
          if not pasting then
            keys.escape(seq)
          end
        elseif pending:sub(2, 2) == "O" then
          if #pending < 3 then
            return
          end
          keys.escape(pending:sub(1, 3))
          pending = pending:sub(4) -- SS3: ESC O and one byte, e.g. an arrow key or F1
        else
          pending = pending:sub(3) -- ESC and one byte, e.g. Alt+key
        end
      else
        pending = pending:sub(2)
        if byte == 13 then
          keys.enter()
        elseif byte == 3 and keys.interrupt then
          keys.interrupt()
        elseif byte == 127 or byte == 8 then
          keys.delete()
        elseif byte >= 32 then
          keys.char(string.char(byte))
        end
      end
    end
  end
end

-- An escape sequence that no more bytes complete soon (a lone ESC is the Escape key, or a
-- prefix such as `ESC [1;` or `ESC O`) is dropped then, so it doesn't swallow the next key.
-- A longer start of the paste marker (`ESC [`, `ESC [2`, …) is never dropped: a paste split
-- across reads on a slow machine must stay a paste. A lone ESC is still taken for the Escape
-- key; duet writes the marker and the text in one write, so a read rarely ends right after
-- its ESC.
local ESC_TIMEOUT_MS = 50
local esc_timer = assert(uv.new_timer())

---Whether the unparsed bytes are the start of an escape sequence (outside a paste).
---@return boolean
local function in_escape()
  return not pasting and pending:sub(1, 1) == "\27"
end

---When the timeout comes: drop the sequence, or keep a start of the paste marker (see
---above). Either is an event, so a test can wait past the timeout.
local function on_escape_timeout()
  if not in_escape() then
    return
  elseif pending == "\27" or PASTE_START:sub(1, #pending) ~= pending then
    local lone = pending == "\27"
    pending = ""
    event("escape dropped")
    if lone and keys.lone_escape and keys.lone_escape() then
      keys.redraw()
    end
  else
    event("escape kept")
  end
end

-- stdin is read through a pipe handle, not a tty one: libuv opens a tty again by its name,
-- and that open never returns once the terminal has hung up (macOS), e.g. when the editor
-- stops the agent while it starts.
local stdin = assert(uv.new_pipe(false))

local function start()
  -- Exit on a hangup (the terminal closed), as a TUI does.
  local hup = assert(uv.new_signal())
  hup:start("sighup", function()
    exit_code = 129
  end)
  read_width()
  write_info()
  if env.FAKE_AGENT_PRINT then
    out((env.FAKE_AGENT_PRINT:gsub("\r?\n", "\r\n")))
    -- The prompt goes on a line of its own, below the text.
    if env.FAKE_AGENT_PRINT ~= "" and not env.FAKE_AGENT_PRINT:find("\n$") then
      out("\r\n")
    end
  end
  if env.FAKE_AGENT_WRITE then
    local file = assert(io.open(env.FAKE_AGENT_WRITE, "wb"))
    file:write(env.FAKE_AGENT_WRITE_CONTENT or "")
    file:close()
  end
  if env.FAKE_AGENT_EXIT then
    exit_code = tonumber(env.FAKE_AGENT_EXIT) or 1
    return
  end

  -- Raw mode: every byte as it comes, no echo, no line editing, no output processing.
  -- os.execute returns 0 (Lua 5.1) or true (LuaJIT with 5.2 compat) on success.
  local status = os.execute("stty raw -echo 2>/dev/null")
  if status ~= 0 and status ~= true then
    warn("cannot put the terminal in raw mode")
    exit_code = 1
    return
  end
  -- Resizes from now on, then the width now: a resize between the two is not missed.
  local winch = assert(uv.new_signal())
  winch:start("sigwinch", function()
    read_width()
    if claude then
      keys.announce(("resized %dx%d"):format(width, height))
    end
    keys.redraw()
  end)
  read_width()
  if claude or kiro then
    keys.redraw() -- the logo (Kiro-like: the start-up box), at once
  end
  local opened, open_err = stdin:open(0)
  if not opened then
    warn("cannot open stdin: " .. tostring(open_err))
    exit_code = 1
    return
  end
  -- Ask the terminal to bracket pastes, as agent TUIs do.
  out("\27[?2004h")
  local animate_ms = tonumber(env.FAKE_AGENT_ANIMATE_MS) or 0
  if animate_ms > 0 then
    local frames, frame = { "|", "/", "-", "\\" }, 0
    local spinner = assert(uv.new_timer())
    spinner:start(0, animate_ms, function()
      frame = frame % #frames + 1
      out(("\0277\27[1;%dH%s\0278"):format(width, frames[frame]))
    end)
  end
  local reading, read_err = stdin:read_start(function(err, data)
    if err or not data then
      exit_code = exit_code or 0 -- the terminal is gone
      return
    end
    record(data)
    if keys.started and not keys.started() then
      event("input before ready")
      return
    end
    pending = pending .. data
    parse()
    if in_escape() then
      esc_timer:start(ESC_TIMEOUT_MS, 0, on_escape_timeout)
    else
      esc_timer:stop()
    end
    if not pasting then
      keys.redraw()
    end
  end)
  if not reading then
    warn("cannot read the terminal: " .. tostring(read_err))
    exit_code = 1
    return
  end

  if env.FAKE_AGENT_NEVER_READY == "1" then
    return
  end
  -- Ready once the ready file (if any) exists, polled, after the delay (if any).
  local ready_file = env.FAKE_AGENT_READY_FILE
  local function when_file()
    if not ready_file or ready_file == "" then
      keys.become_ready()
      return
    end
    local poll = assert(uv.new_timer())
    poll:start(0, 20, function()
      if uv.fs_stat(ready_file) then
        poll:stop()
        poll:close()
        keys.become_ready()
      end
    end)
  end
  local delay = tonumber(env.FAKE_AGENT_READY_DELAY_MS) or 0
  if delay > 0 then
    local timer = assert(uv.new_timer())
    timer:start(delay, 0, when_file)
  else
    when_file()
  end
end

local parent = uv.os_getppid()
start()
-- Also exit once the editor that started it is gone: a hangup that came while Neovim was
-- still starting up this script can be lost.
while exit_code == nil do
  vim.wait(60 * 60 * 1000, function() -- wait-ok: the fake's main loop, not a test wait
    if uv.os_getppid() ~= parent then
      exit_code = exit_code or 129
    end
    return exit_code ~= nil
  end, 20)
end
os.exit(exit_code)
