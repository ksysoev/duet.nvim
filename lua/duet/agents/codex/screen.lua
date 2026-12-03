---@brief Codex CLI's screen, read in one pure pass (M.parse): the live composer at the bottom
--- of the screen and its rows, or the reason there is none. No I/O and no other duet modules,
--- so the adapter tests can load it on their own.
---
--- Codex's TUI (codex-rs/tui, 0.173.0; its snapshot tests under `tui/src/bottom_pane/snapshots`,
--- `bottom_pane/request_user_input/snapshots`, `chatwidget/snapshots` and `onboarding/snapshots`
--- show these screens):
--- - The composer is the last row that starts with `› ` (U+203A and a space) in the first
---   column, with the input or the placeholder `Ask Codex to do anything` after it. A longer
---   input goes on rows indented by two spaces, blank rows included; a paste of more than 1000
---   characters shows as `[Pasted Content N chars]`.
--- - Below the composer: blank rows, then the footer, every row of it indented: `? for
---   shortcuts`, `N% context left`, `tab to queue message`, or only the status line of the model
---   and the folder (`GPT-5.6-Sol default · /tmp/project`). Popups (slash commands, `@` mentions,
---   the shortcuts list) and the status of a running task (`• Working (… esc to interrupt)`) are
---   drawn above the composer, which stays live.
--- - Earlier prompts in the transcript are `› ` rows too, with Codex's output below them in the
---   first column (`• …`): a `› ` row with such a row below is not the composer.
--- - A dialog replaces the composer and ends with a hint row: an approval request, the
---   folder-trust question and the update prompt (`› 1. …` and `  2. …` options; `Press enter to
---   confirm or esc to cancel`, `enter continue · esc …`), a question of the agent
---   (request_user_input: `  › 1. …` options or a `  › Type your answer` field, `enter to submit
---   answer | esc to interrupt`) and an MCP server's form (elicitation: `  › 4`, `enter to submit |
---   f6 to decline | esc to cancel`). Its `›` may be indented; the composer's never is.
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

---The text after a prompt row's `›` (and the spaces before it), or nil when `line` is not a
---prompt row: spaces, `›`, then a space or the end of the line (its trailing spaces trimmed).
---@param line string
---@return string|nil text
---@return boolean indented the `›` is not in the first column
local function prompt_of(line)
  local indent = line:match("^ *")
  local at = #indent + 1
  if line:sub(at, at + #M.PROMPT - 1) ~= M.PROMPT then
    return nil, false
  end
  local rest = line:sub(at + #M.PROMPT)
  if rest ~= "" and rest:sub(1, 1) ~= " " then
    return nil, false
  end
  return (rest:gsub("^ ", "")), indent ~= ""
end

---Whether `line` is an option of a numbered list that is not selected: `  N. text`.
---@param line string|nil
---@return boolean
local function is_option(line)
  return line ~= nil and line:match("^  %d+%. %S") ~= nil
end

-- Words of the composer's footer, which a dialog does not have.
local FOOTER =
  { "? for shortcuts", "context left", "tab to queue message", "again to quit", "again to edit", "esc close" }

-- Words of a dialog's hint row, which the composer's footer and a running task's status never
-- show (`esc to interrupt` is a running task's too: not one of them).
local HINTS = {
  "to submit",
  "esc to cancel",
  "enter to confirm",
  "enter continue",
  "press enter to",
  "to decline",
  "esc to go back",
  "navigate questions",
  "change question",
  "change field",
}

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

---Whether `line` is a footer row: a footer word, or the status line of the model and the
---folder (`  <model> · <path>`).
---@param line string
---@return boolean
local function is_footer(line)
  return has_any(line, FOOTER) or line:match("^%s+%S.* · [~/]") ~= nil or line:match("^%s+%S.* · %a:\\") ~= nil
end

---Whether a row in `from`..`to` is a dialog's hint.
---@param lines string[]
---@param from integer
---@param to integer
---@return boolean
local function hint_in(lines, from, to)
  for k = from, to do
    if has_any(lines[k], HINTS) then
      return true
    end
  end
  return false
end

---Whether a row in `from`..`to` is a footer row (see is_footer).
---@param lines string[]
---@param from integer
---@param to integer
---@return boolean
local function footer_in(lines, from, to)
  for k = from, to do
    if is_footer(lines[k]) then
      return true
    end
  end
  return false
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

---Parse the screen: the live composer (its first and last rows), or why there is none.
---The last prompt row is a dialog's when the bottom group below it has a hint row and no footer
---row (an indented `›` counts only then: else it is a typed line, skipped), or when it is a
---numbered option (`› N. …`) next to another (`  N. …`) with no footer row below.
---Otherwise it is the composer, unless something in the first column is below it. Its input
---runs to the last non-blank row above the footer: the bottom group of rows after a blank row,
---when that group has a footer row (see is_footer); else to the bottom.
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
  -- The bottom group: the last rows, up to a blank row. A dialog's hint is its last row(s),
  -- there, where the composer has its footer instead: not in a typed input above it.
  local group = bottom
  while group > 0 and not blank(lines[group]) do
    group = group - 1
  end
  local function hinted(from)
    return hint_in(lines, from, bottom) and not footer_in(lines, from, bottom)
  end
  local first, text, indented
  for i = bottom, 1, -1 do
    local t, ind = prompt_of(lines[i])
    -- An indented `›` is a dialog's (above its hint), or a typed line of the input: skipped.
    if t and (not ind or hinted(math.max(group, i) + 1)) then
      first, text, indented = i, t, ind
      break
    end
  end
  if not first then
    return { reason = no_prompt_reason(lines) }
  end
  ---@cast text string
  group = math.max(group, first)
  local dialog = "a dialog is open: " .. vim.trim(text)
  if indented or hinted(group + 1) then
    return { reason = dialog }
  end
  for k = first + 1, bottom do
    if not lines[k]:match("^%s") and not blank(lines[k]) then
      return { reason = NO_COMPOSER .. "newer output below the last " .. M.PROMPT .. " row" }
    end
  end
  local footer = footer_in(lines, first + 1, bottom)
  if text:match("^%d+%. %S") and not footer and (is_option(lines[first - 1]) or is_option(lines[first + 1])) then
    return { reason = dialog }
  end
  local last = bottom
  if group > first and footer_in(lines, group + 1, bottom) then
    last = first
    for k = group - 1, first, -1 do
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
