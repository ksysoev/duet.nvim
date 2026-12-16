---@brief opencode's screen, read in one pure pass (M.parse): the live input box and its rows, or
--- the reason there is none, and whether a turn runs (M.busy). No I/O and no other duet modules,
--- so the adapter tests can load it on their own.
---
--- opencode's TUI, as v1 (`opencode-ai` 1.19.6) and v2 (`@opencode/cli` 2.5.1) draw it (real runs
--- in tmux, December 2026; tests/captures/opencode holds them):
--- - The input box, at the bottom of a session or below the logo on the home screen: rows that
---   start with `┃` (U+2503) at one indent, a top padding row, the input rows (`┃  ` and the text,
---   or the placeholder `Ask anything… "…"` on the home screen; several rows for a longer input,
---   blank `┃` rows included), a padding row and the row of the agent, the model and the provider
---   (`┃  Build · Big Pickle OpenCode`). Its edge, the row below, is `╹` (U+2579) and a run of `▀`
---   (U+2580) as wide as the box. A paste of 3 lines or more, or of more than 150 characters,
---   shows as a summary, `[Pasted ~N lines]`. With the sidebar (a wide terminal), its text is on
---   the right of these rows, after many spaces.
--- - On a cold start, v2 draws the box before it has resolved the model: first with an empty model
---   row (`┃` alone), then `┃  Build · No provider selected Connect a provider`. Enter there opens
---   the dialog to connect a provider, so the box is not ready until its model row names a model.
--- - The footer, right below the edge: the folder, the context and `ctrl+p commands` when idle;
---   while a turn runs, a progress bar of `⬝` (U+2B1D) and `■` (U+25A0) first, then `esc
---   interrupt` (`esc again to interrupt` after one Esc).
--- - Earlier prompts in the transcript are `┃` rows too, but with no edge below them. The
---   popup of slash commands and `@` mentions sits right above the box, its rows `┃ /agents  …`
---   with a second `┃` at their end: not the box's.
--- - A dialog (the command palette, the model picker, v2's `What's new in 2.5.1` at start, the
---   sessions, …) is drawn over the screen, with a title row: the title, a gap and `esc` at its
---   right end. Over the box it breaks the edge (`╹▀▀▀▀▀▀    Session    ▀▀▀▀▀▀▀▀`). A permission
---   request (`△ Permission required`) and a question of the agent (`↑↓ select  enter submit
---   esc dismiss`) replace the box: `┃` rows with no edge.
--- - v2 starts with a blank screen, then `Starting background server...`, before its box.
--- A row of the transcript that ends in two spaces and `esc` reads as a dialog's title: the
--- send then waits until it scrolls away (or the send's timeout).

local M = {}

-- The box's left border (U+2503), its edge's corner (U+2579) and the edge's run (U+2580).
M.BAR = "\226\148\131"
M.CORNER = "\226\149\185"
M.HALF = "\226\150\128"

-- The footer's progress bar while a turn runs: U+2B1D and U+25A0.
local SPINNER = { "\226\172\157", "\226\150\160" }

-- The reason given when there is no input box starts with this.
local NO_BOX = "no input box on screen"

-- The error of M.input and M.busy given a screen M.parse found no box on (a programmer error).
local NOT_PARSED = "opencode screen: no input box parsed"

---The parsed screen (see M.parse). Indexes are 1-based in the screen's lines.
---@class duet.opencode.Screen
---@field edge? integer the box's edge row; nil when there is no box
---@field first? integer the input's first row
---@field last? integer the input's last row
---@field width? integer the box's width in display cells: its edge's, indent included
---@field reason? string why there is no input box; set when `edge` is nil

---The title of a dialog, when `line` is a dialog's title row: text, two spaces or more, and
---`esc` at its end (trailing spaces trimmed). The title may be drawn over a transcript prompt's
---`┃` row; the live box's own rows are never checked (see M.parse).
---@param line string
---@return string|nil
local function title_of(line)
  local before = line:gsub("%s+$", ""):match("^(.-%S)%s%s+esc$")
  if not before then
    return nil
  end
  local parts = vim.split(vim.trim(before), "%s%s+")
  return parts[#parts]
end

---@class duet.opencode.Edge
---@field indent string
---@field width integer display cells, the indent included
---@field chars integer characters, the indent included: each one cell wide
---@field broken boolean a run of `▀` again after other text: a dialog drawn over it

---The box's edge, when `line` is one: spaces, `╹`, a run of `▀`, then nothing or other text
---(the sidebar's, or a dialog's with more `▀` after it: broken).
---@param line string
---@return duet.opencode.Edge|nil
local function edge_of(line)
  local indent = line:match("^( *)" .. M.CORNER)
  if not indent then
    return nil
  end
  local at = #indent + #M.CORNER + 1
  local start = at
  while line:sub(at, at + #M.HALF - 1) == M.HALF do
    at = at + #M.HALF
  end
  if at == start then
    return nil
  end
  return {
    indent = indent,
    width = vim.fn.strdisplaywidth(line:sub(1, at - 1)),
    chars = vim.fn.strchars(line:sub(1, at - 1)),
    broken = line:find(M.HALF, at, true) ~= nil,
  }
end

---Whether `line` is a row of the box above `edge`: its indent and `┃`, then the end of the row
---or a space; not a popup's row, whose second `┃` closes it at the box's right end (the row
---as long as the edge, counted in characters: the edge's are one cell each whatever
---'ambiwidth' says). An input row that ends in `┃` short of that is the box's.
---@param line string
---@param edge duet.opencode.Edge
---@return boolean
local function box_row(line, edge)
  local head = edge.indent .. M.BAR
  if line:sub(1, #head) ~= head then
    return false
  end
  local rest = line:sub(#head + 1):gsub("%s+$", "")
  if rest == "" then
    return true
  elseif rest:sub(1, 1) ~= " " then
    return false
  end
  local popup = vim.endswith(rest, M.BAR) and vim.fn.strchars(head .. rest) == edge.chars
  return not popup
end

---Why there is no box, from what the screen shows instead.
---@param lines string[]
---@return string
local function no_box_reason(lines)
  for _, line in ipairs(lines) do
    if line:find("Permission required", 1, true) then
      return "a permission request is open"
    end
  end
  for _, line in ipairs(lines) do
    local bar = line:match("^%s*" .. M.BAR) ~= nil
    if bar and (line:find("esc dismiss", 1, true) or line:find("enter submit", 1, true)) then
      return "a question is open"
    end
  end
  for _, line in ipairs(lines) do
    if line:find("Starting background server", 1, true) then
      return NO_BOX .. ": starting up"
    end
  end
  return NO_BOX
end

---`line` cut to its first `width` display cells.
---@param line string
---@param width integer
---@return string
local function cut(line, width)
  if vim.fn.strdisplaywidth(line) <= width then
    return line
  end
  local kept, cells = {}, 0
  for _, char in ipairs(vim.fn.split(line, "\\zs")) do
    cells = cells + vim.fn.strdisplaywidth(char)
    if cells > width then
      break
    end
    kept[#kept + 1] = char
  end
  return table.concat(kept)
end

---Parse the screen: the live input box (its input rows and its edge), or why there is none.
---In this order:
--- - a dialog's title row anywhere but in the live box (see title_of): `a dialog is open:
---   <title>`, so typed input that ends in `  esc` stays input;
--- - the last edge row (see edge_of): broken, `a dialog is open`; none, the reason from the
---   screen (a permission request, a question, starting up, or no box);
--- - the box: the `┃` rows right above the edge at its indent (see box_row), at least four
---   (the top padding, an input row, the padding and the model's row); its input rows are those
---   between the top padding and the padding;
--- - the model row (the box's last): empty, `no model yet: starting up`; `No provider selected`,
---   `no provider selected` (Enter would open the dialog to connect one).
---@param lines string[]
---@return duet.opencode.Screen
function M.parse(lines)
  local row, edge
  for i = #lines, 1, -1 do
    edge = edge_of(lines[i])
    if edge then
      row = i
      break
    end
  end
  -- The box's rows (an intact edge's), which no title check reads.
  local top = row
  if edge and not edge.broken then
    while top > 1 and box_row(lines[top - 1], edge) do
      top = top - 1
    end
  end
  for i, line in ipairs(lines) do
    local in_box = top ~= nil and i >= top and i < row
    local title = not in_box and title_of(line) or nil
    if title then
      return { reason = "a dialog is open: " .. title }
    end
  end
  if not edge then
    return { reason = no_box_reason(lines) }
  elseif edge.broken then
    return { reason = "a dialog is open" }
  end
  if row - top < 4 then
    return { reason = NO_BOX }
  end
  -- Cut at the box's right end: the sidebar's text is not the model's.
  local model = vim.trim(cut(lines[row - 1], edge.width):sub(#edge.indent + #M.BAR + 1))
  if model == "" then
    return { reason = "no model yet: starting up" }
  elseif model:find("No provider selected", 1, true) then
    return { reason = "no provider selected" }
  end
  return { edge = row, first = top + 1, last = row - 3, width = edge.width }
end

-- The starts of the box's placeholder, an example prompt picked at random after them, cut to
-- the box's width (packages/tui/src/component/prompt/index.tsx at v2.5.1, placeholderText; the
-- same `Ask anything… "…"` in 1.19.6's captures): the normal one and shell mode's.
local PLACEHOLDERS = { 'Ask anything… "', 'Run a command… "' }

---The text typed in the box (duet.ScreenState's `input`): the input rows as shown, without the
---indent, the `┃` and the two spaces after it, cut at the box's right end (the sidebar's text
---dropped), trailing spaces removed, joined with "\n"; "" for the placeholder (one row that
---starts as one of PLACEHOLDERS). The screen has no colours: a typed text that starts like one
---reads as one too.
---@param lines string[]
---@param parsed duet.opencode.Screen with a box
---@return string
function M.input(lines, parsed)
  local rows = {}
  for k = assert(parsed.first, NOT_PARSED), assert(parsed.last, NOT_PARSED) do
    local row = cut(lines[k], assert(parsed.width, NOT_PARSED))
    row = row:gsub("^ *" .. M.BAR, ""):gsub("^  ?", ""):gsub("%s+$", "")
    rows[#rows + 1] = row
  end
  if #rows == 1 then
    for _, start in ipairs(PLACEHOLDERS) do
      if vim.startswith(rows[1], start) then
        return ""
      end
    end
  end
  return table.concat(rows, "\n")
end

---Whether the screen shows a turn running, for a parsed screen with a box (see M.parse): the
---footer, the row below the edge, starts with the progress bar (`⬝`, `■`) or says `esc
---interrupt` or `… to interrupt` (another key when the user remapped it). nil when there is no
---footer (the edge is the last row, or the row below it is blank): can't tell.
---@param lines string[]
---@param parsed duet.opencode.Screen with a box
---@return boolean|nil busy nil: can't tell
function M.busy(lines, parsed)
  local footer = vim.trim(lines[assert(parsed.edge, NOT_PARSED) + 1] or "")
  if footer == "" then
    return nil
  end
  for _, glyph in ipairs(SPINNER) do
    if vim.startswith(footer, glyph) then
      return true
    end
  end
  return footer:find("esc interrupt", 1, true) ~= nil or footer:find(" to interrupt", 1, true) ~= nil
end

return M
