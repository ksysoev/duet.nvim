---@brief Kiro CLI's screen, read in one pure pass (M.parse): the live input box and its rows, or
--- the reason there is none, and whether a turn runs (M.busy). No I/O and no other duet modules,
--- so the adapter tests can load it on their own.
---
--- Kiro CLI's TUI (`kiro-cli chat --v3`), as 3.10.2 draws it (real runs in duet, in tmux,
--- December 2026; tests/captures/kiro holds them):
--- - The input box, at the bottom, full width, with no side borders, top to bottom: a rule of `─`
---   (U+2500) from the first column across the width; the status row `<agent> · <model> · ◔ N%`
---   (no indent); the folder row `<cwd> · (<branch>)`, wrapped onto more rows in a narrow
---   window; a blank row; the prompt row, `›` (U+203A) in the first column and the input. An
---   empty input shows a placeholder after two spaces: `›  ask a question or describe a task ↵`
---   when idle, `›  Kiro is working · 6s · Type to steer · Ctrl+S to queue` while a turn runs
---   (wrapped in a narrow window), `›  Initializing · type to queue a message` while Kiro starts
---   up (its MCP servers loading: a few seconds, the box drawn at once, `• Initializing...` right
---   above it; text typed then is queued, and the status row is missing in the very first frame).
---   duet reads a placeholder, all its wrapped rows, as the empty input "" (the working one's
---   seconds tick: read as shown, it would pass for a paste). Typed text follows `› `;
---   its wrapped rows and later lines are indented by two spaces. A long paste shows as a chip
---   (`30 lines ▸`) at its end, and `Press Tab to expand` on the first row.
--- - The transcript, above the box, has rules too: one above each prompt (`  <prompt>`, indented).
---   The box's rule is the one right above the status row.
--- - Below the prompt row, the box still in place: ` Press Ctrl+C or Ctrl+D again to exit` after
---   a Ctrl+C at idle; the menu of slash commands (`/agent  List or switch agents…`, `(+40
---   more)`, a rule, ` esc to cancel · ↑↓ to navigate · ↵ to select`), which takes no paste
---   from the box: the box stays live; the pickers of `/model` and `/agent` (`Select model:`,
---   …, a hint that ends in `esc to close`), which take the keys.
--- - A turn: `ᗤ Thinking... (esc to cancel)` above the box at its start (the glyph animates); a
---   tool running is `◦ ran 1 command  8.7s` and `  └ running <description>  ctrl+b to
---   background` (`▸` once done); the turn ends with `▸ Credits: turn 0.08 • session 0.12 |
---   Time: 10s` (`▸ Time: 5s` when cancelled, then a passing `• Cancelled streaming`). With text
---   typed while a reply streams, nothing on screen says a turn runs.
--- - Dialogs replace the box (no status row, no prompt row): the folder trust (`Trust this
---   workspace?`, `❯ Trust, continue`, hint `esc to exit · …`) and the permission request
---   (` <description> requires approval`, the description wrapped onto more rows in a narrow
---   window, `❯ Allow once`, …, hint `esc to close · … · Tab to edit`).
--- `KIRO_SCREEN_READER=1` draws the same. Only 3.10.2 is checked: another version, or a theme
--- (`themes_v2`) or ASCII mode that changes the prompt symbol or the glyphs, may draw it otherwise.

local M = {}

-- The prompt row's symbol (U+203A), the rule's character (U+2500), the status row's separator
-- (` · `, U+00B7), a running tool's glyph (U+25E6) and its detail row's corner (U+2514).
M.PROMPT = "\226\128\186"
M.RULE = "\226\148\128"
M.DOT = " \194\183 "
M.TOOL = "\226\151\166"
M.CORNER = "\226\148\148"

-- The placeholders of the prompt row: two spaces after `›`; their start, which a narrow window
-- does not wrap.
M.IDLE = M.PROMPT .. "  ask a question"
M.WORKING = M.PROMPT .. "  Kiro is working"
M.STARTING = M.PROMPT .. "  Initializing"

-- The fewest `─` of the box's rule.
local MIN_RULE = 20

local NO_BOX = "no input box on screen"
local STARTING = "Kiro is starting"

-- The error of M.input and M.busy given a screen M.parse found no box on (a programmer error).
local NOT_PARSED = "kiro screen: no input box parsed"

-- The row Kiro shows above the box while it starts up: `• Initializing...`, all of it (a
-- reply's row starts with `• ` too).
local INITIALIZING = "\226\128\162 Initializing..."

---The parsed screen (see M.parse). Indexes are 1-based in the screen's lines.
---@class duet.kiro.Screen
---@field rule? integer the box's rule; nil when there is no box
---@field first? integer the input's first row: the prompt row
---@field last? integer the input's last row
---@field reason? string why there is no input box; set when `rule` is nil

---@param line string
---@return boolean
local function blank(line)
  return line:find("%S") == nil
end

---Whether `line` is a rule: `─` from the first column, at least MIN_RULE, and nothing else but
---trailing spaces.
---@param line string
---@return boolean
local function is_rule(line)
  local text = line:gsub("%s+$", "")
  local n = 0
  for i = 1, #text, #M.RULE do
    if text:sub(i, i + #M.RULE - 1) ~= M.RULE then
      return false
    end
    n = n + 1
  end
  return n >= MIN_RULE
end

---Whether `line` is the box's status row: no indent, and ` · ` between its parts.
---@param line? string
---@return boolean
local function is_status(line)
  return line ~= nil and line:find("^%S") ~= nil and line:find(M.DOT, 1, true) ~= nil
end

---Whether `line` is a row of the permission request: its description's end (`requires
---approval`), its first choice (`❯ Allow once`) or its hint (`… Tab to edit`), so a description
---wrapped onto more rows is found too.
---@param line string
---@return boolean
local function is_permission(line)
  local text = vim.trim(line)
  return vim.endswith(text, "requires approval")
    or vim.startswith(text, "\226\157\175 Allow once") -- `❯ Allow once`
    or (vim.startswith(text, "esc to close") and vim.endswith(text, "Tab to edit"))
end

---Why there is no box, from what the screen shows instead.
---@param lines string[]
---@return string
local function no_box_reason(lines)
  local empty = true
  for _, line in ipairs(lines) do
    if is_permission(line) then
      return "a permission request is open"
    end
    empty = empty and blank(line)
  end
  for _, line in ipairs(lines) do
    if vim.trim(line) == "Trust this workspace?" then
      return "the folder trust dialog is open"
    elseif vim.trim(line) == INITIALIZING then
      return STARTING
    end
  end
  return empty and STARTING or NO_BOX
end

---Whether the last row above the box's rule that is not blank is `• Initializing...`: Kiro
---starts up, though text typed into the box hides the start-up placeholder.
---@param lines string[]
---@param rule integer the box's rule
---@return boolean
local function initializing(lines, rule)
  for i = rule - 1, 1, -1 do
    if not blank(lines[i]) then
      return vim.trim(lines[i]) == INITIALIZING
    end
  end
  return false
end

---Why the rows below the input (`below`, trimmed, the blank ones left out) leave the box not
---live, nil when it is: nothing; the hint after a Ctrl+C; the slash menu (its first row a
---command, its last the hint `esc to cancel …`).
---@param below string[]
---@return string|nil
local function below_reason(below)
  local last = below[#below]
  if not last then
    return nil
  elseif #below == 1 and vim.startswith(last, "Press Ctrl+C or Ctrl+D again to exit") then
    return nil
  elseif vim.startswith(below[1], "/") and vim.startswith(last, "esc to cancel") then
    return nil
  elseif last:find("esc to close", 1, true) then
    return "a picker is open"
  end
  return "no input box at the bottom of the screen"
end

---Parse the screen: the live input box (its rule and its input rows), or why there is none.
--- - The prompt row: the last row that starts with `›`. None: the reason from the screen, in
---   this order: a row of the permission request (see is_permission), `Trust this workspace?`
---   (the folder trust) or `• Initializing...` (Kiro starting up), an empty screen (starting
---   up too), else no box.
--- - The start-up placeholder (`›  Initializing`) in the prompt row: Kiro is starting.
--- - The box: right above the prompt row, blank rows, then the folder rows (not blank), then its
---   rule (M.RULE only), whose next row is the status row (no indent, ` · ` in it). None: the
---   reason from the screen, as when there is no prompt row (text typed during the start-up's
---   first frame, which has no status row: Kiro is starting).
--- - `• Initializing...` right above the box's rule: Kiro is starting (text typed during the
---   start-up hides the placeholder).
--- - The input: the prompt row, and the rows below it indented by two spaces (blank rows
---   between them too).
--- - Below the input: nothing, the hint after a Ctrl+C or the slash menu (the box is live); a
---   picker's `esc to close`, or anything else, is not (fail closed).
---@param lines string[]
---@return duet.kiro.Screen
function M.parse(lines)
  local prompt
  for i = #lines, 1, -1 do
    if vim.startswith(lines[i], M.PROMPT) then
      prompt = i
      break
    end
  end
  if not prompt then
    return { reason = no_box_reason(lines) }
  elseif vim.startswith(lines[prompt], M.STARTING) then
    return { reason = STARTING }
  end
  local rule = prompt - 1
  while rule >= 1 and blank(lines[rule]) do
    rule = rule - 1
  end
  while rule >= 1 and not blank(lines[rule]) and not is_rule(lines[rule]) do
    rule = rule - 1
  end
  if rule < 1 or not is_rule(lines[rule]) or rule + 1 >= prompt or not is_status(lines[rule + 1]) then
    return { reason = no_box_reason(lines) }
  elseif initializing(lines, rule) then
    return { reason = STARTING }
  end
  local last = prompt
  local k = prompt + 1
  while k <= #lines do
    if vim.startswith(lines[k], "  ") and not blank(lines[k]) then
      last = k
    elseif not blank(lines[k]) then
      break
    end
    k = k + 1
  end
  local below = {}
  for i = last + 1, #lines do
    if not blank(lines[i]) then
      below[#below + 1] = vim.trim(lines[i])
    end
  end
  local reason = below_reason(below)
  if reason then
    return { reason = reason }
  end
  return { rule = rule, first = prompt, last = last }
end

---Whether the prompt row `row` shows a placeholder (the box is empty): idle, working or
---starting up.
---@param row string
---@return boolean
local function placeholder(row)
  return vim.startswith(row, M.IDLE) or vim.startswith(row, M.WORKING) or vim.startswith(row, M.STARTING)
end

---The input rows as shown, without the margin: `›` and a space on the first row, two spaces on
---the others; trailing spaces removed, joined with "\n". A placeholder (all its rows) is the
---empty input "": the working one's seconds tick, which duet.send.box would take for the paste.
---@param lines string[]
---@param parsed duet.kiro.Screen with a box
---@return string
function M.input(lines, parsed)
  local first = assert(parsed.first, NOT_PARSED)
  if placeholder(lines[first]) then
    return ""
  end
  local rows = {}
  for k = first, assert(parsed.last, NOT_PARSED) do
    local line = lines[k]
    if k == first then
      line = line:sub(#M.PROMPT + 1):gsub("^ ", "")
    else
      line = line:gsub("^  ", "")
    end
    rows[#rows + 1] = (line:gsub("%s+$", ""))
  end
  return table.concat(rows, "\n")
end

---The rows of the turn on screen: above the box's rule, up to the transcript's last rule (the
---one above the last prompt), or the top of the screen.
---@param lines string[]
---@param rule integer the box's rule
---@return integer from
---@return integer to
local function turn_rows(lines, rule)
  local from = rule - 1
  while from >= 1 and not is_rule(lines[from]) do
    from = from - 1
  end
  return from + 1, rule - 1
end

---Whether the turn on screen shows work: `Thinking... (esc to cancel)`, or a running tool (a
---row that starts with `◦ ` and a `└ running` row after it).
---@param lines string[]
---@param rule integer the box's rule
---@return boolean
local function running(lines, rule)
  local from, to = turn_rows(lines, rule)
  local tool = false
  for i = from, to do
    local line = lines[i]
    if line:find("Thinking... (esc to cancel)", 1, true) then
      return true
    elseif vim.startswith(line, M.TOOL .. " ") then
      tool = true
    elseif tool and vim.startswith(vim.trim(line), M.CORNER .. " running") then
      return true
    end
  end
  return false
end

---Whether the last row above the box's rule (blank rows and `• Cancelled …` notices skipped)
---is a turn's end: `▸ Time: …` or `▸ Credits: … | Time: …`.
---@param lines string[]
---@param rule integer the box's rule
---@return boolean
local function turn_ended(lines, rule)
  for i = rule - 1, 1, -1 do
    local line = lines[i]
    if not blank(line) and not vim.startswith(line, "\226\128\162 Cancelled") then -- `• Cancelled`
      local summary = line:match("^\226\150\184 (.*)$") -- `▸ `
      if not summary then
        return false
      end
      local credits = vim.startswith(summary, "Credits: ") and summary:find(" | Time: ", 1, true) ~= nil
      return credits or vim.startswith(summary, "Time: ")
    end
  end
  return false
end

---Whether the screen shows a turn running, for a parsed screen with a box (see M.parse), in
---this order, the prompt row first (rows of the turn above it may be stale or quoted):
--- - true: the prompt row's `Kiro is working`;
--- - false: the idle placeholder;
--- - false: typed text after a turn's end (the last row above the box, past `• Cancelled …`
---   notices, is `▸ Time: …` or `▸ Credits: … | Time: …`);
--- - true: typed text, and the turn above the box shows work (see running: `Thinking...`, a
---   running tool);
--- - nil (can't tell): typed text and none of these, as while a reply streams behind it.
---@param lines string[]
---@param parsed duet.kiro.Screen with a box
---@return boolean|nil busy nil: can't tell
function M.busy(lines, parsed)
  local rule = assert(parsed.rule, NOT_PARSED)
  local row = lines[assert(parsed.first, NOT_PARSED)]
  if vim.startswith(row, M.WORKING) then
    return true
  elseif vim.startswith(row, M.IDLE) or turn_ended(lines, rule) then
    return false
  elseif running(lines, rule) then
    return true
  end
  return nil
end

return M
