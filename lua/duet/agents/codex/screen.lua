---@brief Codex CLI's screen, read in one pure pass (M.parse): the live composer at the bottom
--- of the screen and its rows, or the reason there is none, and whether a turn runs (M.busy).
--- No I/O and no other duet modules,
--- so the adapter tests can load it on their own.
---
--- Codex's TUI (codex-rs/tui, 0.173.0; its snapshot tests under `tui/src/bottom_pane/snapshots`,
--- `bottom_pane/request_user_input/snapshots`, `chatwidget/snapshots` and `onboarding/snapshots`
--- show these screens):
--- - The composer is the last row that starts with `› ` (U+203A and a space) in the first
---   column, with the input or the placeholder `Ask Codex to do anything` after it (the
---   placeholders, checked against codex-rs/tui at rust-v0.178.0: M.PLACEHOLDERS; none is a
---   random example prompt). A longer
---   input goes on rows indented by two spaces, blank rows included; a paste of more than 1000
---   characters shows as `[Pasted Content N chars]`.
--- - Below the composer: blank rows, then the footer, every row of it indented: `? for
---   shortcuts`, `N% context left`, `tab to queue message`, `← for agents · esc to interrupt`
---   (0.174.0, while a turn runs), or only the status line of the model
---   and the folder (`GPT-5.6-Sol default · /tmp/project`). Popups (slash commands, `@` mentions,
---   the shortcuts list) and the status of a running task (`• Working (… esc to interrupt)`, read
---   by M.busy) are drawn above the composer, which stays live.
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

-- Words of the composer's footer, which a dialog does not have.
local FOOTER = {
  "? for shortcuts",
  "context left",
  "tab to queue message",
  "again to quit",
  "again to edit",
  "esc close",
  "← for agents",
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
---The last prompt row (`›`, indented or not) decides:
--- - indented with no footer row below: a dialog's (a question or a form; its hint may be off
---   screen). Indented with a footer row below, it is a typed line of the input: the composer is
---   the last first-column prompt row above it;
--- - a numbered option (`› N. …`) with no footer row below: a dialog's (an approval, the trust
---   question, a selection; its other options and hint may be off screen or wrapped). Safety
---   first: Enter there could approve a command. The trade-off: a typed numbered list cut off
---   above its footer reads as a dialog too, so a send waits until the footer shows;
--- - else the composer, unless something in the first column is below it. Hint words in other
---   rows below it are a typed input's, not a dialog's.
---The input runs to the last non-blank row above the footer: the bottom group of rows after a
---blank row, when that group has a footer row (see is_footer); else to the bottom.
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
  local first, text
  for i = bottom, 1, -1 do
    local t, indented = prompt_of(lines[i])
    if t and not indented then
      first, text = i, t
      break
    elseif t and not footer_in(lines, i + 1, bottom) then
      return { reason = "a dialog is open: " .. vim.trim(t) }
    end
  end
  if not first then
    return { reason = no_prompt_reason(lines) }
  end
  ---@cast text string
  for k = first + 1, bottom do
    if not lines[k]:match("^%s") and not blank(lines[k]) then
      return { reason = NO_COMPOSER .. "newer output below the last " .. M.PROMPT .. " row" }
    end
  end
  if text:match("^%d+%. %S") and not footer_in(lines, first + 1, bottom) then
    return { reason = "a dialog is open: " .. vim.trim(text) }
  end
  -- The bottom group: the last rows, up to a blank row, unless that run reaches the composer.
  local group = bottom
  while group > first and not blank(lines[group]) do
    group = group - 1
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

-- The start of the status row's clock: `(` and the elapsed time as Codex writes it (`0s`,
-- `1m 05s`, `1h 02m 03s`; status_indicator_widget.rs, fmt_elapsed_compact).
local ELAPSED = "%(%d+[hms][%dhms ]*"

---Whether the screen shows Codex working, for a parsed screen with a live composer (see
---M.parse). While a turn runs, Codex draws its status row above the composer, in the first
---column: an optional activity glyph (`•`, `◦`), a header (`Working`, or a summary of the
---model's reasoning), then the elapsed time and the interrupt hint, `(0s • esc to interrupt)`
---(another key when the user remapped it), and maybe ` · ` and a message (codex-rs/tui,
---status_indicator_widget.rs). Codex takes the row away once the turn ends or is interrupted.
---It is the top of the bottom pane: below it come only indented rows (details), the previews
---of queued input (`• Queued follow-up inputs`, `• Messages to be submitted …`, then indented
---rows) and popups; the transcript is above it.
---Busy when the footer below the input says `… to interrupt` (Codex 0.174.0 draws `← for
---agents · esc to interrupt` there while a turn runs, also in the moments it hides the status
---row). Else the nearest first-column row above the composer that is not a prompt row (`› `)
---nor a preview's heading decides: busy when the clock and the hint end it (or come before
---` · `); can't tell (nil) when it has the clock without the hint (`(0s)`: Codex hides it while
---it reconnects, `• Reconnecting to server… (3s)`) or is cut to the terminal's width with `…`
---(`• Working (0s • esc…`, `• Investigating the parser t…`); else false (a cell of the
---transcript, a reply that quotes the row). Codex also hides the row while it streams a
---message into the transcript, its last answer or one between tool calls
---(chatwidget/streaming.rs): without the footer's hint the screen then reads as not busy.
---@param lines string[] the screen's lines
---@param parsed duet.codex.Screen M.parse(lines), with a composer
---@return boolean|nil busy nil: can't tell
function M.busy(lines, parsed)
  if not parsed.first then
    return false
  end
  local footer = {}
  for k = (parsed.last or parsed.first) + 1, #lines do
    footer[#footer + 1] = vim.trim(lines[k])
  end
  if table.concat(footer, " "):find(" to interrupt", 1, true) then
    return true
  end
  for k = parsed.first - 1, 1, -1 do
    local line = lines[k]:gsub("%s+$", "")
    local skip = line == ""
      or line:match("^%s") ~= nil
      or prompt_of(line) ~= nil
      or vim.startswith(line, "• Queued ")
      or vim.startswith(line, "• Messages to be submitted")
    if not skip then
      local hint = ELAPSED .. " • [^()]- to interrupt%)"
      if line:find(hint .. "$") or line:find(hint .. " · ") then
        return true
      elseif line:find(ELAPSED .. "%)$") or line:find(ELAPSED .. "%) · ") or vim.endswith(line, "…") then
        return nil
      end
      return false
    end
  end
  return false
end

-- The composer's placeholders (codex-rs/tui at rust-v0.178.0): chatwidget.rs' PLACEHOLDER and
-- SIDE_PLACEHOLDER, chat_composer.rs' set_parent_owned_thread, and the texts it shows while input
-- is disabled (chat_composer.rs' "Input disabled." and "Shutting down...",
-- misalignment_policy.rs, user_verification.rs, windows_sandbox_prompts.rs). Codex draws one
-- dimmed, on one row, cut at the composer's width (ratatui's Line::render: no wrap, no `…`).
M.PLACEHOLDERS = {
  "Ask Codex to do anything",
  "Ask a follow-up question",
  "Viewing sub-agent — direct input is disabled",
  "Input disabled.",
  "Shutting down...",
  "Chat stopped as a precaution",
  "Complete user verification to continue.",
  "Input disabled until setup completes.",
}

-- A shorter start of a placeholder is typed text, not one cut at the width.
local CUT_MIN = 12

-- How many characters short of the widest other row a cut placeholder's row may end: the
-- composer's right margin, and a space the cut left at the end (trimmed).
local CUT_SLACK = 2

---Whether the composer's row `row` (trailing spaces removed) reaches the screen's width, as a
---placeholder cut there does. The screen's lines come without the terminal's width: the widest
---of the other rows (`skip_first`..`skip_last` are the composer's) stands for it, counted in
---characters ('ambiwidth' aside). With no row wider than it, a row is not taken as cut.
---@param lines string[]
---@param row string
---@param skip_first integer
---@param skip_last integer
---@return boolean
local function reaches_width(lines, row, skip_first, skip_last)
  local widest = 0
  for k, line in ipairs(lines) do
    if k < skip_first or k > skip_last then
      widest = math.max(widest, vim.fn.strchars((line:gsub("%s+$", ""))))
    end
  end
  local chars = vim.fn.strchars(row)
  return widest > chars and chars >= widest - CUT_SLACK
end

---Whether `text`, one row of the composer without its `› `, is a placeholder (M.PLACEHOLDERS),
---whole or, when `cut` (the row reaches the screen's width, see reaches_width), cut there (its
---start, at least CUT_MIN bytes). A start of one that does not reach the width is typed text.
---The screen has no colours: a typed text that looks like one reads as one too.
---@param text string
---@param cut boolean
---@return boolean
local function is_placeholder(text, cut)
  for _, placeholder in ipairs(M.PLACEHOLDERS) do
    if text == placeholder or (cut and #text >= CUT_MIN and vim.startswith(placeholder, text)) then
      return true
    end
  end
  return false
end

---The text typed in the composer (duet.ScreenState's `input`): its rows, trailing spaces
---removed, without the `› ` of the first row and the two-space indent of the others, joined
---with "\n"; "" for a placeholder on one row (see is_placeholder and reaches_width).
---@param lines string[]
---@param parsed duet.codex.Screen with a composer
---@return string
function M.input(lines, parsed)
  local rows = {}
  for k = parsed.first, parsed.last do
    local row = lines[k]:gsub("%s+$", "")
    if k == parsed.first then
      row = prompt_of(row) or row
    else
      row = row:gsub("^  ", "")
    end
    rows[#rows + 1] = row
  end
  if #rows == 1 then
    local row = lines[parsed.first]:gsub("%s+$", "")
    if is_placeholder(rows[1], reaches_width(lines, row, parsed.first, parsed.last)) then
      return ""
    end
  end
  return table.concat(rows, "\n")
end

return M
