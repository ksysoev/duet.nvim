---@brief pi's screen, read in one pure pass (M.parse): the live input box and its rows, or the
--- reason there is none, and whether a turn runs (M.busy). No I/O and no other duet modules, so
--- the adapter tests can load it on their own.
---
--- pi's TUI, as 1.10.0 draws it, and 0.84.4 but for the working indicator (real runs in tmux,
--- December 2026; tests/captures/pi holds them; sources: pi-tui's Editor, pi-coding-agent's
--- CustomEditor.renderTopBorder, its working status indicator and its selectors, its CHANGELOG:
--- 0.85.0 moved the indicator into the top rule, 0.86.0 the retry and compaction spinners):
--- - The input box, at the bottom above the footer, full width, with no side borders: a rule of
---   `─` (U+2500) from the first column across the width, the input rows (the text from the first
---   column, wrapped; at most max(5, floor(rows * 0.3)) of them show; the empty box is one blank
---   row), and a rule below. An editor with `editorPaddingX` indents the rows. When the input
---   scrolls, the top rule has ` ↑ N more ` in its middle, the bottom one ` ↓ N more `. Below
---   the box: the slash-command popup's rows (`→ model  …`), then the footer (the folder, the
---   stats, an extension's status rows).
--- - A paste of more than 10 lines shows as `[paste #1 +31 lines]`, of more than 1000
---   characters as `[paste #1 1234 chars]`; a shorter one as its lines.
--- - While a turn runs, the working indicator is in the top rule: `── ⠇ Working ───…` (a
---   spinner and a message: `Retrying (1/3) in 1s... (escape to cancel)`, `Compacting
---   context... (escape to cancel)`, …), with ` ↑ N more ` further right when the input scrolls.
---   An extension can change the spinner and the message: still text in the rule. Esc ends the
---   turn: `Operation aborted` in the transcript, a plain rule. Before 0.85 the indicator is a
---   loader row above the box instead (` ⠧ Working...`: a space, a braille spinner frame, a
---   space, the message), then a blank row, then a plain top rule; an extension's editor that
---   does not embed the indicator draws it the same way.
--- - Dialogs take the box's place, between two rules too, the footer below, and end with a key
---   hint as their last row: the folder trust at start, an extension's select, confirm and input
---   (`↑↓ navigate  enter select  escape/ctrl+c cancel`, `enter submit  escape/ctrl+c cancel`),
---   the built-in selectors (`/model`: `… Escape/Ctrl+C to cancel`), an extension's custom UI
---   (the `question.ts` example: `↑↓ navigate • Enter to select • Esc to cancel`).
--- - At start the screen is blank for a moment, then the header and the box show at once.
--- Limits: an extension that hides the working indicator (`setWorkingVisible(false)`), or shows
--- it on a row above the box with spinner frames of its own (not braille), reads as not working.
--- An input whose last line reads as a key hint (`↑↓ …`, or `esc` and `cancel` in it) reads as a
--- dialog; a dialog without such a hint as its last row reads as the input box. 0.84.4 and
--- 1.10.0 are checked.

local M = {}

-- The rule's character (U+2500) and the scroll indicator's arrows (U+2191, U+2193).
M.RULE = "\226\148\128"
M.UP = "\226\134\145"
M.DOWN = "\226\134\147"

-- The fewest `─` of a plain rule.
local MIN_RULE = 10

local NO_BOX = "no input box on screen"
local STARTING = NO_BOX .. ": starting up"
local DIALOG = "a dialog is open"

-- The error of M.input and M.busy given a screen M.parse found no box on (a programmer error).
local NOT_PARSED = "pi screen: no input box parsed"

---The parsed screen (see M.parse). Indexes are 1-based in the screen's lines.
---@class duet.pi.Screen
---@field top? integer the box's top rule; nil when there is no box
---@field bottom? integer its bottom rule
---@field status? string the working indicator's text (spinner and message), in the top rule or
---on a loader row above it
---@field reason? string why there is no input box; set when `top` is nil

---@param line string
---@return boolean
local function blank(line)
  return line:find("%S") == nil
end

---The number of `─` at the start of `text`, and the rest of it.
---@param text string
---@return integer n
---@return string rest
local function leading_rule(text)
  local n, i = 0, 1
  while text:sub(i, i + #M.RULE - 1) == M.RULE do
    n = n + 1
    i = i + #M.RULE
  end
  return n, text:sub(i)
end

---Whether `text` is only `─` (none counts too).
---@param text string
---@return boolean
local function only_rule(text)
  local _, rest = leading_rule(text)
  return rest == ""
end

---Whether `line` is a plain rule: `─` from the first column, at least MIN_RULE, nothing else
---but trailing spaces.
---@param line string
---@return boolean
local function is_plain(line)
  local n, rest = leading_rule((line:gsub("%s+$", "")))
  return n >= MIN_RULE and rest == ""
end

---The arrow of a scroll rule (`───── ↑ 4 more ─────`, `─── ↑ 4 more ───`): M.UP or M.DOWN; nil
---for another row.
---@param line string
---@return string|nil
local function scroll_arrow(line)
  local n, rest = leading_rule((line:gsub("%s+$", "")))
  if n == 0 then
    return nil
  end
  for _, arrow in ipairs({ M.UP, M.DOWN }) do
    local after = rest:match("^ " .. arrow .. " %d+ more(.*)$")
    if after and (after == "" or (after:sub(1, 1) == " " and only_rule(after:sub(2)))) then
      return arrow
    end
  end
  return nil
end

---The working indicator's text in a top rule (`── ⠇ Working ───…`, perhaps with ` ↑ N more `
---further right): the text after `── ` up to the next ` ─`; nil for a row that is not one (it
---starts with exactly two `─` and a space, ends with `─`, and is no scroll rule).
---@param line string
---@return string|nil
local function status_of(line)
  local text = line:gsub("%s+$", "")
  local n, rest = leading_rule(text)
  local body = rest:sub(2)
  if n ~= 2 or rest:sub(1, 1) ~= " " or not vim.endswith(text, M.RULE) then
    return nil
  elseif body:find("^%s") or vim.startswith(body, M.RULE) or scroll_arrow(line) then
    return nil
  end
  local stop = body:find(" " .. M.RULE, 1, true)
  return vim.trim(stop and body:sub(1, stop - 1) or body)
end

---Whether a row in the box reads as a dialog's key hint: it starts with `↑↓`, or has the words
---`esc` (or `escape`) and `cancel` in it (`escape/ctrl+c cancel`, `Esc to cancel`), case ignored.
---@param line string
---@return boolean
local function is_hint(line)
  local text = vim.trim(line)
  if vim.startswith(text, M.UP .. M.DOWN) then
    return true
  end
  local lower = text:lower()
  local esc = lower:find("%f[%a]esc%f[%A]") or lower:find("%f[%a]escape%f[%A]")
  return esc ~= nil and lower:find("%f[%a]cancel%f[%A]") ~= nil
end

---Why the rows between the rules (`from`..`to`) are a dialog, not the input box; nil when they
---are the box. A dialog: the last row with text reads as a key hint (hint rows above it do not
---count). Its title is its first row with text.
---@param lines string[]
---@param from integer
---@param to integer
---@return string|nil
local function dialog_reason(lines, from, to)
  local last
  for i = to, from, -1 do
    if not blank(lines[i]) then
      last = i
      break
    end
  end
  if not last or not is_hint(lines[last]) then
    return nil
  end
  for i = from, last do
    if not blank(lines[i]) then
      return DIALOG .. ": " .. vim.trim(lines[i])
    end
  end
  return DIALOG
end

---The working indicator's text on a loader row (` ⠇ Working...`: one space, a braille spinner
---frame U+2800-U+28FF, a space and text): the spinner and the message, trimmed; nil for another
---row (a lone frame without text too).
---@param line string
---@return string|nil
local function loader_of(line)
  local frame, text = line:match("^ (\226[\160-\163][\128-\191]) (.*)$")
  if not frame or blank(text) then
    return nil
  end
  return frame .. " " .. vim.trim(text)
end

---The working indicator on a row above the top rule at `top` (pi before 0.85): a loader row right
---above it, or one row higher with a blank row between; nil when there is none.
---@param lines string[]
---@param top integer
---@return string|nil
local function loader_above(lines, top)
  local above = lines[top - 1]
  if not above then
    return nil
  elseif not blank(above) then
    return loader_of(above)
  end
  return lines[top - 2] and loader_of(lines[top - 2])
end

---Whether `line` is as wide as `rule` (both with trailing spaces trimmed): the same display
---width, or the same number of characters. pi counts `─` and a spinner such as `●` one cell
---each, which 'ambiwidth' "double" makes two; a wide character in the indicator's message is
---two cells in both.
---@param line string
---@param rule string
---@return boolean
local function as_wide(line, rule)
  line, rule = line:gsub("%s+$", ""), rule:gsub("%s+$", "")
  return vim.fn.strdisplaywidth(line) == vim.fn.strdisplaywidth(rule) or vim.fn.strchars(line) == vim.fn.strchars(rule)
end

---Parse the screen: the live input box (its two rules), or why there is none.
--- - The bottom rule: the last row that is a plain rule or a `↓ N more` scroll rule. None: no
---   box (all rows blank: pi is starting up).
--- - The top rule: the nearest row above it, as wide as it (see as_wide), that is a plain
---   rule, a `↑ N more` scroll rule or a rule with the working indicator; a narrower `─` row
---   (`──────────`, `── Summary ──` in the input) is input. None, or no row between the two: no
---   box.
--- - The rows between them are a dialog (see dialog_reason), with its first text as its title;
---   else the input box.
--- - The status: the working indicator in the top rule, else on a loader row above it (see
---   loader_above).
---@param lines string[]
---@return duet.pi.Screen
function M.parse(lines)
  local bottom
  for i = #lines, 1, -1 do
    if is_plain(lines[i]) or scroll_arrow(lines[i]) == M.DOWN then
      bottom = i
      break
    end
  end
  if not bottom then
    for _, line in ipairs(lines) do
      if not blank(line) then
        return { reason = NO_BOX }
      end
    end
    return { reason = STARTING }
  end
  local top, status
  for i = bottom - 1, 1, -1 do
    if as_wide(lines[i], lines[bottom]) then
      status = status_of(lines[i])
      if status or is_plain(lines[i]) or scroll_arrow(lines[i]) == M.UP then
        top = i
        break
      end
    end
  end
  if not top or top + 1 >= bottom then
    return { reason = NO_BOX }
  end
  local reason = dialog_reason(lines, top + 1, bottom - 1)
  if reason then
    return { reason = reason }
  end
  return { top = top, bottom = bottom, status = status or loader_above(lines, top) }
end

---The input rows as shown (between the rules), trailing spaces removed, joined with "\n"; ""
---for the empty box.
---@param lines string[]
---@param parsed duet.pi.Screen with a box
---@return string
function M.input(lines, parsed)
  local top = assert(parsed.top, NOT_PARSED)
  local rows = {}
  for i = top + 1, assert(parsed.bottom, NOT_PARSED) - 1 do
    rows[#rows + 1] = (lines[i]:gsub("%s+$", ""))
  end
  return table.concat(rows, "\n")
end

---Whether a turn runs: the working indicator shows, in the box's top rule or above it.
---@param _ string[] the screen's lines
---@param parsed duet.pi.Screen with a box
---@return boolean
function M.busy(_, parsed)
  assert(parsed.top, NOT_PARSED)
  return parsed.status ~= nil
end

return M
