---@brief Codex CLI's screen, read in one pure pass (M.parse): the live composer at the bottom
--- of the screen and its rows, or the reason there is none. No I/O and no other duet modules,
--- so the adapter tests can load it on their own.
---
--- Codex's TUI (codex-rs/tui, 0.173.0; its snapshot tests under `tui/src/bottom_pane/snapshots`,
--- `chatwidget/snapshots` and `onboarding/snapshots` show these screens):
--- - The composer is the last row that starts with `› ` (U+203A and a space), with the input or
---   the placeholder `Ask Codex to do anything` after it. A longer input goes on rows indented by
---   two spaces, blank rows included; a paste of more than 1000 characters shows as
---   `[Pasted Content N chars]`.
--- - Below the composer: blank rows, then the footer (`? for shortcuts`, `N% context left`, the
---   model and folder, `tab to queue message`), every row of it indented. Popups (slash commands,
---   `@` mentions, the shortcuts list) and the status of a running task (`• Working (… esc to
---   interrupt)`) are drawn above the composer, which stays live.
--- - Earlier prompts in the transcript are `› ` rows too, with Codex's output below them in the
---   first column (`• …`): a `› ` row with such a row below is not the composer.
--- - A dialog (an approval request, the folder-trust question, the update prompt) replaces the
---   composer with a numbered list whose selected row is `› N. …` and the others `  N. …`,
---   then a hint row (`Press enter to confirm or esc to cancel`, `enter continue · esc …`).
--- - The sign-in screen (`Welcome to Codex`, `> 1. Sign in with ChatGPT`) has no `› ` row.

local M = {}

-- The composer's prompt: U+203A (single right-pointing angle quotation mark).
M.PROMPT = "\226\128\186"

-- The reason given when there is no live composer starts with this.
local NO_COMPOSER = "no composer on screen: "

---The parsed screen (see M.parse). Indexes are 1-based in the screen's lines.
---@class duet.codex.Screen
---@field first? integer the composer's row; nil when there is none
---@field last? integer the input's last row (the composer's row for a one-row input)
---@field reason? string why there is no live composer; set when `first` is nil

---@param line string
---@return boolean
local function blank(line)
  return line:match("^%s*$") ~= nil
end

---Whether `line` is a prompt row: `›` then a space, or `›` alone (its trailing spaces trimmed).
---@param line string
---@return boolean
local function is_prompt(line)
  if line:sub(1, #M.PROMPT) ~= M.PROMPT then
    return false
  end
  local rest = line:sub(#M.PROMPT + 1)
  return rest == "" or rest:sub(1, 1) == " "
end

---The text after a prompt row's `› `.
---@param line string
---@return string
local function prompt_text(line)
  return (line:sub(#M.PROMPT + 1):gsub("^ ", ""))
end

---Whether `line` is an option of a numbered list that is not selected: `  N. text`.
---@param line string|nil
---@return boolean
local function is_option(line)
  return line ~= nil and line:match("^  %d+%. %S") ~= nil
end

-- Rows of the composer's footer, which a dialog does not have.
local FOOTER = { "? for shortcuts", "context left", "tab to queue message" }

-- Rows of a dialog's hint, below its options.
local HINTS = { "esc to cancel", "enter to confirm", "enter continue", "press enter to" }

---@param line string
---@param needles string[]
---@return boolean
local function has_any(line, needles)
  local lower = line:lower()
  for _, needle in ipairs(needles) do
    if lower:find(needle, 1, true) then
      return true
    end
  end
  return false
end

---Whether the prompt row at `i` is a dialog's selected option: `› N. text`, with another
---option right above or below it or a dialog's hint below it, and no composer footer below
---(a typed `1. …` in the composer has one).
---@param lines string[]
---@param i integer
---@param bottom integer the last non-blank row
---@return boolean
local function is_dialog(lines, i, bottom)
  if not prompt_text(lines[i]):match("^%d+%. %S") then
    return false
  end
  local hint = false
  for k = i + 1, bottom do
    if has_any(lines[k], FOOTER) then
      return false
    end
    hint = hint or has_any(lines[k], HINTS)
  end
  return hint or is_option(lines[i - 1]) or is_option(lines[i + 1])
end

---The reason when no row is the composer: the sign-in screen, or none at all.
---@param lines string[]
---@return string
local function no_prompt_reason(lines)
  for _, line in ipairs(lines) do
    if line:find("Sign in with ChatGPT", 1, true) or line:find("Welcome to Codex", 1, true) then
      return NO_COMPOSER .. "the sign-in screen"
    end
  end
  return NO_COMPOSER .. "no " .. M.PROMPT .. " row"
end

---Parse the screen: the live composer (its first and last rows), or why there is none. The
---composer is the last prompt row with nothing in the first column below it; its input runs
---to the last non-blank row above the footer, the bottom group of rows after a blank row (to
---the bottom when no blank row follows the composer). An input of several paragraphs with no
---footer below would lose its last one to the footer: Codex always draws a footer.
---@param lines string[]
---@return duet.codex.Screen
function M.parse(lines)
  local bottom = 0
  for i = #lines, 1, -1 do
    if not blank(lines[i]) then
      bottom = i
      break
    end
  end
  local first
  for i = bottom, 1, -1 do
    if is_prompt(lines[i]) then
      first = i
      break
    end
  end
  if not first then
    return { reason = no_prompt_reason(lines) }
  end
  for k = first + 1, bottom do
    if not lines[k]:match("^%s") and not blank(lines[k]) then
      return { reason = NO_COMPOSER .. "newer output below the last " .. M.PROMPT .. " row" }
    end
  end
  if is_dialog(lines, first, bottom) then
    return { reason = "a dialog is open: " .. vim.trim(prompt_text(lines[first])) }
  end
  -- The footer: the bottom rows up to a blank row, unless that run reaches the composer.
  local footer = bottom
  while footer > first and not blank(lines[footer]) do
    footer = footer - 1
  end
  -- No blank row below the composer: no footer on screen (cut off), the input runs to the bottom.
  local last = bottom
  if footer > first then
    last = first
    for k = footer - 1, first, -1 do
      if not blank(lines[k]) then
        last = k
        break
      end
    end
  end
  return { first = first, last = last }
end

---The composer's rows as shown, `› ` included, trailing spaces removed, joined with "\n".
---@param lines string[]
---@param parsed duet.codex.Screen with a composer
---@return string
function M.input(lines, parsed)
  local rows = {}
  for k = parsed.first, parsed.last do
    rows[#rows + 1] = (lines[k]:gsub("%s+$", ""))
  end
  return table.concat(rows, "\n")
end

return M
