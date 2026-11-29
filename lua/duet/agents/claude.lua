---@brief Claude Code adapter.
--- Maps a duet.LaunchSpec to Claude Code's command line. Verified against Claude Code
--- 2.1.330 and https://code.claude.com/docs/en/cli-reference, …/mcp, …/hooks, …/settings:
--- - MCP server: `--mcp-config <file>` with `{ mcpServers = { <name> = { type = "stdio", … } } }`.
---   The flag takes several values, so duet's flags come after the user's `args`.
--- - Hooks: `--settings <file>`. Its hooks merge with the user's own hooks.
---   A hook `timeout` is in seconds.
--- - System prompt: `--append-system-prompt <text>`.
--- - Tool timeout: `MCP_TOOL_TIMEOUT` in milliseconds.
--- - File references: `@path` (relative or absolute) includes the file in the prompt
---   (https://code.claude.com/docs/en/common-workflows). The docs give no form for a line
---   range, so the lines are named in words after the reference, and no way to quote a
---   path, so a path with whitespace is written without the `@`.
--- - Slash commands: typing `/` opens a menu below the input box, and <Enter> runs its
---   highlighted entry, which is the typed command when the full name is typed (a prefix
---   such as `/co` runs the first match, `/copy`). Arguments after a space close the menu.

local M = {}

M.name = "claude"
M.cmd = { "claude" }
M.capabilities = { mcp = true, plan_hook = true, system_prompt = true }

-- Claude's default hook timeout is 600 s; a plan review can take longer.
M.DEFAULT_HOOK_TIMEOUT_S = 3600

---Quote a word for a POSIX shell. Claude runs a hook `command` string with `sh -c`.
---@param word string
---@return string
local function shell_quote(word)
  if word:match("^[%w%%%+,%-%./:=@_]+$") then
    return word
  end
  return "'" .. word:gsub("'", [['\'']]) .. "'"
end

---@param argv string[]
---@return string
local function shell_join(argv)
  return table.concat(vim.tbl_map(shell_quote, argv), " ")
end

---A JSON object, even when empty (an empty Lua table encodes as `[]`).
---@param t table<string, string>|nil
---@return table
local function object(t)
  if t == nil or next(t) == nil then
    return vim.empty_dict()
  end
  return t
end

---@param mcp { name: string, command: string[], env: table<string, string> }
---@return string
local function mcp_config(mcp)
  return vim.json.encode({
    mcpServers = {
      [mcp.name] = {
        type = "stdio",
        command = mcp.command[1],
        args = vim.list_slice(mcp.command, 2),
        env = object(mcp.env),
      },
    },
  })
end

---@param hook duet.HookSpec
---@return string
local function settings(hook)
  return vim.json.encode({
    hooks = {
      PreToolUse = {
        {
          matcher = "ExitPlanMode",
          hooks = {
            {
              type = "command",
              command = shell_join(hook.command),
              timeout = hook.timeout_s or M.DEFAULT_HOOK_TIMEOUT_S,
            },
          },
        },
      },
    },
  })
end

---Build the command line, environment and files for a session. Pure: no I/O.
---@param spec duet.LaunchSpec
---@return duet.LaunchPlan
function M:launch(spec)
  vim.validate("spec", spec, "table")
  vim.validate("spec.run_dir", spec.run_dir, "string")
  local argv = vim.list_extend(vim.deepcopy(self.cmd), vim.deepcopy(self.args or {}))
  local env = {}
  local files = {}

  local function add_file(name, content)
    local path = vim.fs.joinpath(spec.run_dir, name)
    files[#files + 1] = { path = path, content = content }
    return path
  end

  if spec.mcp then
    vim.list_extend(argv, { "--mcp-config", add_file("mcp.json", mcp_config(spec.mcp)) })
  end
  local plan_review = spec.hooks and spec.hooks.plan_review
  if plan_review then
    vim.list_extend(argv, { "--settings", add_file("settings.json", settings(plan_review)) })
  end
  if spec.system_prompt then
    vim.list_extend(argv, { "--append-system-prompt", spec.system_prompt })
  end
  if spec.tool_timeout_ms then
    env.MCP_TOOL_TIMEOUT = tostring(spec.tool_timeout_ms)
  end

  return {
    argv = argv,
    env = vim.tbl_extend("force", env, self.env or {}),
    files = files,
  }
end

---Refer to a file in a prompt: `@path`, `@path (line 10)` or `@path (lines 10-20)`. A path
---with whitespace gets no `@`: the mention would end at the first space and name a file
---that doesn't exist, while a plain path still tells Claude which file to read.
---@param path string relative to the session root
---@param range? integer[] `{ start_line, end_line }`
---@return string
function M:format_ref(path, range)
  local ref = path:find("%s") and path or ("@" .. path)
  if not range then
    return ref
  end
  if range[1] == range[2] then
    return ("%s (line %d)"):format(ref, range[1])
  end
  return ("%s (lines %d-%d)"):format(ref, range[1], range[2])
end

---Whether `s` is made only of "─" characters (at least one). (A Lua pattern can't repeat
---"─" because it is several bytes long.)
---@param s string
---@return boolean
local function only_dashes(s)
  local rest, n = s:gsub("─", "")
  return rest == "" and n > 0
end

---Parse a horizontal rule: a line made only of "─" (then optional spaces), or one with a
---scroll label in it, `─── ↑ 38 more ───…` or `─── ↓ 38 more ───…`, which Claude Code
---draws when the input has more lines than its box shows. Returns the rule's width in
---characters (the number of "─" for a plain rule) and its label: nil for a plain rule, "up"
---for `↑` (lines hidden above) or "down" for `↓` (lines hidden below). The width is 0
---if `line` is not a rule, which includes a malformed label. Characters, not display
---columns: with 'ambiwidth' "double", "─", "↑" and "↓" take two columns each, so the
---display width of a labelled rule would not match that of a plain rule as wide.
---@param line string
---@return integer width
---@return "up"|"down"|nil label
local function parse_rule(line)
  local body = line:gsub("%s+$", "")
  if only_dashes(body) then
    local _, width = body:gsub("─", "")
    return width, nil
  end
  local left, arrow, right = body:match("^(%S+) (%S+) %d+ more (%S+)$")
  if not left or not only_dashes(left) or not only_dashes(right) then
    return 0, nil
  end
  local label = ({ ["↑"] = "up", ["↓"] = "down" })[arrow]
  if not label then
    return 0, nil
  end
  return vim.fn.strchars(body), label
end

---Whether `line` is a horizontal rule, plain or labelled (see parse_rule).
---@param line string
---@return boolean
local function is_rule(line)
  return (parse_rule(line)) > 0
end

-- A no-break space (U+00A0): Claude Code puts one after the shell-mode `!`.
local NBSP = "\194\160"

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

---Whether `line` can continue the input inside the box: a blank row, or one indented by two
---spaces (nothing inside the box but the prompt line reaches the first columns). The
---first row under a top rule labelled `↑ N more` is one, as the prompt line has scrolled
---out of the box.
---@param line string
---@return boolean
local function is_continuation(line)
  return line:match("^%s*$") ~= nil or line:match("^  ") ~= nil
end

---Whether `line` can be a row below the live input box: a blank line, or a row indented
---by two spaces or more (the footer such as `  ⏵⏵ auto mode on`, notices, a status line,
---the slash-command menu, right-aligned hints). Newer content starts further left: output
---(`⏺ …`) and spinners in the first column, dialog text and choices after one space, rules.
---A tool result (`  ⎿ …`) is indented like the footer but only comes below newer output.
---@param line string
---@return boolean
local function is_footer_row(line)
  if line:match("^%s*$") then
    return true
  end
  return line:match("^  ") ~= nil and not line:match("^%s*⎿")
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

---Whether only footer rows (see is_footer_row) follow the closing rule at `close` of the
---input box whose prompt line is `prompt`. A row that starts with a `❯` (see
---starts_with_marker) marks a dialog's choice, unless it is the selected entry of the
---slash-command menu (`  ❯ /clear   Start a new session…`, indented by two spaces) below a
---box that holds a slash command. A `❯` after other text, such as a starship-style status
---line (`  ~/dev ❯ main`), is not a choice.
---@param lines string[]
---@param prompt string the box's prompt line
---@param close integer
---@return boolean
local function only_footer_below(lines, prompt, close)
  for k = close + 1, #lines do
    local line = lines[k]
    if not is_footer_row(line) then
      return false
    elseif starts_with_marker(line) and not (line:match("^  ❯ /%S") and holds_command(prompt)) then
      return false
    end
  end
  return true
end

---The live input box at the bottom of the screen: the index of its first row (its prompt
---line, see is_prompt) and of its closing rule. The box is found from the bottom: its
---closing rule is the last rule on screen, with only footer rows below it (see
---only_footer_below), and its top rule is the nearest rule above with the same width,
---with the prompt line right below it. The lines between are the user's input, so a `❯`
---there (a pasted shell prompt) or a narrower rule (pasted box-drawing text or Claude Code
---output) is just text.
---An older box left above a dialog or newer output doesn't count: the dialog's rule or the
---output comes below its closing rule. Dialogs (folder trust, permission prompts) replace
---the input box, so a rule closing a dialog has no prompt line below its top rule.
---
---A box cut off at the bottom has no closing rule: its prompt line sits right below the
---last rule, and closing is nil. It counts only if its later lines are footer rows (the
---rest of a multi-line input is indented by two spaces) that don't start with a `❯` (see
---starts_with_marker), as such a row can't be told from a dialog's choice. A `❯` after
---other text (`  a ❯ b`) is the user's input.
---
---An input taller than the box scrolls: the top rule is then labelled `↑ N more` and the
---box's first row is a continuation row (see is_continuation), not the prompt line, and
---the closing rule may be labelled `↓ N more` (see parse_rule). A labelled rule's width is
---its whole length in characters. An `↑` rule is only ever a top rule and a `↓` rule only a
---closing rule, so a box with them the other way round is not live. A scrolled box cut off
---at the bottom follows the rules above, with no row (the first included) starting with a
---`❯`. nil if there is no live box.
---@param lines string[]
---@return integer|nil first
---@return integer|nil closing
local function live_box(lines)
  local close
  for i = #lines, 1, -1 do
    if is_rule(lines[i]) then
      close = i
      break
    end
  end
  if not close then
    return nil
  end
  local width, label = parse_rule(lines[close])
  local next_row = lines[close + 1]
  if label == "up" then
    -- Only a top rule is labelled ↑, so this is a scrolled box cut off at the bottom.
    if not next_row or not is_continuation(next_row) then
      return nil
    end
    for k = close + 1, #lines do
      if not is_footer_row(lines[k]) or starts_with_marker(lines[k]) then
        return nil
      end
    end
    return close + 1, nil
  end
  if label == nil and next_row and is_prompt(next_row) then
    for k = close + 2, #lines do
      if not is_footer_row(lines[k]) or starts_with_marker(lines[k]) then
        return nil
      end
    end
    return close + 1, nil
  end
  for i = close - 1, 1, -1 do
    local top_width, top_label = parse_rule(lines[i])
    if top_width == width then
      local first = i + 1
      if top_label == "down" or first >= close then
        return nil
      end
      local starts
      if top_label == "up" then
        -- A dialog's choice can't be told from a row of the input that starts with a `❯`.
        starts = is_continuation(lines[first]) and not starts_with_marker(lines[first])
      else
        starts = is_prompt(lines[first])
      end
      if starts and only_footer_below(lines, lines[first], close) then
        return first, close
      end
      return nil
    end
  end
  return nil
end

---The input box's rows from `first` to the line above its closing rule `close` (or the
---last line, if the box is cut off), with trailing spaces removed (see M:read_input).
---@param lines string[]
---@param first integer
---@param close integer|nil
---@return string
local function box_text(lines, first, close)
  local rows = {}
  for i = first, (close or #lines + 1) - 1 do
    rows[#rows + 1] = (lines[i]:gsub("%s+$", ""))
  end
  return table.concat(rows, "\n")
end

---Whether the TUI shows its input prompt, not a dialog (see live_box). The core reads the
---screen with M:read_screen; this stays for callers of the deprecated method.
---@param lines string[] terminal buffer lines
---@return boolean
function M:is_ready(lines)
  return live_box(lines) ~= nil
end

---The input box's lines as shown, from its first row to the line above its closing rule
---(or the last line, if the box is cut off), with trailing spaces removed: the typed text,
---a placeholder such as `❯ Try "…"`, or a summary such as `[Pasted text #1 +20 lines]`.
---When the input is taller than the box and scrolls (see live_box), these are the rows
---shown, from the first one under the top rule. A paste that only changes the counts of
---hidden lines in the labels then reads as no change, so send waits out its grace time
---(SUBMIT_GRACE_MS in duet.send) before it presses Enter.
---nil if no input box is on screen (see live_box).
---@param lines string[] terminal buffer lines
---@return string|nil
function M:read_input(lines)
  local first, close = live_box(lines)
  if not first then
    return nil
  end
  return box_text(lines, first, close)
end

---The TUI's state on its screen, in one read: ready while its input box is live (see
---live_box), with the box's text as M:read_input reads it; not ready while it starts up or
---shows a dialog.
---@param lines string[] the terminal's screen
---@return duet.ScreenState
function M:read_screen(lines)
  local first, close = live_box(lines)
  if not first then
    return { ready = false, reason = "no input box on screen (starting up, or a dialog is open)" }
  end
  return { ready = true, input = box_text(lines, first, close) }
end

---Report the CLI version. Runs the whole `cmd` (so wrappers such as `npx …` or
---`env FOO=1 claude` report the agent's version, not the wrapper's) plus `--version`,
---with a short timeout. The user's `args` are left out: they don't affect the version.
function M:health()
  local argv = vim.list_extend(vim.deepcopy(self.cmd), { "--version" })
  local label = shell_join(argv)
  local ok, result = pcall(function()
    return vim.system(argv, { text = true }):wait(3000)
  end)
  if not ok then
    vim.health.warn(("%s failed: %s"):format(label, tostring(result)))
  elseif result.code ~= 0 then
    local detail = vim.trim(result.stderr or "")
    vim.health.warn(("%s exited with %d%s"):format(label, result.code, detail ~= "" and (": " .. detail) or ""))
  else
    vim.health.ok("claude version: " .. vim.trim(result.stdout or ""))
  end
end

return M
