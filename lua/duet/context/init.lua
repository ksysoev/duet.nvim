---@brief Editor context for prompts: a provider registry and a template renderer.
--- A provider turns a captured context (buffer, window, cursor, range) into text for the
--- agent plus structured data, so the same providers serve `{name}` placeholders in sent
--- text and the `get_context` tool. Built-in providers load lazily from
--- `duet.context.providers.*` the first time they are used. See |duet-context|.

local M = {}

-- Most items a list provider (diagnostics, quickfix, buffers) includes; the rest are
-- counted in a "… and N more" line.
M.MAX_ITEMS = 200

---@class duet.Range
---@field start_line integer 1-based, inclusive
---@field end_line integer 1-based, inclusive
---@field mode "line"|"char"|"block"
---@field start_col? integer 1-based byte column on `start_line` ("char" and "block" only)
---@field end_col? integer 1-based byte column on `end_line`, inclusive ("char" and "block" only)
---@field to_end? boolean a block made with `$`: every line runs to its end ("block" only)

---@class duet.Context
---@field buf integer buffer the context is about
---@field win integer window showing `buf`, unless `hidden`
---@field cursor integer[] `{ line, col }` in `win` when captured: 1-based line, 0-based byte column
---@field hidden? boolean `buf` is hidden under the document shown in `win` (see duet.EditorState):
---`win` does not show it, and `cursor` is the one it had there
---@field cwd string root that paths are made relative to
---@field agent? duet.Agent adapter whose `format_ref` formats file references
---@field range? duet.Range lines (or region) the command was given

---@class duet.ContextResult
---@field text string rendering for the agent
---@field data table JSON-encodable structured form
---@field block? boolean multi-line text that goes on lines of its own
---@field detail? string a fuller rendering for `get_context` (and typed placeholders), on lines
--- of its own, in place of `text`; sent text uses `text`

---A provider returns nil when it has nothing to add, and may say why as a second value
---(e.g. "no function at the cursor"): duet shows it when nothing is sent.
---@alias duet.ContextProvider fun(ctx: duet.Context): duet.ContextResult|nil, string|nil

---@class duet.RenderInfo
---@field used string[] registered placeholders in the template, in order of first use
---@field empty string[] those of them that rendered empty (failed ones included)
---@field errors table<string, string> why a provider failed, by name, e.g. "{mine} failed: …"
---@field why table<string, string> why a provider had nothing to add, by name, when it said

---@class duet.EditorState
---@field buf integer buffer the context is about
---@field win integer window showing `buf`
---@field cursor integer[] `{ line, col }` in `win`: 1-based line, 0-based byte column
---@field range? duet.Range lines (or region) the command was given
---@field hidden? boolean `buf` is hidden under the document shown in `win` (|duet.show()|): no
---window shows it, and `cursor` is the one it had

---@class duet.Target
---@field agent? duet.Agent adapter of the session the text goes to (nil: no adapter for its name)
---@field cwd string root of that session, or the root a session started for the send would get

---@class duet.EditorOpts
---@field range? integer number of range items given to the command (0, 1 or 2)
---@field line1? integer first line of the range
---@field line2? integer last line of the range

---@class duet.CaptureOpts: duet.EditorOpts
---@field agent? string|duet.Agent agent whose references to use: a name, or an adapter as
---agents.get() returns it (default: the current session's)
---@field root? string root that paths are made relative to (default: the target session's)

---Built-in providers: name → module. Each module returns a table of providers by name.
---@type table<string, string>
local builtin = {
  file = "duet.context.providers.file",
  this = "duet.context.providers.file",
  selection = "duet.context.providers.selection",
  ["function"] = "duet.context.providers.treesitter",
  class = "duet.context.providers.treesitter",
  diff = "duet.context.providers.diff",
  visible = "duet.context.providers.visible",
  diagnostics = "duet.context.providers.diagnostics",
  diagnostics_all = "duet.context.providers.diagnostics",
  quickfix = "duet.context.providers.quickfix",
  buffers = "duet.context.providers.buffers",
}

---Why a built-in module failed to load, by module: a second require() of it only says
---"loop or previous error loading module".
---@type table<string, string>
local load_errors = {}

---Registered providers. `false` hides a built-in one.
---@type table<string, duet.ContextProvider|false>
local registry = {}

local function valid_name(name)
  return type(name) == "string" and name:match("^[%w_]+$") ~= nil
end

---Register a provider for `{name}`, replacing any provider with that name (built-ins
---included). Throws on a bad name or a non-function: that is a programmer error.
---@param name string letters, digits and `_`
---@param fn duet.ContextProvider returns nil when it has nothing to add, and may say why
function M.register(name, fn)
  vim.validate("name", name, valid_name, "name of letters, digits and _")
  vim.validate("fn", fn, "function")
  registry[name] = fn
end

---Remove a provider. Removing one that replaced a built-in brings the built-in back;
---removing a built-in itself hides it, and `{name}` is then left as typed.
---@param name string
function M.unregister(name)
  if builtin[name] and not registry[name] then
    -- The built-in itself: hide it.
    registry[name] = false
  else
    -- A provider of yours; a built-in it replaced comes back.
    registry[name] = nil
  end
end

---Names of the available providers, sorted.
---@return string[]
function M.names()
  local set = {}
  for name in pairs(builtin) do
    set[name] = true
  end
  for name, fn in pairs(registry) do
    set[name] = fn ~= false or nil
  end
  local names = vim.tbl_keys(set)
  table.sort(names)
  return names
end

---The provider for `name`, loading a built-in on first use.
---@param name string
---@return duet.ContextProvider|nil
---@return string|nil err
local function provider(name)
  local fn = registry[name]
  if fn ~= nil then
    return fn or nil
  end
  local module = builtin[name]
  if not module then
    return nil
  end
  if load_errors[module] then
    return nil, ("context: {%s} failed to load: %s"):format(name, load_errors[module])
  end
  local ok, providers = pcall(require, module)
  if not ok then
    load_errors[module] = tostring(providers)
    return nil, ("context: {%s} failed to load: %s"):format(name, providers)
  end
  return providers[name]
end

-- Capturing ------------------------------------------------------------------

local is_code_window = require("duet.util").is_code_window
local code_window = require("duet.util").code_window

-- Visual and Select modes (mode() values), and the kind of selection each makes.
local VISUAL_MODES = { v = "char", V = "line", ["\22"] = "block", s = "char", S = "line", ["\19"] = "block" }

---A position `{ line, col }` (1-based) from getpos(), with the column moved back onto the
---line: in visual mode the cursor can sit just past the last character (`v$`).
---@param buf integer
---@param pos integer[] getpos() result
---@return integer[]
local function on_line(buf, pos)
  local line = vim.api.nvim_buf_get_lines(buf, pos[2] - 1, pos[2], false)[1] or ""
  return { pos[2], math.max(1, math.min(pos[3], #line)) }
end

---A range from the two ends of a selection, in either order. Each end keeps its own
---column: a block's corners are given to getregion() as they are, which turns them into
---screen columns itself (byte columns differ between lines with tabs or multibyte text).
---@param a integer[] `{ line, col }`
---@param b integer[] `{ line, col }`
---@param mode "line"|"char"|"block"
---@return duet.Range
local function region(a, b, mode)
  if a[1] > b[1] or (a[1] == b[1] and a[2] > b[2]) then
    a, b = b, a
  end
  local range = { start_line = a[1], end_line = b[1], mode = mode }
  if mode ~= "line" then
    range.start_col, range.end_col = a[2], b[2]
  end
  return range
end

---The range for the command. An Ex range (`:'<,'>`, `:3,5`) is whole lines, as for any
---Ex command: Vim can't tell a typed range from one made by a selection, so a selection's
---columns would be a guess. Without one, a call from visual mode (a `<Cmd>` mapping, Lua)
---uses the live selection, columns included.
---@param buf integer
---@param opts duet.EditorOpts|duet.CommandOpts
---@param mode string mode() when the call came
---@return duet.Range|nil
local function command_range(buf, opts, mode)
  if (opts.range or 0) > 0 and opts.line1 and opts.line2 then
    return { start_line = math.min(opts.line1, opts.line2), end_line = math.max(opts.line1, opts.line2), mode = "line" }
  end
  local vmode = VISUAL_MODES[mode]
  if not vmode then
    return nil
  end
  local range = region(on_line(buf, vim.fn.getpos("v")), on_line(buf, vim.fn.getpos(".")), vmode)
  -- After `$`, the column the cursor wants is v:maxcol: a block then takes each line to its
  -- end, which getregion() can't express.
  if vmode == "block" and vim.fn.getcurpos()[5] == vim.v.maxcol then
    range.to_end = true
  end
  return range
end

---Capture the editor state for a command or API call: the buffer, window, cursor and
---range, as they are now. Call it before anything changes windows (showing the agent,
---opening a picker). From the agent's terminal (or another non-code buffer) it captures
---the code window instead, and ignores the range, which was about the terminal; with no
---code window in the tab, it captures the file a document hides when the document took the
---tab's code window (util.hidden_code(): `hidden`, its saved cursor, no range) and the call
---comes from outside the document's window, else the current window without a range. It
---knows nothing of sessions or agents: see target() and capture().
---@param opts? duet.EditorOpts|duet.CommandOpts
---@return duet.EditorState
function M.editor(opts)
  opts = opts or {}
  local mode = vim.fn.mode()
  local win, found = code_window()
  if not found then
    local hidden = require("duet.util").hidden_code()
    -- From inside the document, the context is the document's, as before.
    if hidden and hidden.win ~= vim.api.nvim_get_current_win() then
      return { buf = hidden.buf, win = hidden.win, cursor = hidden.cursor, hidden = true }
    end
  end
  local buf = vim.api.nvim_win_get_buf(win)
  local range
  -- A range or selection made in a terminal (or other non-code buffer) is not code.
  if win == vim.api.nvim_get_current_win() and is_code_window(win) then
    range = command_range(buf, opts, mode)
  end
  return { buf = buf, win = win, cursor = vim.api.nvim_win_get_cursor(win), range = range }
end

-- visualmode() values, and the kind of selection each made.
local LAST_MODES = { v = "char", V = "line", ["\22"] = "block" }

---The last selection made in `buf`, from its `'<` and `'>` marks and |visualmode()|, after
---visual mode has ended (e.g. the user went on to the agent's terminal). nil when the buffer
---has no such marks, or no selection was made in it yet. The selection may be old, and lines
---deleted since are dropped (nil when none is left). The marks do not keep a `$`: a block
---made with it ends at the end of its last line.
---@param buf integer
---@return duet.Range|nil
function M.last_selection(buf)
  if not vim.api.nvim_buf_is_valid(buf) then
    return nil
  end
  -- visualmode() is the buffer's own.
  local mode = LAST_MODES[vim.api.nvim_buf_call(buf, vim.fn.visualmode)]
  if not mode then
    return nil
  end
  local first = vim.api.nvim_buf_get_mark(buf, "<")
  local last = vim.api.nvim_buf_get_mark(buf, ">")
  local count = vim.api.nvim_buf_line_count(buf)
  if first[1] == 0 or last[1] == 0 or math.min(first[1], last[1]) > count then
    return nil
  end
  -- Mark columns are 0-based; in line mode the end one is v:maxcol, put back on the line.
  local a = on_line(buf, { 0, math.min(first[1], count), first[2] + 1 })
  local b = on_line(buf, { 0, math.min(last[1], count), last[2] + 1 })
  return region(a, b, mode)
end

-- The kinds of text an operator is given (the argument of 'operatorfunc', |g@|).
local MOTION_MODES = { line = "line", char = "char", block = "block" }

---The text an operator was just given (|g@|): the `'[` and `']` marks of `buf`, as a range
---of `kind`, the argument 'operatorfunc' gets. nil for another kind, or when the marks are
---not set. A character-wise range keeps the columns of its ends, moved onto their lines.
---@param buf integer
---@param kind string "line", "char" or "block"
---@return duet.Range|nil
function M.motion_range(buf, kind)
  local mode = MOTION_MODES[kind]
  if not mode or not vim.api.nvim_buf_is_valid(buf) then
    return nil
  end
  local first = vim.api.nvim_buf_get_mark(buf, "[")
  local last = vim.api.nvim_buf_get_mark(buf, "]")
  local count = vim.api.nvim_buf_line_count(buf)
  if first[1] == 0 or last[1] == 0 or math.min(first[1], last[1]) > count then
    return nil
  end
  -- Mark columns are 0-based.
  local a = on_line(buf, { 0, math.min(first[1], count), first[2] + 1 })
  local b = on_line(buf, { 0, math.min(last[1], count), last[2] + 1 })
  return region(a, b, mode)
end

---The root of the session the text will go to, as send() picks it, or the root a session
---started for the send would get; and that session.
---@param name? string agent name (default: the current session's agent)
---@return string root
---@return duet.Session|nil session
local function target_root(name)
  local terminal = require("duet.terminal")
  local session = terminal.target(name)
  return session and session.root or terminal.root(), session
end

---The target of a send: the agent and root that send() would use, so references are
---written the way that agent reads them, relative to that root.
---@param name? string agent name (default: the current session's agent, else the `agent`
---option)
---@return duet.Target|nil
---@return string|nil err `name` is not a known agent
function M.target(name)
  local cwd, session = target_root(name)
  local agent, err
  if name then
    agent, err = require("duet.agents").get(name)
    if not agent then
      return nil, err
    end
  elseif session then
    agent = session.agent
  else
    -- An unknown `agent` option leaves references in duet's own format; send() reports it.
    agent = require("duet.agents").get()
  end
  return { agent = agent or nil, cwd = cwd }
end

---Capture the context for a command or API call: the editor state (see editor()) and the
---target of the send (see target()). A caller that knows the agent and the root already
---(a tool the agent called) passes them as `opts.agent` (an adapter) and `opts.root`:
---then no session is looked up.
---@param opts? duet.CaptureOpts|duet.CommandOpts
---@return duet.Context|nil
---@return string|nil err `opts.agent` is not a known agent
function M.capture(opts)
  opts = opts or {}
  local state = M.editor(opts)
  local agent, cwd = opts.agent, opts.root
  if type(agent) ~= "table" then
    ---@cast agent string?
    local target, err = M.target(agent)
    if not target then
      return nil, err
    end
    agent, cwd = target.agent, cwd or target.cwd
  elseif not cwd then
    cwd = target_root(agent.name)
  end
  return {
    buf = state.buf,
    win = state.win,
    cursor = state.cursor,
    hidden = state.hidden,
    cwd = cwd,
    agent = agent,
    range = state.range,
  }
end

---Leave visual mode, once its selection has been captured, as a `:` mapping would. Used
---after capture() by commands and API calls that a `<Cmd>` or Lua mapping can run.
function M.leave_visual()
  if VISUAL_MODES[vim.fn.mode()] then
    vim.api.nvim_feedkeys(vim.keycode("<Esc>"), "nx", false)
  end
end

-- Helpers for providers -----------------------------------------------------

---The file `buf` holds, as an absolute path, or nil for a buffer that isn't a file
---(no name, a special buftype, or a `scheme://` name). See util.file_path().
---@param buf integer
---@return string|nil
function M.buf_path(buf)
  return require("duet.util").file_path(buf)
end

---`path` relative to the context's root (absolute when outside it).
---@param ctx duet.Context
---@param path string
---@return string
function M.relpath(ctx, path)
  return (require("duet.util").relpath(path, ctx.cwd))
end

---A location for humans and agents alike: `path`, `path:L10` or `path:L10-L20`. Pure.
---@param path string
---@param range? integer[] `{ start_line, end_line }`
---@return string
function M.location(path, range)
  if not range then
    return path
  end
  if range[1] == range[2] then
    return ("%s:L%d"):format(path, range[1])
  end
  return ("%s:L%d-L%d"):format(path, range[1], range[2])
end

---A reference to a file the agent can resolve: the adapter's `format_ref` when it has
---one, else `location()`. `path` is absolute; the agent sees it relative to the root.
---@param ctx duet.Context
---@param path string
---@param range? integer[] `{ start_line, end_line }` (equal for one line)
---@return string
function M.ref(ctx, path, range)
  local rel = M.relpath(ctx, path)
  local agent = ctx.agent
  if agent and agent.format_ref then
    local ok, ref = pcall(agent.format_ref, agent, rel, range)
    if ok and type(ref) == "string" then
      return ref
    end
    require("duet.log").error("context: %s format_ref failed: %s", agent.name, ref)
  end
  return M.location(rel, range)
end

---Keep at most `MAX_ITEMS` items. Pure.
---@generic T
---@param items T[]
---@return T[] kept
---@return integer dropped how many were left out
function M.truncate(items)
  if #items <= M.MAX_ITEMS then
    return items, 0
  end
  return vim.list_slice(items, 1, M.MAX_ITEMS), #items - M.MAX_ITEMS
end

---Join list lines, adding "… and N more" when items were dropped. Pure.
---@param lines string[]
---@param dropped integer
---@return string
function M.list_text(lines, dropped)
  if dropped > 0 then
    lines = vim.list_extend(vim.deepcopy(lines), { ("… and %d more"):format(dropped) })
  end
  return table.concat(lines, "\n")
end

---Indent every line of a message after the first by two spaces, so a multi-line message
---stays one list item. Pure.
---@param msg string
---@return string
function M.indent_rest(msg)
  return (vim.trim(msg):gsub("\r?\n", "\n  "))
end

-- Rendering ------------------------------------------------------------------

---Run one provider. A provider that throws or returns something malformed is logged, and
---its error returned.
---@param name string
---@param ctx duet.Context
---@return duet.ContextResult|nil result nil when the provider has nothing to add
---@return string|nil err why there is no result, when it is not just empty
---@return string|nil why why the provider had nothing to add, when it said
function M.get(name, ctx)
  local fn, load_err = provider(name)
  if not fn then
    return nil, load_err or ("context: unknown provider '%s'"):format(name)
  end
  local ok, result, why = pcall(fn, ctx)
  if not ok then
    local err = ("context: {%s} failed: %s"):format(name, result)
    require("duet.log").error("%s", err)
    return nil, err
  end
  if result == nil then
    return nil, nil, type(why) == "string" and why ~= "" and why or nil
  end
  if type(result) ~= "table" or type(result.text) ~= "string" then
    local err = ("context: {%s} returned %s, expected { text, data } or nil"):format(name, vim.inspect(result))
    require("duet.log").error("%s", err)
    return nil, err
  end
  if vim.trim(result.text) == "" then
    return nil
  end
  return result
end

---Replace `{name}` placeholders in `template` with what the providers return. Only
---registered names are replaced: other braces (`{foo}`, code, JSON) are left as typed.
---Provider text is not expanded again. A provider with nothing (or that failed, see
---`info.errors`) renders as "", together with the space after it when there is one before
---it; spaces at the end of a line after an empty placeholder are dropped, and a line
---that held a placeholder and is blank after rendering is dropped. Block results (code,
---lists) go on lines of their own, splitting the line around them.
---@param template string
---@param ctx duet.Context
---@return string text
---@return duet.RenderInfo info
function M.render(template, ctx)
  local info = { used = {}, empty = {}, errors = {}, why = {} }
  ---@type table<string, duet.ContextResult|false>
  local cache = {}
  local function resolve(name)
    if cache[name] == nil then
      -- A built-in that fails to load counts as a failed placeholder, not an unknown name:
      -- it must not be sent as typed without a word.
      local fn, load_err = provider(name)
      if not fn and not load_err then
        return nil
      end
      local result, err, why
      if fn then
        result, err, why = M.get(name, ctx)
      else
        err = load_err
        require("duet.log").error("%s", err)
      end
      cache[name] = result or false
      if err then
        info.errors[name] = (err:gsub("^context: ", ""))
      end
      info.why[name] = why
      info.used[#info.used + 1] = name
      if not cache[name] then
        info.empty[#info.empty + 1] = name
      end
    end
    return cache[name]
  end

  local out = {}
  for _, line in ipairs(vim.split(template, "\n", { plain = true })) do
    -- `ends_empty`: nothing but spaces has come since an empty placeholder.
    local current, had, ends_empty = {}, false, false
    local function add(text)
      current[#current + 1] = text
      if text:find("%S") then
        ends_empty = false
      end
    end
    local function flush()
      local text = table.concat(current)
      current = {}
      if ends_empty then
        -- Trailing spaces left by an empty placeholder ("Fix {none}"); other trailing
        -- spaces (a Markdown line break, a provider's text) stay.
        text = text:gsub("%s+$", "")
      end
      if not had or text ~= "" then
        out[#out + 1] = text
      end
    end
    local pos = 1
    while true do
      local s, e, name = line:find("{([%w_]+)}", pos)
      if not s then
        break
      end
      add(line:sub(pos, s - 1))
      local result = resolve(name)
      if result == nil then
        add(line:sub(s, e))
      else
        had = true
        if result and result.block then
          local before = (table.concat(current):gsub("%s+$", ""))
          if before ~= "" then
            out[#out + 1] = before
          end
          current, ends_empty = {}, false
          out[#out + 1] = result.text
          -- Text after the block starts a new line.
          line, e = (line:sub(e + 1):gsub("^%s+", "")), 0
        elseif result then
          current[#current + 1] = result.text
          ends_empty = false
        else
          ends_empty = true
          -- Empty: drop the space after it when there is one before it (or it starts the
          -- line), so "a {none} b" is "a b" and "{none} b" is "b". Indentation stays.
          local before = table.concat(current)
          if before == "" or before:match("%s$") then
            local next_char = line:find("%S", e + 1)
            e = (next_char or #line + 1) - 1
          end
        end
      end
      pos = e + 1
    end
    add(line:sub(pos))
    flush()
  end
  return table.concat(out, "\n"), info
end

---Render text that is about to be sent. Fails when the text uses placeholders and all of
---them rendered empty: the text would lack what it was about (e.g. "Refactor {selection}"
---with no selection). Providers that failed are named first, with their error. When some
---placeholders did render, the text is returned, and the failures as a warning. An empty
---placeholder whose provider said why is named with the reason in parentheses.
---@param text string
---@param ctx duet.Context
---@return string|nil text
---@return string|nil err e.g. "nothing to send: {selection} is empty", or "nothing to send:
---{function} is empty (no function at the cursor)"
---@return string|nil warning e.g. "{mine} failed: …", when the text is returned anyway
function M.expand(text, ctx)
  local out, info = M.render(text, ctx)
  local failures, empty = {}, {}
  for _, name in ipairs(info.empty) do
    if info.errors[name] then
      failures[#failures + 1] = info.errors[name]
    else
      empty[#empty + 1] = name
    end
  end
  if #info.used == 0 or #info.empty < #info.used then
    return out, nil, #failures > 0 and table.concat(failures, "; ") or nil
  end
  local reasons = vim.deepcopy(failures)
  if #empty > 0 then
    local hint = ""
    if vim.tbl_contains(empty, "selection") and not ctx.range then
      hint = " (no range or selection given: use :'<,'> or a visual-mode mapping)"
    end
    ---" (why)" when the provider of `name` said why it is empty, else "".
    local function why(name)
      return info.why[name] and (" (%s)"):format(info.why[name]) or ""
    end
    if #empty == 1 then
      reasons[#reasons + 1] = ("{%s} is empty%s%s"):format(empty[1], why(empty[1]), hint)
    else
      -- Each name with its reason: "{function} (no function at the cursor), {diff} are empty".
      local names = vim.tbl_map(function(name)
        return ("{%s}%s"):format(name, why(name))
      end, empty)
      reasons[#reasons + 1] = ("%s are empty%s"):format(table.concat(names, ", "), hint)
    end
  end
  return nil, "nothing to send: " .. table.concat(reasons, "; ")
end

return M
