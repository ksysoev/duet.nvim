-- The screens of the fake agent's Claude-like mode (tests/e2e/fixtures/fake_agent.lua with
-- FAKE_AGENT_MODE=claude): what Claude Code draws, as rows of text. Its only I/O is when it
-- loads: it reads the capture files it takes rows from, once; the rest is pure, so the rows
-- can be printed next to a capture from the real Claude Code.
--
-- The logo and the folder-trust dialog are taken from captures of Claude Code 2.1.332 in a
-- Neovim terminal (tests/captures/claude/real-2.1.332-ready-start.screen and
-- real-2.1.332-trust-dialog-100cols.screen, read with tests/captures/load.lua); the other
-- rows are literal here, modelled on captures too. A new capture changes them in one place:
-- when Claude Code draws a screen differently, capture it from the real CLI and change the
-- rows here to match, in the same change. The adapter that reads them is
-- lua/duet/agents/claude.lua (lua/duet/agents/claude/screen.lua).
--
-- Claude Code 2.1.332 draws fullscreen: the first row blank, the logo, the transcript, then
-- blank rows down to the input box (or a permission question), whose footer is the last
-- row. The folder-trust dialog is drawn from the top, without the logo; the teach-auto-mode
-- dialog above the box.
--
-- Every character is taken as one cell wide (true for all the characters below in a
-- Neovim terminal with the default 'ambiwidth').

local M = {}

-- The fake runs under `nvim -l` in a test's project dir: find the captures from this file.
local here = vim.fs.dirname(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p"))
local captures = dofile(vim.fs.joinpath(vim.fs.dirname(vim.fs.dirname(here)), "captures", "load.lua"))

---`row` of `capture` with the working directory it shows replaced by `%s`: the capture's cwd
---as it is, or at the end of the row under the home directory as `~/…`. Nil if it shows
---neither.
---@param capture duet.test.Capture
---@param row string
---@return string|nil
local function unfill(capture, row)
  local cwd = assert(capture.cwd, capture.file .. ": no cwd")
  local at = row:find(cwd, 1, true)
  if at then
    return row:sub(1, at - 1) .. "%s" .. row:sub(at + #cwd)
  end
  local before, shown = row:match("^(.-)(~/%S*)$")
  if before and vim.endswith(cwd, shown:sub(2)) then
    return before .. "%s"
  end
  return nil
end

-- A no-break space (U+00A0): Claude Code puts one after the `❯` of the live input box.
M.NBSP = "\194\160"

---The logo of `capture`: its row `… Claude Code v…` and the two below it, the last one
---showing the working directory.
---@param capture duet.test.Capture
---@return string[]
local function logo(capture)
  for i, row in ipairs(capture.lines) do
    if row:find("Claude Code v", 1, true) then
      local where = unfill(capture, capture.lines[i + 2] or "")
      assert(where, capture.file .. ": the logo does not show the cwd")
      return { row, capture.lines[i + 1], where }
    end
  end
  error(capture.file .. ": no logo")
end

-- The logo, its last row with `%s` for the working directory (`~` for the home directory).
M.LOGO = logo(captures.get("claude", "real-2.1.332-ready-start"))

-- The first row of the input box: `❯` and a no-break space, then the input.
M.PROMPT = "❯" .. M.NBSP
-- The input box of a fresh session, before anything is typed.
M.PLACEHOLDER = 'Try "how do I log an error?"'
-- The rows of the input after the first, wrapped or after a newline.
M.INDENT = "  "
M.FOOTER = "  ⏵⏵ auto mode on (shift+tab to cycle)"
-- The footer while the box holds a paste summary.
M.FOOTER_PASTE = "  paste again to expand"
-- Above the top rule while the input has several lines, right-aligned two cells from the
-- right edge.
M.EDIT_HINT = "ctrl+g to edit in Vim"

-- A submitted prompt in the transcript (a plain space after `❯`), then the agent's reply.
M.TRANSCRIPT_PROMPT = "❯ "
M.REPLY = "⏺ echo: "

-- While the agent works on a prompt (#479): a spinner row above the box, then a blank row, and
-- `esc to interrupt` in the footer; once the user interrupts it, the prompt's reply is the
-- interrupted row. Copied from tests/captures/claude/real-2.1.337-busy-thinking,
-- real-2.1.337-busy-streaming and real-2.1.337-interrupted-permission.
M.SPINNER = "✳ Nucleating… (1s · ↓ 36 tokens · thinking)"
M.FOOTER_BUSY = "  ⏵⏵ auto mode on (shift+tab to cycle) · esc to interrupt"
M.INTERRUPTED = "  ⎿  Interrupted · What should Claude do instead?"
-- A prompt sent while the agent works is queued: it shows below the transcript with this row
-- under it, and the empty box shows the placeholder QUEUED_PLACEHOLDER after M.PROMPT. Copied
-- from tests/captures/claude/real-2.1.337-queued-message.
M.QUEUED = "  ⎿  Queued · ctrl+x ctrl+s to send now"
M.QUEUED_PLACEHOLDER = "Press up to edit queued messages"

-- A paste shown as a summary: one with PASTE_LINES newlines or more, or one line of
-- PASTE_LONG bytes or more (a capture collapsed one of 1200 characters; the exact limit is
-- not known). N counts the pastes of the session.
M.PASTE_LINES = 3
M.PASTE_LONG = 1000
M.PASTE_SUMMARY = "[Pasted text #%d +%d lines]"
M.PASTE_SUMMARY_LONG = "[Pasted text #%d]"

-- The slash-command menu, drawn above the input box's top rule while the input is `/` and
-- a word: the commands whose names start with it, in this order, and those that list the
-- typed name in `also` (`/copy` lists `/fork` too). The command typed in full comes first.
M.COMMANDS = {
  {
    name = "/clear",
    desc = "Start a new session with empty context; loops carry over, and the old one stays in /resume",
  },
  { name = "/copy", desc = "Copy the last response to clipboard (/copy 2 for the one before)" },
  { name = "/color", desc = "Set the prompt bar color for this session" },
  { name = "/config", desc = "Open settings" },
  { name = "/compact", desc = "Free up context by summarizing the conversation so far" },
  { name = "/exit", desc = "Exit the REPL" },
  {
    name = "/fork",
    desc = "Copy this conversation into a new background session and keep working here",
    also = { "/copy" },
  },
  { name = "/help", desc = "Show help and available commands" },
}
-- The menu's selected entry and the others; the descriptions start at MENU_DESC_COLUMN
-- (0-based) and wrap at words, MENU_DESC_MARGIN cells from the right edge.
M.MENU_SELECTED = "  ❯ "
M.MENU_OTHER = "    "
M.MENU_DESC_COLUMN = 38
M.MENU_DESC_MARGIN = 2
M.MENU_MAX = 5
-- Claude Code 2.1.330 drew the menu below the box instead (FAKE_AGENT_MENU=below), in place
-- of the status line and the footer, with blank rows after it, its descriptions at this
-- column (the captures in tests/test_agents_claude.lua).
M.MENU_BELOW_DESC_COLUMN = 32
M.MENU_BELOW_AFTER = { "", "" }

-- A dialog's selected choice and the others.
M.CHOICE_SELECTED = " ❯ "
M.CHOICE_OTHER = "   "
-- The rows of a choice after its first.
M.CHOICE_CONTINUATION = "      "

---The dialog of `capture`, as M.render draws it (see dialog_rows): the rows after its top
---rule (`head`, `%s` for the working directory), the choices without their markers, each one
---row, and the rows from the blank row after them to the end (`tail`).
---@param capture duet.test.Capture
---@return { head: string[], choices: string[][], tail: string[] }
local function dialog(capture)
  local lines = capture.lines
  local k = 1
  -- The top rule: only `─` (three bytes, so a pattern can't repeat it).
  while lines[k] and (lines[k] == "" or (lines[k]:gsub("─", "")) ~= "") do
    k = k + 1
  end
  assert(lines[k], capture.file .. ": no rule above the dialog")
  local spec = { head = {}, choices = {}, tail = {} }
  k = k + 1
  -- The head shows the working directory in exactly one row.
  local filled = 0
  while lines[k] and not vim.startswith(lines[k], M.CHOICE_SELECTED) do
    -- The first choice must be the selected one: an unselected choice before it would be
    -- taken for a row of the head.
    assert(
      not lines[k]:match("^" .. M.CHOICE_OTHER .. "%S"),
      ("%s: row %d is a choice above the selected one (the first must be selected)"):format(capture.file, k)
    )
    local row = unfill(capture, lines[k])
    filled = filled + (row and 1 or 0)
    spec.head[#spec.head + 1] = row or lines[k]
    k = k + 1
  end
  assert(lines[k], capture.file .. ": no selected choice")
  assert(filled == 1, ("%s: %d rows above the choices show the cwd, not 1"):format(capture.file, filled))
  -- Each choice is one row, with its marker.
  while lines[k] and lines[k] ~= "" do
    local marker
    if vim.startswith(lines[k], M.CHOICE_SELECTED) then
      marker = M.CHOICE_SELECTED
    elseif vim.startswith(lines[k], M.CHOICE_OTHER) and not vim.startswith(lines[k], M.CHOICE_CONTINUATION) then
      marker = M.CHOICE_OTHER
    end
    assert(marker, ("%s: row %d is not a one-row choice"):format(capture.file, k))
    spec.choices[#spec.choices + 1] = { lines[k]:sub(#marker + 1) }
    k = k + 1
  end
  spec.tail = vim.list_slice(lines, k)
  return spec
end

-- The folder-trust dialog, shown at start in a folder not trusted yet. Taken at 100 columns,
-- the width at which Claude Code's rows are the fake's (it wraps each row on its own).
M.TRUST = dialog(captures.get("claude", "real-2.1.332-trust-dialog-100cols"))

-- A permission question, as Claude Code asks before it runs a tool: the transcript rows
-- above it, then its rows. Literal, not taken from a capture: Claude Code wraps the dialog's
-- paragraphs to the width and the working directory, so a capture's rows can't serve as
-- templates. They were copied from a capture of Claude Code 2.1.332 at 100 columns.
M.PERMISSION = {
  above = { "⏺ Creating empty file created.txt", "  ⎿  $ touch created.txt", "" },
  head = {
    " Bash command",
    ' Tip: auto mode handles these prompts for you — choose "switch to auto mode" below',
    " Create empty file created.txt",
    "╌", -- repeated across the width
    " touch created.txt",
    "╌",
    " │ Claude requested permissions to edit",
    " │ %s/created.txt which is a sensitive",
    " │ file.",
    "",
    " Do you want to proceed?",
  },
  choices = {
    { "1. Yes" },
    { "2. Yes, and always allow access to %s", "      from this project" },
    { "3. Yes, and switch to auto mode · auto mode handles these prompts for you" },
    { "4. No" },
  },
  tail = { "", " Esc to cancel · Tab to amend" },
}
-- The "Teach auto mode about your environment?" dialog, which Claude Code draws after a turn
-- in auto mode above the live input box (between the transcript and the box, which stays
-- drawn below). Literal, copied from tests/captures/claude/real-2.1.332-teach-auto-mode-dialog
-- (80 columns): indented by two spaces, its choices too.
M.TEACH = {
  head = {
    "  Teach auto mode about your environment?",
    "  Auto mode works better when it knows your environment. Takes about a minute.",
  },
  choices = { { "1. Yes" }, { "2. Not now" }, { "3. Don't show again" } },
  tail = { "  Enter to confirm · Esc to cancel" },
  selected = "  ❯ ",
  other = "    ",
  continuation = "       ",
}

---The UTF-8 characters of `text`.
---@param text string
---@return string[]
local function chars(text)
  local list = {}
  for c in text:gmatch("[%z\1-\127\192-\255][\128-\191]*") do
    list[#list + 1] = c
  end
  return list
end

---Cells `text` takes (see the header).
---@param text string
---@return integer
function M.cells(text)
  return #chars(text)
end

---`text` cut to `n` cells.
---@param text string
---@param n integer
---@return string
local function cut(text, n)
  local list = chars(text)
  if #list <= n then
    return text
  end
  return table.concat(list, "", 1, math.max(0, n))
end

---`text` cut into pieces of at most `n` cells; one empty piece for an empty text.
---@param text string
---@param n integer
---@return string[]
local function wrap(text, n)
  n = math.max(1, n)
  local list = chars(text)
  local pieces = {}
  for i = 1, #list, n do
    pieces[#pieces + 1] = table.concat(list, "", i, math.min(#list, i + n - 1))
  end
  if #pieces == 0 then
    pieces[1] = ""
  end
  return pieces
end

---`text` wrapped at spaces into rows of at most `n` cells (a longer word gets a row of its own).
---@param text string
---@param n integer
---@return string[]
local function wrap_words(text, n)
  local rows = {}
  local row = ""
  for word in text:gmatch("%S+") do
    if row == "" then
      row = word
    elseif M.cells(row) + 1 + M.cells(word) <= n then
      row = row .. " " .. word
    else
      rows[#rows + 1] = row
      row = word
    end
  end
  rows[#rows + 1] = row
  return rows
end

---`row` with each `%s` replaced by `value`.
---@param row string
---@param value string
---@return string
local function fill(row, value)
  return (row:gsub("%%s", function()
    return value
  end))
end

---A plain rule: `─` across the width.
---@param width integer
---@return string
function M.rule(width)
  return string.rep("─", width)
end

---A rule with a scroll label, `─── ↑ 12 more ───…`, as many characters as a plain rule.
---@param arrow string "↑" or "↓"
---@param n integer
---@param width integer
---@return string
function M.scroll_rule(arrow, n, width)
  local head = ("─── %s %d more "):format(arrow, n)
  return head .. string.rep("─", math.max(3, width - M.cells(head)))
end

---A top rule ending with the session's name, `…─── demo-session ─`, as Claude Code draws
---it with `--name` (tests/captures/claude/real-2.1.332-name-label*.screen), after the scroll
---label `head` (`─── ↑ 12 more `) if one is given; as many cells as a plain rule. A name
---that leaves no room for a "─" before it is cut with `…` to fit, with no "─" before it:
---` a-very-long-n… ─`, or `─── ↑ 12 more  a-very-long-n… ─`
---(real-2.1.332-name-label-truncated*.screen).
---@param name string
---@param width integer
---@param head? string
---@return string
function M.named_rule(name, width, head)
  head = head or ""
  local tail = " " .. name .. " ─"
  local dashes = width - M.cells(head) - M.cells(tail)
  if dashes >= 1 then
    return head .. string.rep("─", dashes) .. tail
  end
  local room = math.max(1, width - M.cells(head) - 3)
  if M.cells(name) > room then
    name = cut(name, room - 1) .. "…"
  end
  return head .. " " .. name .. " ─"
end

---The commands the menu lists for `input` (see M.COMMANDS). Empty if the menu is closed.
---@param input string
---@return { name: string, desc: string, also?: string[] }[]
function M.menu(input)
  if not input:match("^/%S*$") then
    return {}
  end
  local found = {}
  for _, command in ipairs(M.COMMANDS) do
    if command.name == input then
      table.insert(found, 1, command)
    elseif vim.startswith(command.name, input) or vim.tbl_contains(command.also or {}, input) then
      found[#found + 1] = command
    end
  end
  return vim.list_slice(found, 1, M.MENU_MAX)
end

---The menu's rows, the descriptions at `column` (see M.MENU_DESC_COLUMN).
---@param commands { name: string, desc: string, also?: string[] }[]
---@param width integer
---@param column integer
---@return string[]
local function menu_rows(commands, width, column)
  local rows = {}
  for i, command in ipairs(commands) do
    local name = (i == 1 and M.MENU_SELECTED or M.MENU_OTHER) .. command.name
    local pad = string.rep(" ", math.max(1, column - M.cells(name)))
    local desc = wrap_words(command.desc, width - column - M.MENU_DESC_MARGIN)
    rows[#rows + 1] = name .. pad .. desc[1]
    for k = 2, #desc do
      rows[#rows + 1] = string.rep(" ", column) .. desc[k]
    end
  end
  return rows
end

---`text` as the screen shows it, one cell a character: a tab as a space, other control
---characters but newlines in caret notation (`^[` for ESC), as the generic mode does;
---written as they are, they would act on the terminal.
---@param text string
---@return string
function M.visible(text)
  return (
    text:gsub("\t", " "):gsub("[%z\1-\8\11-\31\127]", function(c)
      return "^" .. string.char((c:byte() + 64) % 128)
    end)
  )
end

---Rows of a text (see M.visible): the first line after `first`, the rest of it wrapped and later lines
---indented by two (M.INDENT), each row at most `width` cells.
---@param text string
---@param first string
---@param width integer
---@return string[]
local function text_rows(text, first, width)
  local rows = {}
  for _, line in ipairs(vim.split(M.visible(text), "\n", { plain = true })) do
    local pieces
    if #rows == 0 then
      local head = math.max(1, width - M.cells(first))
      local list = chars(line)
      rows[1] = first .. table.concat(list, "", 1, math.min(#list, head))
      local rest = table.concat(list, "", head + 1)
      pieces = rest == "" and {} or wrap(rest, width - M.cells(M.INDENT))
    else
      pieces = wrap(line, width - M.cells(M.INDENT))
    end
    for _, piece in ipairs(pieces) do
      rows[#rows + 1] = M.INDENT .. piece
    end
  end
  return rows
end

---How many rows of input the box shows at most on a screen `height` rows high.
---@param height integer
---@return integer
function M.box_max(height)
  return math.max(1, math.floor(height / 2) - 5)
end

---@class duet.e2e.ClaudeState
---@field cwd string shown in the trust dialog and the permission question
---@field home? string the home directory, shown as `~` in the logo
---@field started boolean the box (or a dialog) is up; before, only the logo shows
---@field transcript string[] prompts submitted so far
---@field input string the box's text, a paste summary as its summary
---@field placeholder boolean the box shows the placeholder (nothing typed yet)
---@field summary boolean the input holds a paste summary
---@field dialog? { kind: "trust"|"permission"|"teach", selected: integer } replaces the box (teach: above it)
---@field status_line? string shown below the box, indented by two
---@field menu_below? boolean draw the menu below the box, as Claude Code 2.1.330 did
---@field name? string the session's name (`--name`), at the right end of the box's top rule
---@field working? integer the transcript's prompt the agent works on: no reply yet, a spinner above the box
---  and `esc to interrupt` in the footer
---@field interrupted? table<integer, true> the transcript's prompts the user interrupted: their reply is
---  M.INTERRUPTED
---@field queued? string[] prompts sent while the agent works, below the transcript (M.QUEUED)

---The input box and the rows around it: the menu (or the edit hint), the rules and the
---input's rows (the last ones if it has too many), the status line and the footer.
---@param state duet.e2e.ClaudeState
---@param width integer
---@param height integer
---@return string[]
local function box_rows(state, width, height)
  local rows
  if state.placeholder then
    rows = { M.PROMPT .. M.PLACEHOLDER }
  elseif state.input == "" and state.queued and #state.queued > 0 then
    rows = { M.PROMPT .. M.QUEUED_PLACEHOLDER }
  else
    rows = text_rows(state.input, M.PROMPT, width)
  end
  local top = M.rule(width)
  local max = M.box_max(height)
  local hidden = #rows - max
  if hidden > 0 then
    top = M.scroll_rule("↑", hidden, width)
    rows = vim.list_slice(rows, hidden + 1)
  end
  if state.name then
    top = M.named_rule(state.name, width, hidden > 0 and ("─── ↑ %d more "):format(hidden) or nil)
  end
  local commands = M.menu(state.input)
  local out = {}
  if state.input:find("\n") then
    out[1] = string.rep(" ", math.max(0, width - 2 - M.cells(M.EDIT_HINT))) .. M.EDIT_HINT
  elseif not state.menu_below then
    vim.list_extend(out, menu_rows(commands, width, M.MENU_DESC_COLUMN))
  end
  out[#out + 1] = top
  vim.list_extend(out, rows)
  out[#out + 1] = M.rule(width)
  if state.menu_below and #commands > 0 then
    vim.list_extend(out, menu_rows(commands, width, M.MENU_BELOW_DESC_COLUMN))
    vim.list_extend(out, M.MENU_BELOW_AFTER)
    return out
  end
  if state.status_line then
    out[#out + 1] = "  " .. state.status_line
  end
  if state.summary then
    out[#out + 1] = M.FOOTER_PASTE
  else
    out[#out + 1] = state.working and M.FOOTER_BUSY or M.FOOTER
  end
  return out
end

---A dialog's rows: `╌` rows across the width, `%s` filled with the working directory. The
---choices' markers are the spec's `selected`, `other` and `continuation`, else M.CHOICE_*.
---@param spec table M.TRUST, M.PERMISSION or M.TEACH
---@param selected integer
---@param cwd string
---@param width integer
---@return string[]
local function dialog_rows(spec, selected, cwd, width)
  local rows = { M.rule(width) }
  ---Add `row` wrapped at words, each piece after the row's indent (its leading spaces, and
  ---a `│` border with the space after it).
  local function add(row)
    if row == "" then
      rows[#rows + 1] = ""
      return
    end
    local indent = row:match("^ │ ") or row:match("^%s*")
    for _, piece in ipairs(wrap_words(row:sub(#indent + 1), width - M.cells(indent))) do
      rows[#rows + 1] = indent .. piece
    end
  end
  for _, row in ipairs(spec.head) do
    if row == "╌" then
      rows[#rows + 1] = string.rep("╌", width)
    else
      add(fill(row, cwd))
    end
  end
  local continuation = spec.continuation or M.CHOICE_CONTINUATION
  for i, choice in ipairs(spec.choices) do
    local marker = i == selected and (spec.selected or M.CHOICE_SELECTED) or (spec.other or M.CHOICE_OTHER)
    -- The choice's text, then its continuation rows (indented by six), wrapped likewise.
    local text = wrap_words(fill(choice[1], cwd), width - M.cells(marker))
    rows[#rows + 1] = marker .. text[1]
    for k = 2, #text do
      rows[#rows + 1] = continuation .. text[k]
    end
    for k = 2, #choice do
      add(choice[k])
    end
  end
  for _, row in ipairs(spec.tail) do
    add(row)
  end
  return rows
end

---The screen, `height` rows at most, each at most `width` cells, the last one less (so
---drawing it never scrolls): see the header. When they don't all fit, rows give way from
---the top: the logo first, then the transcript, oldest first.
---@param state duet.e2e.ClaudeState
---@param width integer
---@param height integer
---@return string[]
function M.render(state, width, height)
  local rows
  if state.dialog and state.dialog.kind == "trust" then
    rows = { "" }
    vim.list_extend(rows, dialog_rows(M.TRUST, state.dialog.selected, state.cwd, width))
  else
    local where = state.cwd
    local home = state.home
    if home and home ~= "" and (where == home or vim.startswith(where, home .. "/")) then
      where = "~" .. where:sub(#home + 1)
    end
    local top = { "" }
    for _, row in ipairs(M.LOGO) do
      top[#top + 1] = fill(row, where)
    end
    top[#top + 1] = ""
    top[#top + 1] = ""
    for i, prompt in ipairs(state.transcript) do
      vim.list_extend(top, text_rows(prompt, M.TRANSCRIPT_PROMPT, width))
      top[#top + 1] = ""
      if (state.interrupted or {})[i] then
        top[#top + 1] = M.INTERRUPTED
        top[#top + 1] = ""
      elseif state.working ~= i then
        vim.list_extend(top, text_rows(prompt, M.REPLY, width))
        top[#top + 1] = ""
      end
    end
    for _, prompt in ipairs(state.queued or {}) do
      vim.list_extend(top, text_rows(prompt, M.TRANSCRIPT_PROMPT, width))
      top[#top + 1] = M.QUEUED
    end
    local bottom = {}
    if state.dialog and state.dialog.kind == "teach" then
      bottom = dialog_rows(M.TEACH, state.dialog.selected, state.cwd, width)
      vim.list_extend(bottom, box_rows(state, width, height))
    elseif state.dialog then
      vim.list_extend(top, M.PERMISSION.above)
      bottom = dialog_rows(M.PERMISSION, state.dialog.selected, state.cwd, width)
    elseif state.started then
      bottom = state.working and { M.SPINNER, "" } or {}
      vim.list_extend(bottom, box_rows(state, width, height))
    end
    rows = top
    if #bottom > 0 then
      -- Blank rows down to the box, its footer on the last row.
      for _ = 1, height - #top - #bottom do
        rows[#rows + 1] = ""
      end
      vim.list_extend(rows, bottom)
    end
  end
  if #rows > height then
    rows = vim.list_slice(rows, #rows - height + 1)
  end
  for i, row in ipairs(rows) do
    rows[i] = cut(row, (i == height) and (width - 1) or width)
  end
  return rows
end

return M
