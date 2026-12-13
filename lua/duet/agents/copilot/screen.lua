---@brief GitHub Copilot CLI's screen, read in one pure pass (M.parse): the live input box and its
--- rows, or the reason there is none, and whether a turn runs (M.busy). No I/O and no other duet
--- modules, so the adapter tests can load it on their own.
---
--- Copilot CLI's TUI, as 1.0.125 draws it (real runs in duet, in tmux, December 2026;
--- tests/captures/copilot holds them):
--- - The input box, at the bottom, in the first column, or right after the sidebar's `│`
---   (U+2502) when the sidebar is open on the left: a top row `╻` (U+257B) and a run of `▄`
---   (U+2584); one row per input row, `┃` (U+2503), a space and the text (an empty input is `┃`
---   and spaces; a longer input wraps, one row each); the edge, `╹` (U+2579) and a run of `▀`
---   (U+2580). A paste of many lines shows as a summary, `[Paste #1 - 30 lines]`; a one-line
---   paste of 200 characters shows as it is, wrapped.
--- - The footer, right below the edge: `Interactive · Manual Approval · / commands …` when idle
---   (`Plan ·`, `ctrl+c again to exit`, `← open sidebar · …`, cut with `…` when narrow); while a
---   turn runs, a spinner glyph (`●`, `◉`, `◎`, `○`) and `Working ctrl+c interrupt` (`◎ Working
---   · 1.1 KiB …`), or, with text typed meanwhile, `● ctrl+c interrupt · ctrl+enter enqueue`;
---   cut short when narrow (`◉ Wo ctrl+c interrupt · …`). The model label (`Copilot Fusion ·
---   Standard → …`) sits on the right, after a run of spaces. A Ctrl+C mid-turn ends it with
---   `● Operation cancelled by user` in the transcript and the idle footer.
--- - With the sidebar focused, the footer's part left of the sidebar's `│` shows the sidebar's
---   key hints (`↑/↓ · enter open · x close · n new`), and Copilot's part `→ focus timeline`
---   when idle (its busy text during a turn): a paste would go to the sidebar.
--- - Earlier prompts in the transcript are ` ▄▄▄…`, `  ❯ <text>` and ` ▀▀▀…`, one column in and
---   with no corners: never the box. The popup of slash commands sits right above the box's top
---   row, its rows `┃ ❯ /add-dir  …`: not the box's.
--- - Dialogs replace the box: the folder trust and the permission request are a box `╭──╮`
---   whose first row is its title (`│ Confirm folder trust │`; a permission request asks `Do
---   you want to run this command?`), and end with `↑/↓ to navigate · enter to select · esc to
---   cancel`; a question (ask_user) shows `Copilot needs information.` between rules, and
---   `… esc cancel`; the model picker is full screen, with its own search box (no corners) and
---   a hint that ends in `esc to cancel`, wrapped.
--- - At start, before the box, only the tab row `[Current]  Sessions   Issues …` shows.
--- Only 1.0.125 is checked: another version may draw it otherwise.

local M = {}

-- The sidebar's border (U+2502); the box's top corner (U+257B) and its run (U+2584); the box's
-- left border (U+2503); its edge's corner (U+2579) and the edge's run (U+2580).
M.SIDE = "\226\148\130"
M.TOP = "\226\149\187"
M.LOWER = "\226\150\132"
M.BAR = "\226\148\131"
M.CORNER = "\226\149\185"
M.HALF = "\226\150\128"

-- The spinner glyphs that start the footer while a turn runs (1.0.125's captures): `●`
-- (U+25CF), `◉` (U+25C9), `◎` (U+25CE), `○` (U+25CB).
M.SPINNER = { "\226\151\143", "\226\151\137", "\226\151\142", "\226\151\139" }

-- The reason given when there is no input box.
local NO_BOX = "no input box on screen"

-- The error of M.input and M.busy given a screen M.parse found no box on (a programmer error).
local NOT_PARSED = "copilot screen: no input box parsed"

---The parsed screen (see M.parse). Indexes are 1-based in the screen's lines.
---@class duet.copilot.Screen
---@field edge? integer the box's edge row; nil when there is no box
---@field first? integer the input's first row
---@field last? integer the input's last row
---@field sidebar? boolean the box is right of the sidebar
---@field reason? string why there is no input box; set when `edge` is nil

---The bytes of `line` before `glyph`, when `glyph` starts it ("") or follows a `│` (the
---sidebar's border, the last `│` and `glyph` pair in the row: the sidebar's text left of it may
---hold either); nil otherwise.
---@param line string
---@param glyph string
---@return string|nil
local function before(line, glyph)
  if vim.startswith(line, glyph) then
    return ""
  end
  local pair = M.SIDE .. glyph
  local at = nil
  local from = 1
  while true do
    local found = line:find(pair, from, true)
    if not found then
      break
    end
    at = found
    from = found + 1
  end
  return at and line:sub(1, at + #M.SIDE - 1) or nil
end

---The footer's two parts: the sidebar's (left of its `│`, the first in the row: the sidebar's
---part is its own key hints when focused, else blank or its session list's text) and Copilot's.
---Without the sidebar (`sidebar` false), or no `│` in the row, the sidebar's part is "".
---@param footer string
---@param sidebar boolean
---@return string side
---@return string main
local function footer_parts(footer, sidebar)
  local at = sidebar and footer:find(M.SIDE, 1, true) or nil
  if not at then
    return "", footer
  end
  return footer:sub(1, at - 1), footer:sub(at + #M.SIDE)
end

---Whether `line` is the box's edge (`╹▀`) or top row (`╻▄`), as `corner` and `run` say, at the
---first column or right after the sidebar; the bytes before it.
---@param line string
---@param corner string
---@param run string
---@return string|nil prefix
local function rule_of(line, corner, run)
  return before(line, corner .. run)
end

---Whether `line` is one of the box's input rows: `┃` at the first column or right after the
---sidebar (as the edge, `sidebar`), then the end of the row or a space.
---@param line string
---@param sidebar boolean
---@return boolean
local function box_row(line, sidebar)
  local prefix = before(line, M.BAR)
  if not prefix or (prefix ~= "") ~= sidebar then
    return false
  end
  local next_char = line:sub(#prefix + #M.BAR + 1, #prefix + #M.BAR + 1)
  return next_char == "" or next_char == " "
end

---`line` without the borders of a box it sits in (`│`) and spaces at either end.
---@param line string
---@return string
local function unboxed(line)
  local text = vim.trim(line)
  text = text:gsub("^" .. M.SIDE, ""):gsub(M.SIDE .. "$", "")
  return vim.trim(text)
end

---Whether `lines` hint at a dialog: `esc to cancel` or `esc cancel`, also across two rows (a
---wrapped hint).
---@param lines string[]
---@return boolean
local function esc_hint(lines)
  for i, line in ipairs(lines) do
    local text = unboxed(line) .. " " .. unboxed(lines[i + 1] or "")
    if text:find("esc to cancel", 1, true) or text:find("esc cancel", 1, true) then
      return true
    end
  end
  return false
end

---The title of a boxed dialog: the first row under a `╭` row that holds text.
---@param lines string[]
---@return string|nil
local function boxed_title(lines)
  for i, line in ipairs(lines) do
    local next_line = lines[i + 1]
    if vim.startswith(vim.trim(line), "\226\149\173") and next_line and vim.startswith(next_line, M.SIDE) then
      local title = unboxed(next_line)
      if title ~= "" then
        return title
      end
    end
  end
  return nil
end

---Why there is no box, from what the screen shows instead.
---@param lines string[]
---@return string
local function no_box_reason(lines)
  for _, line in ipairs(lines) do
    if vim.startswith(unboxed(line), "Do you want to") then
      return "a permission request is open"
    end
  end
  for _, line in ipairs(lines) do
    if line:find("Copilot needs information", 1, true) then
      return "a question is open"
    end
  end
  if esc_hint(lines) then
    local title = boxed_title(lines)
    return title and ("a dialog is open: " .. title) or "a dialog is open"
  end
  return NO_BOX
end

---Parse the screen: the live input box (its input rows and its edge), or why there is none.
--- - The edge: the last row that is `╹` and a run of `▀` at the first column or right after the
---   sidebar's `│` (the last such pair in the row: the sidebar's text may hold `│`, `┃`, `╹`;
---   so for the box's other rows). None: the reason from the screen, in this order: a row that asks `Do you
---   want to …` (a permission request), `Copilot needs information` (a question), a dialog's
---   `esc to cancel` or `esc cancel` (with a boxed dialog's title when it has one), else no box.
--- - The box: the input rows right above the edge (`┃` and a space, or `┃` alone, in the edge's
---   column), at least one, and right above them its top row (`╻▄…`).
--- - The footer, the row below the edge: the sidebar has focus when the sidebar's part of it
---   (left of its `│`) holds its key hints' `enter open` (`↑/↓ · enter open · x close · n new`),
---   or Copilot's part says `focus timeline`. Other text in the sidebar's part (an unfocused
---   sidebar's session list reaching that row) is no focus.
---@param lines string[]
---@return duet.copilot.Screen
function M.parse(lines)
  local row, prefix
  for i = #lines, 1, -1 do
    prefix = rule_of(lines[i], M.CORNER, M.HALF)
    if prefix then
      row = i
      break
    end
  end
  if not row then
    return { reason = no_box_reason(lines) }
  end
  local sidebar = prefix ~= ""
  local top = row - 1
  while top >= 1 and box_row(lines[top], sidebar) do
    top = top - 1
  end
  local top_prefix = top >= 1 and rule_of(lines[top], M.TOP, M.LOWER) or nil
  if not top_prefix or (top_prefix ~= "") ~= sidebar or row - top < 2 then
    return { reason = NO_BOX }
  end
  local side, main = footer_parts(lines[row + 1] or "", sidebar)
  if side:find("enter open", 1, true) or main:find("focus timeline", 1, true) then
    return { reason = "the sidebar has focus" }
  end
  return { edge = row, first = top + 1, last = row - 1, sidebar = sidebar }
end

---The input rows as shown, without the sidebar, the `┃` and the space after it, trailing
---spaces removed, joined with "\n" (an empty box: "").
---@param lines string[]
---@param parsed duet.copilot.Screen with a box
---@return string
function M.input(lines, parsed)
  local rows = {}
  for k = assert(parsed.first, NOT_PARSED), assert(parsed.last, NOT_PARSED) do
    local line = lines[k]
    local prefix = assert(before(line, M.BAR), NOT_PARSED)
    rows[#rows + 1] = (line:sub(#prefix + #M.BAR + 1):gsub("^ ", ""):gsub("%s+$", ""))
  end
  return table.concat(rows, "\n")
end

---The left part of Copilot's part of the footer (`main`, see footer_parts): without its leading
---spaces, up to the first run of two or more spaces, where the model label on the right
---(`Copilot Fusion · Standard → …`) starts. A footer cut short may run into the label with one
---space: then the part holds the label too.
---@param main string
---@return string
local function footer_left(main)
  local text = main:gsub("^%s+", "")
  local gap = text:find("  ", 1, true)
  return gap and text:sub(1, gap - 1) or text
end

---Whether the screen shows a turn running, for a parsed screen with a box (see M.parse): the
---footer, the row below the edge (right of the sidebar's `│` when the box is), at its left part
---(before the model label): it starts with a spinner glyph (M.SPINNER) and a space (or the glyph
---alone), or with `Working`, or holds `ctrl+c interrupt`. So a footer cut short in a narrow
---window (`◉ W ctrl+c in…`, `◉ …`) is busy, and a model label holding `Working` is not. Every
---idle footer starts with no such glyph (`Interactive ·`, `Plan ·`, `ctrl+c again to exit`,
---`← open sidebar`, `← use sidebar`, `→ focus timeline`). nil when there is no footer (the edge
---is the last row, or the row below it is blank): can't tell.
---@param lines string[]
---@param parsed duet.copilot.Screen with a box
---@return boolean|nil busy nil: can't tell
function M.busy(lines, parsed)
  local _, main = footer_parts(lines[assert(parsed.edge, NOT_PARSED) + 1] or "", parsed.sidebar == true)
  if vim.trim(main) == "" then
    return nil
  end
  local left = footer_left(main)
  for _, glyph in ipairs(M.SPINNER) do
    if left == glyph or vim.startswith(left, glyph .. " ") then
      return true
    end
  end
  return vim.startswith(left, "Working") or left:find("ctrl+c interrupt", 1, true) ~= nil
end

return M
