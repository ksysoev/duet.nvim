---@brief Claude Code's screen, read in two pure stages.
--- First each line is classified into a kind on its own (M.classify), then the screen is
--- parsed from the kinds (M.parse): the live input box at the bottom of the screen, what is
--- below it, or the reason there is no live box (or a dialog drawn above it). No I/O and no
--- other duet modules, so the adapter tests and tests/captures/capture.lua can load it on
--- their own.

local M = {}

-- A no-break space (U+00A0): Claude Code puts one after the shell-mode `!`.
local NBSP = "\194\160"

-- The reason given when there is no live box starts with this.
local NO_BOX = "no input box on screen: "

---@alias duet.claude.Kind "blank"|"rule"|"prompt"|"choice"|"result"|"indented"|"other"

---One line of the screen, classified on its own (see M.classify).
---@class duet.claude.Line
---@field kind duet.claude.Kind
---@field indent integer leading spaces (ASCII " ") count
---@field width? integer rule: its width in characters, the lower end with a text label (see parse_rule)
---@field max_width? integer rule with a text label: the upper end of its width (see parse_rule)
---@field label? "up"|"down"|"text" rule: its scroll label, else "text" for a text label (see parse_rule)
---@field command? boolean prompt: it holds a slash command
---@field menu? boolean choice: the slash-command menu's selected entry

---The live input box (see M.parse). Indexes are 1-based in the screen's lines.
---@class duet.claude.Box
---@field top integer the top rule's index
---@field first integer the first row: the prompt line, or the first row shown when scrolled
---@field close? integer the closing rule's index; nil when the box is cut off at the bottom
---@field scrolled boolean the top rule is labelled ↑ (the prompt line is hidden above) or the closing rule ↓
---@field cut boolean no closing rule on screen

---The screen, parsed (see M.parse).
---@class duet.claude.Screen
---@field lines duet.claude.Line[] each line, classified
---@field box? duet.claude.Box nil if there is no live box, or a dialog is drawn above it
---@field below? { first: integer, last: integer } the rows below the closing rule (an empty range if none); nil when the box is cut off
---@field reason? string why there is no live box, or a dialog above it; set when box is nil

---Whether `s` is made only of "─" characters (at least one). (A Lua pattern can't repeat
---"─" because it is several bytes long.)
---@param s string
---@return boolean
local function only_dashes(s)
  local rest, n = s:gsub("─", "")
  return rest == "" and n > 0
end

-- Stands for a "─" while a rule is split into its runs of dashes and the labels between them.
local DASH = "\1"

local ARROWS = { ["↑"] = "up", ["↓"] = "down" }

---The scroll label `↑ N more` or `↓ N more`: "up" or "down", else nil.
---@param label string
---@return "up"|"down"|nil
local function scroll_of(label)
  local arrow = label:match("^(%S+) %d+ more$")
  return arrow and ARROWS[arrow]
end

---Parse a horizontal rule: a line made only of "─" (then optional spaces), or one with
---one or two labels between runs of "─", each with one space on either side. Claude Code
---draws these labels (tests/captures/claude/real-2.1.332-*label*.screen):
--- - a scroll label in the first place, `─── ↑ 38 more ───…` or `─── ↓ 38 more ───…`, when
---   the input has more lines than its box shows;
--- - a text label on the top rule: `History 1/1` after exactly three "─" while Up recalls
---   a prompt (`─── History 1/1 ───…`), or the session's name (`--name`, or the outer
---   session's name when Claude Code runs inside another one) last, before exactly one
---   "─": `…─── demo-session ─`, after a scroll label if there is one
---   (`─── ↑ 26 more ───…─── demo-session ─`). A name too long for the rule is cut with
---   `…` and loses the "─" before it: the line then starts with its space
---   (` a-very-long-n… ─`), or the name follows the scroll label after two spaces
---   (`─── ↑ 26 more  a-very-long-n… ─`).
---A label that starts with `↑` or `↓` but is not `↑ N more` / `↓ N more` is a text label.
---Anything else (a label elsewhere, such as a dialog's title `──── Title ────…`, two text
---labels, a text label with `↓`, which only a closing rule has) is not a rule.
---
---Returns the rule's width, as a range, and its label: nil for a plain rule, "up" for `↑`
---(lines hidden above), "down" for `↓` (lines hidden below), else "text". The width is 0
---if `line` is not a rule. "─", the arrows and the scroll labels count in characters, not
---display columns: with 'ambiwidth' "double", "─", "↑" and "↓" take two columns each, so
---a labelled rule would not match a plain rule as wide. Claude Code pads a rule with a
---text label by its own count of the label's cells, which takes a wide character (CJK) as
---two and an ambiguous one (`…`, Cyrillic) as one: the label counts in characters for the
---lower end and in display columns for the upper end, so Claude Code's count lies in the
---range with either 'ambiwidth'.
---@param line string
---@return integer width the lower end
---@return integer|nil max_width the upper end, for a rule with a text label
---@return "up"|"down"|"text"|nil label
local function parse_rule(line)
  local body = line:gsub("%s+$", "")
  if only_dashes(body) then
    local _, width = body:gsub("─", "")
    return width, nil, nil
  end
  -- A rule ends in a "─"; checking first keeps the split below linear on other lines.
  if body:find(DASH, 1, true) or not vim.endswith(body, "─") then
    return 0, nil, nil
  end
  local runs = body:gsub("─", DASH)
  local lead = #runs:match("^" .. DASH .. "*")
  local gaps = {}
  local rebuilt = runs:sub(1, lead)
  for gap, dashes in runs:sub(lead + 1):gmatch("([^" .. DASH .. "]+)(" .. DASH .. "+)") do
    gaps[#gaps + 1] = { gap = gap, after = #dashes }
    rebuilt = rebuilt .. gap .. dashes
  end
  if rebuilt ~= runs or #gaps == 0 or #gaps > 2 then
    return 0, nil, nil
  end
  local _, width = runs:gsub(DASH, "")
  local max_width = width
  local scroll, text
  for i, g in ipairs(gaps) do
    local label = g.gap:match("^ (%S.*) $")
    if not label or label:match("%s$") then
      return 0, nil, nil
    end
    local last = i == #gaps and g.after == 1
    local name -- the text label's text
    local arrow, rest = label:match("^(%S+ %d+ more)  (%S.*)$")
    if i == 1 and lead > 0 and scroll_of(label) then
      scroll = scroll_of(label)
    elseif i == 1 and lead > 0 and last and arrow and scroll_of(arrow) then
      scroll, name = scroll_of(arrow), rest
    elseif (i == 1 and lead == 3) or last then
      name = label
    else
      return 0, nil, nil
    end
    if name and text then
      return 0, nil, nil
    end
    text = text or name ~= nil
    local chars = vim.fn.strchars(g.gap)
    if name then
      -- Characters and display columns either way round: a combining mark is a character
      -- but takes no column.
      local n_chars, n_cells = vim.fn.strchars(name), vim.fn.strdisplaywidth(name)
      width = width + chars - n_chars + math.min(n_chars, n_cells)
      max_width = max_width + chars - n_chars + math.max(n_chars, n_cells)
    else
      width = width + chars
      max_width = max_width + chars
    end
  end
  if text and scroll == "down" then
    return 0, nil, nil
  end
  return width, text and max_width or nil, scroll or "text"
end

---Whether `line` is the first line of the input box: `❯` (or `!` in shell mode) in the
---first column. A `❯` before a number is a menu choice.
---@param line string
---@return boolean
local function is_prompt(line)
  if line:match("^❯") then
    return not line:match("^❯%s*%d+%.")
  end
  return line == "!" or line:match("^!%s") ~= nil or vim.startswith(line, "!" .. NBSP)
end

---Whether `line` has a `❯` with no letter or digit before it (`  ❯ 1. Yes`, `  │ ❯ Yes │`):
---where a dialog marks its selected choice, whatever border or symbol it draws first. A
---`❯` after a word, as in a status line (`  ~/dev ❯ main`), is not one.
---@param line string
---@return boolean
local function starts_with_marker(line)
  local before = line:match("^(.-)❯")
  return before ~= nil and not before:find("%w")
end

---Whether an input box's prompt line holds a slash command. In a Neovim terminal, Claude
---Code puts a no-break space after the `❯` of the live input box (a plain space in the
---transcript and the menu).
---@param line string
---@return boolean
local function holds_command(line)
  return vim.startswith(line, "❯ /") or vim.startswith(line, "❯" .. NBSP .. "/")
end

---Classify one line of the screen on its own. The first kind that matches wins:
--- - `blank`: only whitespace.
--- - `rule`: a horizontal rule, plain or labelled (see parse_rule), with its `width` and
---   `label`.
--- - `prompt`: the first line of an input box (see is_prompt), with `command` if it holds a
---   slash command (see holds_command).
--- - `choice`: a `❯` with no letter or digit before it (see starts_with_marker), as a
---   dialog's selected choice; `❯ 1. Yes` in the first column is one too. `menu` if it is
---   the selected entry of the slash-command menu (`  ❯ /clear   Start a new session…`,
---   indented by two spaces).
--- - `result`: a tool result (`  ⎿ …`).
--- - `indented`: indented by two spaces or more. Nothing inside the box but the prompt line
---   reaches the first columns, and the rows below the box are indented too (the footer
---   such as `  ⏵⏵ auto mode on`, notices, a status line, the slash-command menu,
---   right-aligned hints), so the line alone can't tell a row of the input from a footer
---   row: M.parse gives it its role by its place. A `❯` after other text here (`  a ❯ b`,
---   or a starship-style status line `  ~/dev ❯ main`) is not a choice.
--- - `other`: anything else. Newer content starts further left: output (`⏺ …`) and
---   spinners in the first column, dialog text and choices after one space.
---The order is safe: a prompt line starts in the first column, so it is never indented,
---and a rule starts with a "─", so it is neither.
---@param line string
---@return duet.claude.Line
function M.classify(line)
  local indent = #line:match("^ *")
  if line:match("^%s*$") then
    return { kind = "blank", indent = indent }
  end
  local width, max_width, label = parse_rule(line)
  if width > 0 then
    return { kind = "rule", indent = indent, width = width, max_width = max_width, label = label }
  end
  if is_prompt(line) then
    return { kind = "prompt", indent = indent, command = holds_command(line) }
  end
  if starts_with_marker(line) then
    return { kind = "choice", indent = indent, menu = line:match("^  ❯ /%S") ~= nil }
  end
  if line:match("^%s*⎿") then
    return { kind = "result", indent = indent }
  end
  if line:match("^  ") then
    return { kind = "indented", indent = indent }
  end
  return { kind = "other", indent = indent }
end

---@param detail string
---@param ... any
---@return string
local function no_box(detail, ...)
  return NO_BOX .. detail:format(...)
end

---Whether the line can be the first row of a box under a top rule labelled `↑ N more`: the
---prompt line has scrolled out of the box, so it is a row that continues the input, a blank
---row or one indented by two spaces (nothing inside the box but the prompt line reaches the
---first columns). A dialog's choice can't be told from a row of the input that starts with
---a `❯`, so it is not one.
---@param line duet.claude.Line
---@return boolean
local function continues_input(line)
  return line.kind == "blank" or line.kind == "indented" or (line.kind == "result" and line.indent >= 2)
end

---Why the row `k` below the closing rule of the box whose prompt line is `prompt` is not a
---footer row, or nil if it is one. Footer rows are blank or indented (see M.classify).
---Newer content starts further left: output (`⏺ …`) and spinners in the first column,
---dialog text and choices after one space, rules. A row that starts with a `❯` marks a
---dialog's choice, unless it is the selected entry of the slash-command menu below a box
---that holds a slash command. A tool result (`  ⎿ …`) is indented like the footer but only
---comes below newer output.
---@param line duet.claude.Line
---@param k integer
---@param prompt duet.claude.Line the box's first row
---@return string|nil reason
local function not_footer(line, k, prompt)
  if line.kind == "blank" or line.kind == "indented" then
    return nil
  elseif line.kind == "choice" then
    if line.menu and prompt.command then
      return nil
    end
    return no_box("choice row at line %d", k)
  elseif line.kind == "result" then
    return no_box("tool result at line %d below the box", k)
  end
  return no_box("line %d below the box is not a footer row", k)
end

---The choice row of a dialog drawn above the live box whose top rule is `top`, or nil if
---there is none. Claude Code draws some dialogs (Teach auto mode about your environment?,
---tests/captures/claude/real-2.1.332-teach-auto-mode-dialog.screen) between the output and
---a live box, so the box alone does not say the TUI takes input. Read from the top rule up,
---the dialog is a block of blank and indented rows (its text and choices start after one
---or two spaces) under a plain rule as wide as the box's (the dialog's top rule). A
---non-blank row in the first column (output `⏺ …`, a spinner, a prompt in the transcript)
---ends the block without a dialog: the rows below it are output, so a `❯` among them
---(`  ❯ npm test`) is not a choice. So does the top of the screen: output whose first row
---has scrolled off can't be told from a dialog whose rule has, and a send that waits for
---nothing would never go in. The slash-command menu's selected entry above a box that
---holds a slash command is not a dialog's choice (see not_footer).
---@param lines duet.claude.Line[]
---@param top integer the box's top rule
---@param prompt duet.claude.Line the box's first row
---@return integer|nil choice the index of the choice row nearest the box
local function dialog_above(lines, top, prompt)
  local choice
  for k = top - 1, 1, -1 do
    local line = lines[k]
    if line.kind == "rule" then
      local box = lines[top]
      local plain = line.label == nil and box.width <= line.width and line.width <= (box.max_width or box.width)
      return plain and choice or nil
    elseif line.kind ~= "blank" and line.indent == 0 then
      return nil
    elseif not choice and line.kind == "choice" and not (line.menu and prompt.command) then
      choice = k
    end
  end
  return nil
end

---Whether a closing rule `width` wide can close a box under the top rule `rule`: the width
---lies in the top rule's range (see parse_rule; a closing rule has no text label, so its
---width is exact).
---@param rule duet.claude.Line
---@param width integer
---@return boolean
local function fits(rule, width)
  return rule.width <= width and width <= (rule.max_width or rule.width)
end

---Find the live input box at the bottom of the screen, from the classified lines, read
---from the bottom up: its closing rule is the last rule on screen,
---with only footer rows below it (see not_footer), and its top rule is the nearest rule
---above with the same width (see fits), with the prompt line right below it. The lines between are
---the user's input, so a `❯` there (a pasted shell prompt) or a narrower rule (pasted
---box-drawing text or Claude Code output) is just text.
---An older box left above a dialog or newer output doesn't count: the dialog's rule or the
---output comes below its closing rule. Dialogs (folder trust, permission prompts) replace
---the input box, so a rule closing a dialog has no prompt line below its top rule.
---
---A box cut off at the bottom has no closing rule: its prompt line sits right below the
---last rule, and close is nil. It counts only if its later lines are blank or indented
---(the rest of a multi-line input is indented by two spaces), none starting with a `❯`, as
---such a row can't be told from a dialog's choice. A `❯` after other text (`  a ❯ b`) is
---the user's input.
---
---An input taller than the box scrolls: the top rule is then labelled `↑ N more` and the
---box's first row continues the input (see continues_input), not the prompt line, and the
---closing rule may be labelled `↓ N more` (see parse_rule). A labelled rule's width is its
---whole length in characters. An `↑` rule is only ever a top rule and a `↓` rule only a
---closing rule, so a box with them the other way round is not live. A scrolled box cut off
---at the bottom follows the rules above, with no row (the first included) starting with a
---`❯`.
---
---The top rule may also have a text label (`History 1/1`, the session's name; see
---parse_rule). It acts as a plain top rule (the prompt line right below it), or as an `↑`
---rule when it has both. A closing rule never has one, so a box whose last rule has a text
---label and no prompt line below it is not live (a dialog's choice there gives the choice
---row as the reason).
---
---A live box with a dialog above it (see dialog_above) is on screen, but not ready: the
---reason (`a dialog above the input box: choice row at line N`) does not start with the
---"no input box on screen" prefix.
---@param raw string[] the screen's lines
---@return duet.claude.Screen
function M.parse(raw)
  local lines = vim.tbl_map(M.classify, raw)
  local function fail(reason)
    return { lines = lines, reason = reason }
  end

  -- 1. The last rule on screen.
  local last
  for i = #lines, 1, -1 do
    if lines[i].kind == "rule" then
      last = i
      break
    end
  end
  if not last then
    return fail(no_box("no rule"))
  end

  -- 2. A top rule of a box cut off at the bottom, or a closing rule. Only a top rule is
  -- labelled ↑, so a last rule labelled ↑ tops a scrolled box cut off at the bottom; only a
  -- top rule has a text label, so a last one that is not over a prompt row closes nothing.
  local top, close
  local label = lines[last].label
  local next_row = lines[last + 1]
  if label == "up" or (label ~= "down" and next_row and next_row.kind == "prompt") then
    top = last
  elseif label == "text" and next_row and next_row.kind == "choice" then
    return fail(no_box("choice row at line %d", last + 1))
  elseif label == "text" then
    return fail(no_box("the labelled rule at line %d has no prompt row under it", last))
  else
    close = last
    for i = close - 1, 1, -1 do
      if lines[i].kind == "rule" and fits(lines[i], lines[close].width) then
        top = i
        break
      end
    end
    if not top then
      return fail(no_box("no rule as wide as the one at line %d above it", close))
    end
  end

  -- 3. The top rule and the box's first row.
  local up = lines[top].label == "up"
  local first = top + 1
  if lines[top].label == "down" then
    return fail(no_box("the top rule at line %d is labelled ↓", top))
  elseif close and first >= close then
    return fail(no_box("nothing between the rules at lines %d and %d", top, close))
  elseif first > #lines then
    return fail(no_box("nothing below the ↑ rule at line %d", top))
  end
  if lines[first].kind == "choice" then
    return fail(no_box("choice row at line %d", first))
  elseif up and not continues_input(lines[first]) then
    return fail(no_box("line %d under the ↑ rule is not a row of the input", first))
  elseif not up and lines[first].kind ~= "prompt" then
    -- Only a closing rule gets here: a last rule taken as a top rule has a prompt row under it.
    -- The rule as wide above it closes an older box (a dialog or output came below that box) or
    -- tops a broken one.
    return fail(
      no_box(
        "no rule above the one at line %d opens an input box (line %d under the rule at line %d is not a prompt row)",
        close,
        first,
        top
      )
    )
  end

  -- 4. A dialog drawn above the box: the box is live, but the dialog takes the keys.
  local choice = dialog_above(lines, top, lines[first])
  if choice then
    return fail(("a dialog above the input box: choice row at line %d"):format(choice))
  end

  -- 5. What is below: footer rows below a closing rule; in a box cut off at the bottom,
  -- rows of the input after the prompt line (all of them when scrolled, the first included).
  local box = { top = top, first = first, close = close, cut = close == nil }
  box.scrolled = up or (close ~= nil and lines[close].label == "down")
  if close then
    for k = close + 1, #lines do
      local reason = not_footer(lines[k], k, lines[first])
      if reason then
        return fail(reason)
      end
    end
    return { lines = lines, box = box, below = { first = close + 1, last = #lines } }
  end
  for k = up and first or first + 1, #lines do
    local kind = lines[k].kind
    if kind == "choice" then
      return fail(no_box("choice row at line %d", k))
    elseif kind ~= "blank" and kind ~= "indented" then
      return fail(no_box("line %d of a box cut off at the bottom is neither input nor footer", k))
    end
  end
  return { lines = lines, box = box }
end

---The input box's rows from its first row to the line above its closing rule (or the last
---line, if the box is cut off), with trailing spaces removed, joined with "\n".
---@param raw string[] the screen's lines
---@param box duet.claude.Box
---@return string
function M.box_text(raw, box)
  local rows = {}
  for i = box.first, (box.close or #raw + 1) - 1 do
    rows[#rows + 1] = (raw[i]:gsub("%s+$", ""))
  end
  return table.concat(rows, "\n")
end

-- The input box's placeholders besides `Try "…"` and `Message @<agent>…` (see is_placeholder),
-- from Claude Code 2.1.337's binary (`strings`: the function that picks the placeholder) and a
-- real screen (tests/captures/claude/real-2.1.337-queued-message.screen): while prompts are
-- queued during a turn, while Esc takes a just-sent prompt back, and a start screen's
-- suggestion.
M.PLACEHOLDERS = {
  "Press up to edit queued messages, Enter to send them now",
  "Press up to edit queued messages",
  "Taking your message back…",
  "Describe something to build, change, or fix",
}

-- A shorter start of a placeholder, even with a `…`, is typed text.
local CUT_MIN = 12

-- The most rows a placeholder wraps over (the longest, at the narrowest box).
local PLACEHOLDER_ROWS = 3

---Whether `text`, the box's text without its chrome (rows joined with a space: a placeholder
---may wrap), is Claude Code's placeholder: `Try "…"` (`Try "fix typecheck errors"`, or one
---Claude Code shortens itself, `Try "create a util logging.py that…"`, so it ends with `"` or
---`…`), `Message @<agent>…` (while the user writes to a teammate agent; 2.1.337's binary), or
---one of M.PLACEHOLDERS, whole or shortened with a `…` (its start, at least CUT_MIN bytes).
---Claude Code wraps a long text rather than cut it at the width: a start of a placeholder
---without a `…` is typed text. The screen has no colours: a typed text that looks like one
---reads as a placeholder too.
---@param text string
---@return boolean
local function is_placeholder(text)
  if text:match('^Try ".*"$') or text:match('^Try ".*…$') or text:match("^Message @%S.*…$") then
    return true
  end
  local start, cut = text:gsub("…$", "")
  for _, placeholder in ipairs(M.PLACEHOLDERS) do
    if text == placeholder or (cut > 0 and #start >= CUT_MIN and vim.startswith(placeholder, start)) then
      return true
    end
  end
  return false
end

---Whether `rows`, the box's rows without their chrome, show a placeholder (is_placeholder):
---one paragraph of at most PLACEHOLDER_ROWS rows from the first row on, then only blank rows.
---@param rows string[]
---@return boolean
local function shows_placeholder(rows)
  local filled = 0
  for i, row in ipairs(rows) do
    if row:find("%S") then
      if filled < i - 1 then
        return false -- a blank row before it: more than one paragraph
      end
      filled = i
    end
  end
  return filled >= 1 and filled <= PLACEHOLDER_ROWS and is_placeholder(table.concat(rows, " ", 1, filled))
end

---The text typed in the input box (duet.ScreenState's `input`): the rows of M.box_text
---without the box's chrome, the prompt row's `❯` and the space after it (a plain one or a
---no-break space), and the two-space indent of the other rows. Shell mode's `!` stays: the
---user typed it, and the text runs as a shell command. A placeholder from the prompt row on
---(see shows_placeholder: one paragraph of at most PLACEHOLDER_ROWS rows, then blank rows) is
---the empty input "".
---@param raw string[] the screen's lines
---@param box duet.claude.Box
---@return string
function M.typed_text(raw, box)
  local rows = vim.split(M.box_text(raw, box), "\n", { plain = true })
  local prompt = is_prompt(raw[box.first])
  for i, row in ipairs(rows) do
    if i == 1 and prompt then
      if vim.startswith(row, "❯" .. NBSP) then
        rows[i] = row:sub(#"❯" + #NBSP + 1)
      elseif vim.startswith(row, "❯") then
        rows[i] = (row:sub(#"❯" + 1):gsub("^ ", ""))
      end
    else
      rows[i] = (row:gsub("^  ", ""))
    end
  end
  if prompt and shows_placeholder(rows) then
    return ""
  end
  return table.concat(rows, "\n")
end

-- The glyphs a spinner row starts with (Claude Code cycles through them).
local SPINNER_GLYPHS = { "·", "✢", "✳", "✶", "✻", "✽", "*" }

-- The hint in the footer while the agent works.
local INTERRUPT_HINT = "esc to interrupt"

---Whether `line` is a spinner row: a spinner glyph in the first column, one space, then text
---with a word that ends in `…` before any ` (` (`✳ Nucleating… (1s · ↓ 36 tokens · thinking)`,
---`· Wrangling…`, `✶ Fixing the tests… (3s)`). A finished turn's row (`✻ Churned for 4s · done
---8:50 PM`, `✻ Brewed for 1s`) has no `…` there.
---@param line string
---@return boolean
local function is_spinner(line)
  for _, glyph in ipairs(SPINNER_GLYPHS) do
    if vim.startswith(line, glyph .. " ") then
      local text = line:sub(#glyph + 2)
      local head = text:match("^(.-) %(") or text
      for word in head:gmatch("%S+") do
        if vim.endswith(word, "…") then
          return true
        end
      end
      return false
    end
  end
  return false
end

---Whether a row is an entry of a list drawn where the footer's hint would be, in that list's
---layout: an indent of two or more spaces, the selected entry's `❯ ` marker (optional), then
---either a slash command (`/name`, no other `/` in it, an optional ` (alias)`) followed by two
---or more spaces and its description (the slash-command menu: `  ❯ /clear      Start a new
---session`, `    /usage (cost)   Show…`), or `@ ` and a file (the file picker: `  @ a.lua`).
---Any other row is not one, such as a status line that starts with a path (`/Users/me/proj ❯
---main`).
---@param raw string the row
---@return boolean
local function is_list_entry(raw)
  local entry = raw:match("^  +❯ (.*)$") or raw:match("^  +(%S.*)$")
  if not entry then
    return false
  end
  if entry:match("^@ %S") then
    return true
  end
  return entry:match("^/[^%s/]+  +%S") ~= nil or entry:match("^/[^%s/]+ %([^)]*%)  +%S") ~= nil
end

---Whether the screen shows Claude Code working, for a parsed screen with a live box (see
---M.parse): its footer (the rows below the closing rule, joined with one space between them,
---so a hint wrapped onto the next row counts) says `esc to interrupt`, or a spinner row (see
---is_spinner) is the nearest row above the box that is not blank, indented or a tool result (a
---tip such as `  ⎿  Tip: …` can come between the spinner and the box). Claude Code 2.1.337
---draws the hint in the footer while it works, in every permission mode, but not always the
---spinner (none while a reply streams), and drops both once the turn ends or the user
---interrupts it (tests/captures/claude/real-2.1.337-*.screen). False only when footer rows are
---on screen and none shows the hint; with no spinner it can't tell (nil) when no footer row is
---on screen (a box cut off at the bottom, or a closing rule on the last row) or when the
---slash-command menu or the file picker is open where the hint or the spinner would be (below
---the box, see is_list_entry; the menu's selected entry above it, as 2.1.332 draws it), or
---when a footer row ends in `…` (Claude Code cut it to the terminal's width, perhaps through
---the hint: `· esc to i…`).
---@param raw string[] the screen's lines
---@param parsed duet.claude.Screen M.parse(raw), with a box
---@return boolean|nil busy nil: can't tell
function M.busy(raw, parsed)
  local box = parsed.box
  if not box then
    return false
  end
  local listed = false
  local cut = false
  local footer_rows = 0
  if parsed.below then
    local rows = {}
    for k = parsed.below.first, parsed.below.last do
      rows[#rows + 1] = vim.trim(raw[k])
      if parsed.lines[k].kind ~= "blank" then
        footer_rows = footer_rows + 1
      end
      listed = listed or is_list_entry(raw[k])
      cut = cut or vim.endswith(rows[#rows], "…")
    end
    local footer = table.concat(rows, " "):gsub("%s+", " ")
    if footer:find(INTERRUPT_HINT, 1, true) then
      return true
    end
  end
  for k = box.top - 1, 1, -1 do
    local line = parsed.lines[k]
    if line.kind ~= "blank" and line.kind ~= "indented" and line.kind ~= "result" then
      if line.kind == "other" and is_spinner(raw[k]) then
        return true
      end
      -- Above the box only the menu's selected entry counts: an indented row of output may
      -- start with a `/` (a path) or an `@`.
      listed = listed or (line.kind == "choice" and line.menu == true and is_list_entry(raw[k]))
      break
    end
  end
  if footer_rows == 0 or listed or cut then
    return nil
  end
  return false
end

return M
