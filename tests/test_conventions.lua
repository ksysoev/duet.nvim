-- Enforce the AGENTS.md rules that review alone checked (#327), the way test_waits.lua checks
-- the waits of the tests: scan the plugin's sources (lua/, bridge/, plugin/; never tests/,
-- which may break them on purpose) line by line, as text, and fail with the file, the line and
-- the rule on each violation. A line that must break a rule ends with the comment
-- `-- convention-ok: <rule>: <why>`, naming the rule it breaks.
--
-- The rules:
--   agent-name         no comparison with a built-in agent's name ("claude", …) outside that
--                      agent's adapter modules (`duet.agents.<name>`, `duet.agents.<name>.*`),
--                      and no `agent.name ==` outside the adapter modules.
--   bridge-stdout      no print(), io.write() or io.stdout:write() in bridge/: stdout belongs to
--                      the MCP protocol.
--   terminal-plumbing  no nvim_chan_send()/chansend() outside duet.terminal, and no access to
--                      `b:duet_session` outside duet.terminal, nor to `b:duet_hand` or `w:duet_*`
--                      outside duet.terminal.layout.
--   load-time          no registry call (register, register_tool, …, also through pcall) on a
--                      module's top level (unindented, or in a top-level block outside a
--                      function), except after the built-in section's header of commands.lua,
--                      health.lua and launch.lua.
--   sync-wait          no synchronous wait for a subprocess (any `:wait(`, fn.system(),
--                      systemlist(), jobwait(), io.popen(), os.execute()) outside health.lua and
--                      terminal/exec.lua.
-- Each line holds one marker, so it may break one rule. The patterns are text: an alias
-- (`local f = vim.fn.chansend`) slips through, which review catches.
local MiniTest = require("mini.test")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

-- The repository, made absolute when the file loads, so the scan does not depend on the
-- current directory when it runs.
local SELF = vim.fs.normalize(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p"))
local ROOT = vim.fs.dirname(vim.fs.dirname(SELF))

local linecov = dofile(ROOT .. "/tests/linecov.lua")

local MARKER = "^%-%-%s*convention%-ok:%s*([%w%-]+):%s*%S"

-- The modules of lua/duet/agents/ that are not an adapter: the registry and the health probe.
local NOT_ADAPTERS = { init = true, probe = true }

-- The built-in adapters: the other modules lua/duet/agents/<name>.lua.
local ADAPTERS = {}
for _, file in ipairs(vim.fn.globpath(ROOT .. "/lua/duet/agents", "*.lua", true, true)) do
  local name = vim.fn.fnamemodify(file, ":t:r")
  if not NOT_ADAPTERS[name] then
    table.insert(ADAPTERS, name)
  end
end
table.sort(ADAPTERS)

-- The files whose top level may call a registry after the header of their built-in section.
local BUILTIN_SECTIONS = {
  ["lua/duet/commands.lua"] = "^%-%- Built%-in subcommands%.",
  ["lua/duet/health.lua"] = "^%-%- Built%-in checks%.",
  ["lua/duet/launch.lua"] = "^%-%- The built%-in system prompt%.",
}

-- The places that may wait for a subprocess: health checks, and the exec wait.
local SYNC_WAIT_FILES = {
  ["lua/duet/health.lua"] = true,
  ["lua/duet/terminal/exec.lua"] = true,
}

local TERMINAL = "lua/duet/terminal.lua"
local LAYOUT = "lua/duet/terminal/layout.lua"

---Lua patterns that read or write the buffer variable `name` (`vim.b[buf].name`, `b:name`, …).
---@param name string
---@return string[]
local function buffer_var(name)
  return {
    "vim%.b%s*%b[]%s*%.%s*" .. name .. "%f[^%w_]",
    "vim%.b%s*%b[]%s*%[%s*[\"']" .. name .. "[\"']",
    "vim%.b%.%s*" .. name .. "%f[^%w_]",
    "%f[%w_]b:" .. name .. "%f[^%w_]",
    "nvim_buf_[gsd]e[tl]_var%s*%(.-[\"']" .. name .. "[\"']",
    "bufvar%s*%(.-[\"']" .. name .. "[\"']",
  }
end

-- `w:duet_*`, any window variable of duet's.
local WINDOW_VARS = {
  "vim%.w%s*%b[]%s*%.%s*duet_",
  "vim%.w%s*%b[]%s*%[%s*[\"']duet_",
  "vim%.w%.%s*duet_",
  "%f[%w_]w:duet_",
  "nvim_win_[gsd]e[tl]_var%s*%(.-[\"']duet_",
  "winvar%s*%(.-[\"']duet_",
}

-- What duet.terminal's own modules keep to themselves: the patterns, the owner and the why.
local PLUMBING = {
  {
    patterns = { "nvim_chan_send%s*%(", "nvim_chan_send%s*,", "%f[%w_]chansend%s*%(" },
    owner = TERMINAL,
    why = "a write to a session's job: use session:write(data)",
  },
  {
    patterns = buffer_var("duet_session"),
    owner = TERMINAL,
    why = "b:duet_session: ask terminal.session_of(buf)",
  },
  {
    patterns = buffer_var("duet_hand"),
    owner = LAYOUT,
    why = "b:duet_hand: only duet.terminal.layout reads it",
  },
  {
    patterns = WINDOW_VARS,
    owner = LAYOUT,
    why = "a w:duet_* variable: ask terminal.layout_of(win)",
  },
}

local STDOUT = {
  "%f[%w_]print%s*%(",
  "%f[%w_]io%.write%s*%(",
  "%f[%w_]io%.stdout%s*:%s*write%s*%(",
}

local SYNC_WAITS = {
  ":%s*wait%s*%(",
  "%f[%w_]fn%.system%s*%(",
  "%f[%w_]io%.popen%s*%(",
  "%f[%w_]os%.execute%s*%(",
  "%f[%w_]systemlist%s*%(",
  "%f[%w_]jobwait%s*%(",
}

-- A call of a registry: register(), register_tool(), unregister_hook(), …
local REGISTRY_CALLS = {
  "%f[%w_]%a*register[%w_]*%s*[%({\"']",
  "%f[%w_]x?pcall%s*%(%s*[%w_.]-%f[%w_]%a*register[%w_]*%s*[,)]",
}

---@class LongBracket a long string or block comment left open on an earlier line
---@field comment boolean
---@field eqs string the `=` between its brackets

---`line` split into its code, without the comments (a block comment closed on the line is
---taken out), and its trailing line comment (from its `--`), or nil. A string on one line is
---kept in the code; the lines a long string or block comment spans past its first are not
---code. `open` is the long bracket an earlier line left open; the third value, the one this
---line leaves open.
---@param line string
---@param open? LongBracket
---@return string code
---@return string|nil comment
---@return LongBracket|nil open
local function split(line, open)
  local code = {}
  local from, i, quote = 1, 1, nil
  if open then
    local close = line:find("]" .. open.eqs .. "]", 1, true)
    if not close then
      return "", nil, open
    end
    table.insert(code, " ")
    from = close + #open.eqs + 2
    i = from
  end
  while i <= #line do
    local c = line:sub(i, i)
    local skip_to = nil
    if quote then
      if c == "\\" then
        i = i + 1
      elseif c == quote then
        quote = nil
      end
    elseif c == '"' or c == "'" then
      quote = c
    elseif c == "[" then
      local eqs = line:match("^%[(=*)%[", i)
      if eqs then
        local close = line:find("]" .. eqs .. "]", i + #eqs + 2, true)
        if not close then
          table.insert(code, line:sub(from))
          return table.concat(code), nil, { comment = false, eqs = eqs }
        end
        i = close + #eqs + 1
      end
    elseif c == "-" and line:sub(i + 1, i + 1) == "-" then
      local eqs = line:match("^%-%-%[(=*)%[", i)
      local close = eqs and line:find("]" .. eqs .. "]", i + #eqs + 4, true)
      table.insert(code, line:sub(from, i - 1))
      if not close then
        return table.concat(code), line:sub(i), eqs and { comment = true, eqs = eqs } or nil
      end
      table.insert(code, " ")
      skip_to = close + #eqs + 2
    end
    if skip_to then
      from, i = skip_to, skip_to
    else
      i = i + 1
    end
  end
  table.insert(code, line:sub(from))
  return table.concat(code), nil, nil
end

T["split()"] = MiniTest.new_set({
  parametrize = {
    { "code only", "  f(x)", "  f(x)", nil },
    { "a trailing comment", "  f(x) -- why", "  f(x) ", "-- why" },
    { "a comment line", "  -- f(x)", "  ", "-- f(x)" },
    { "dashes in a string", [[  f("--x") -- why]], [[  f("--x") ]], "-- why" },
    { "an escaped quote", [[  f("a\"--") -- why]], [[  f("a\"--") ]], "-- why" },
    { "a long string", "  f([[--x]]) -- why", "  f([[--x]]) ", "-- why" },
    { "a cast", "  f(x --[[@as integer]]) -- why", "  f(x  ) ", "-- why" },
    { "an open block comment", "  f(x) --[[ more", "  f(x) ", "--[[ more" },
  },
})

T["split()"]["%s"] = function(_, line, code, comment)
  local got_code, got_comment = split(line)
  eq({ got_code, got_comment }, { code, comment })
end

T["split() over lines"] = MiniTest.new_set({
  parametrize = {
    { "a block comment", { "f() --[[ a", 'M.register("x")', "]] g()" }, { "f() ", "", "  g()" } },
    { "a long string", { "local s = [==[", 'if x == "claude"', "]==] .. y" }, { "local s = [==[", "", "  .. y" } },
    { "brackets inside", { "local s = [=[", "a ]] b", "]=]" }, { "local s = [=[", "", " " } },
    { "a closed one", { "f([[x]]) --[[y]]", "g()" }, { "f([[x]])  ", "g()" } },
  },
})

T["split() over lines"]["%s"] = function(_, lines, want)
  local got, open = {}, nil
  for _, line in ipairs(lines) do
    local code
    code, _, open = split(line, open)
    table.insert(got, code)
  end
  eq(got, want)
end

---Whether `code` matches one of `patterns`.
---@param code string
---@param patterns string[]
---@return boolean
local function any(code, patterns)
  for _, pattern in ipairs(patterns) do
    if code:find(pattern) then
      return true
    end
  end
  return false
end

---The agent whose adapter module `rel` is (`lua/duet/agents/<name>.lua` or under
---`lua/duet/agents/<name>/`), or nil.
---@param rel string
---@return string|nil
local function adapter_of(rel)
  local name = rel:match("^lua/duet/agents/([%w_]+)%.lua$") or rel:match("^lua/duet/agents/([%w_]+)/")
  return not NOT_ADAPTERS[name] and name or nil
end

---Why `code` branches on an agent's name in `rel`, or nil.
---@param rel string
---@param code string
---@return string|nil
local function agent_name(rel, code)
  local own = adapter_of(rel)
  local on_name = code:find("%f[%w_]agent%.name%s*[=~]=") or code:find("[=~]=%s*[%w_.]*%f[%w_]agent%.name%f[^%w_]")
  if not own and on_name then
    return "a branch on agent.name: branch on agent.capabilities"
  end
  for _, name in ipairs(ADAPTERS) do
    local quoted = "[\"']" .. name .. "[\"']"
    if name ~= own and (code:find("[=~]=%s*" .. quoted) or code:find(quoted .. "%s*[=~]=")) then
      return ("a comparison with the agent name %q: branch on agent.capabilities"):format(name)
    end
  end
  return nil
end

---Whether `code` opens a function that it does not end.
---@param code string
---@return boolean
local function opens_function(code)
  return code:find("%f[%w_]function%f[^%w_]") ~= nil and code:find("%f[%w_]end%f[^%w_][%s%),;]*$") == nil
end

---Whether `code` (unindented) opens a block that runs when the module loads.
---@param code string
---@return boolean
local function opens_top_block(code)
  for _, word in ipairs({ "for", "if", "while", "do", "repeat" }) do
    if code:find("^" .. word .. "%f[^%w_]") then
      return code:find("%f[%w_]end[%s;]*$") == nil
    end
  end
  return false
end

---Track in `state.top_level` whether the line `code` runs when its module loads: an unindented
---line, or a line in a block (`for`, `if`, `while`, `do`, `repeat`) an unindented line opens,
---outside the functions defined in it. StyLua indents every block, so the indentation tells.
---@param code string
---@param state table
local function track_top_level(code, state)
  if vim.trim(code) == "" then
    state.top_level = false
    return
  end
  local indent = #code:match("^%s*")
  if indent == 0 then
    state.fn_indent = nil
    if not code:find("^else") then
      state.top_block = opens_top_block(code)
    end
    state.top_level = true
    return
  end
  if state.fn_indent and indent > state.fn_indent then
    state.top_level = false
    return
  end
  state.fn_indent = nil
  state.top_level = state.top_block or false
  if state.top_level and opens_function(code) then
    state.fn_indent = indent
  end
end

---The rules: each takes the file (relative to the repository), the line's code and the
---file's state, and gives why the line breaks it, or nil.
---@type { name: string, check: fun(rel: string, code: string, state: table): string|nil }[]
local RULES = {
  { name = "agent-name", check = agent_name },
  {
    name = "bridge-stdout",
    check = function(rel, code)
      if rel:find("^bridge/") and any(code, STDOUT) then
        return "output on stdout in bridge/: stdout belongs to the MCP protocol (use duet.log or stderr)"
      end
      return nil
    end,
  },
  {
    name = "terminal-plumbing",
    check = function(rel, code)
      for _, rule in ipairs(PLUMBING) do
        if rel ~= rule.owner and any(code, rule.patterns) then
          return rule.why
        end
      end
      return nil
    end,
  },
  {
    name = "load-time",
    check = function(_, code, state)
      local definition = code:find("^%s*function%f[^%w_]") or code:find("^%s*local%s+function%f[^%w_]")
      if state.builtin or not state.top_level or definition then
        return nil
      end
      if any(code, REGISTRY_CALLS) then
        return "a registry call at load time: register it in a built-in section, with a lazy require"
      end
      return nil
    end,
  },
  {
    name = "sync-wait",
    check = function(rel, code)
      if not SYNC_WAIT_FILES[rel] and any(code, SYNC_WAITS) then
        return "a synchronous wait for a subprocess: use vim.system() with a callback"
      end
      return nil
    end,
  },
}

---The violations in the lines of the file `rel` (relative to the repository): each
---`"<rel>:<line>: <rule>: <why>"`. A line ending in `-- convention-ok: <rule>: <why>` may break
---that rule. Pure.
---@param rel string
---@param lines string[]
---@return string[]
local function violations(rel, lines)
  local found = {}
  local state = { builtin = false, top_level = false }
  local header = BUILTIN_SECTIONS[rel]
  local open = nil
  for n, line in ipairs(lines) do
    if header and line:find(header) then
      state.builtin = true
    end
    local code, comment
    code, comment, open = split(line, open)
    track_top_level(code, state)
    local marked = comment and comment:match(MARKER)
    for _, rule in ipairs(RULES) do
      local why = rule.check(rel, code, state)
      if why and marked ~= rule.name then
        table.insert(found, ("%s:%d: %s: %s"):format(rel, n, rule.name, why))
      end
    end
  end
  return found
end

---Which rules the lines of `rel` break, as `"<line> <rule>"`.
---@param rel string
---@param lines string[]
---@return string[]
local function broken(rel, lines)
  return vim.tbl_map(function(v)
    local n, rule = v:match("^[^:]+:(%d+): ([%w%-]+):")
    return n .. " " .. rule
  end, violations(rel, lines))
end

T["agent-name"] = MiniTest.new_set({
  parametrize = {
    {
      "agent.name compared with a name",
      "lua/duet/send.lua",
      { 'if agent.name == "claude" then' },
      { "1 agent-name" },
    },
    { "a session's agent.name", "lua/duet/review/ui.lua", { "if s.agent.name ~= other then" }, { "1 agent-name" } },
    { "agent.name on the right", "lua/duet/watch.lua", { "if name == agent.name then" }, { "1 agent-name" } },
    { "a name compared on the left", "lua/duet/send.lua", { 'if "codex" == name then' }, { "1 agent-name" } },
    { "a name compared, single quotes", "bridge/mcp.lua", { "if x ~= 'claude' then" }, { "1 agent-name" } },
    { "the Claude adapter", "lua/duet/agents/claude.lua", { 'if self.name == "claude" then' }, {} },
    { "the Claude adapter's screen", "lua/duet/agents/claude/screen.lua", { 'if a == "claude" then' }, {} },
    { "another adapter's name", "lua/duet/agents/codex.lua", { 'if other == "claude" then' }, { "1 agent-name" } },
    { "the health probe", "lua/duet/agents/probe.lua", { 'if name == "claude" then' }, { "1 agent-name" } },
    { "agent.name in the probe", "lua/duet/agents/probe.lua", { "if agent.name == x then" }, { "1 agent-name" } },
    { "the default agent", "lua/duet/config.lua", { '  agent = "claude",' }, {} },
    { "another field's name", "lua/duet/health.lua", { "if check.name == name then" }, {} },
    { "a name in a comment", "lua/duet/send.lua", { 'f() -- if agent.name == "claude"' }, {} },
    {
      "a marked line",
      "lua/duet/terminal.lua",
      { "if session.agent.name == name then -- convention-ok: agent-name: a lookup by name" },
      {},
    },
    {
      "a marker for another rule",
      "lua/duet/terminal.lua",
      { "if session.agent.name == name then -- convention-ok: sync-wait: no" },
      { "1 agent-name" },
    },
    {
      "a marker without a reason",
      "lua/duet/terminal.lua",
      { "if session.agent.name == name then -- convention-ok: agent-name:" },
      { "1 agent-name" },
    },
  },
})

T["agent-name"]["%s"] = function(_, rel, lines, want)
  eq(broken(rel, lines), want)
end

T["bridge-stdout"] = MiniTest.new_set({
  parametrize = {
    { "print", "bridge/mcp.lua", { '  print("x")' }, { "1 bridge-stdout" } },
    { "vim.print", "bridge/rpc.lua", { "  vim.print(x)" }, { "1 bridge-stdout" } },
    { "io.write", "bridge/protocol.lua", { "  io.write(line)" }, { "1 bridge-stdout" } },
    { "io.stdout:write", "bridge/hook.lua", { "  local ok = io.stdout:write(s)" }, { "1 bridge-stdout" } },
    { "stderr", "bridge/boot.lua", { "  io.stderr:write(msg)" }, {} },
    { "print outside bridge/", "lua/duet/health.lua", { '  print("x")' }, {} },
    { "a print in a comment", "bridge/mcp.lua", { "  -- never print() here" }, {} },
    {
      "a marked line",
      "bridge/hook.lua",
      { "  local ok = io.stdout:write(s) -- convention-ok: bridge-stdout: the hook's result" },
      {},
    },
  },
})

T["bridge-stdout"]["%s"] = function(_, rel, lines, want)
  eq(broken(rel, lines), want)
end

T["terminal-plumbing"] = MiniTest.new_set({
  parametrize = {
    { "nvim_chan_send", "lua/duet/send.lua", { "vim.api.nvim_chan_send(s.job, x)" }, { "1 terminal-plumbing" } },
    {
      "nvim_chan_send in pcall",
      "lua/duet/send.lua",
      { "pcall(vim.api.nvim_chan_send, job, x)" },
      { "1 terminal-plumbing" },
    },
    { "chansend", "lua/duet/links.lua", { "vim.fn.chansend(job, x)" }, { "1 terminal-plumbing" } },
    { "the terminal's write", TERMINAL, { "pcall(vim.api.nvim_chan_send, self.job, data)" }, {} },
    {
      "b:duet_session read",
      "lua/duet/links.lua",
      { "local id = vim.b[buf].duet_session" },
      { "1 terminal-plumbing" },
    },
    {
      "b:duet_session by key",
      "lua/duet/links.lua",
      { 'local id = vim.b[buf]["duet_session"]' },
      { "1 terminal-plumbing" },
    },
    {
      "b:duet_session of the current buffer",
      "lua/duet/show.lua",
      { "vim.b.duet_session = 1" },
      { "1 terminal-plumbing" },
    },
    {
      "b:duet_session through the API",
      "lua/duet/show.lua",
      { 'vim.api.nvim_buf_get_var(buf, "duet_session")' },
      { "1 terminal-plumbing" },
    },
    {
      "b:duet_session in Vimscript",
      "lua/duet/show.lua",
      { [[vim.fn.eval("b:duet_session")]] },
      { "1 terminal-plumbing" },
    },
    { "b:duet_session in the terminal", TERMINAL, { "vim.b[buf].duet_session = self.id" }, {} },
    { "b:duet_session in the layout", LAYOUT, { "vim.b[buf].duet_session = nil" }, { "1 terminal-plumbing" } },
    { "b:duet_hand", TERMINAL, { "local hand = vim.b[buf].duet_hand" }, { "1 terminal-plumbing" } },
    { "b:duet_hand in the layout", LAYOUT, { "vim.b[buf].duet_hand = hand" }, {} },
    { "w:duet_layout", "lua/duet/open.lua", { "if vim.w[win].duet_layout then" }, { "1 terminal-plumbing" } },
    {
      "w:duet_size by getwinvar",
      "lua/duet/open.lua",
      { 'vim.fn.getwinvar(win, "duet_size")' },
      { "1 terminal-plumbing" },
    },
    { "w:duet_ in the terminal", TERMINAL, { "vim.w[win].duet_room = nil" }, { "1 terminal-plumbing" } },
    { "w:duet_ in the layout", LAYOUT, { "vim.w[win].duet_room = nil" }, {} },
    { "another buffer variable", "lua/duet/show.lua", { "vim.b[buf].duet_show = true" }, {} },
    { "a name in a comment", "lua/duet/open.lua", { "-- not a terminal (`w:duet_layout`)" }, {} },
    {
      "a marked line",
      "lua/duet/send.lua",
      { "vim.fn.chansend(job, x) -- convention-ok: terminal-plumbing: not a session's job" },
      {},
    },
  },
})

T["terminal-plumbing"]["%s"] = function(_, rel, lines, want)
  eq(broken(rel, lines), want)
end

T["load-time"] = MiniTest.new_set({
  parametrize = {
    { "register_tool", "lua/duet/show.lua", { 'require("duet.broker").register_tool({' }, { "1 load-time" } },
    { "register_tool with a table", "lua/duet/show.lua", { "broker.register_tool{ name = 'x' }" }, { "1 load-time" } },
    { "a command", "lua/duet/watch.lua", { 'commands.register("watch", {' }, { "1 load-time" } },
    { "a hook's removal", "lua/duet/plan.lua", { 'broker.unregister_hook("x")' }, { "1 load-time" } },
    { "a system prompt", "lua/duet/show.lua", { 'launch.register_system_prompt("show", "x")' }, { "1 load-time" } },
    { "a result kept", "lua/duet/show.lua", { 'local off = health.register("show", f)' }, { "1 load-time" } },
    { "through pcall", "lua/duet/show.lua", { "pcall(broker.register_tool, spec)" }, { "1 load-time" } },
    {
      "in a top-level loop",
      "lua/duet/show.lua",
      { "for _, t in ipairs(TOOLS) do", "  broker.register_tool(t)", "end" },
      { "2 load-time" },
    },
    {
      "in a top-level if's else",
      "lua/duet/show.lua",
      { "if x then", "  y()", "else", "  broker.register_tool(t)", "end" },
      { "4 load-time" },
    },
    {
      "in a function in a top-level loop",
      "lua/duet/show.lua",
      { "for _, t in ipairs(TOOLS) do", "  M[t] = function()", "    broker.register_tool(t)", "  end", "end" },
      {},
    },
    {
      "in a table's function",
      "lua/duet/show.lua",
      { "local spec = {", "  handler = function()", "    broker.register_tool(t)", "  end,", "}" },
      {},
    },
    {
      "in a block comment",
      "lua/duet/show.lua",
      { "--[[", 'M.register("x", f)', "]]" },
      {},
    },
    { "in a function", "lua/duet/show.lua", { "function M.setup()", "  broker.register_tool(spec)", "end" }, {} },
    { "the definition", "lua/duet/broker.lua", { "function M.register_tool(spec)" }, {} },
    { "a local definition", "lua/duet/broker.lua", { "local function register(spec)" }, {} },
    { "an assignment", "lua/duet/broker.lua", { "M.register = register" }, {} },
    { "a comment", "lua/duet/health.lua", { '--   M.register("agents", f)' }, {} },
    {
      "commands.lua's built-in section",
      "lua/duet/commands.lua",
      { 'M.register("x", {', "-- Built-in subcommands. Each closure …", 'M.register("toggle", {' },
      { "1 load-time" },
    },
    {
      "health.lua's built-in section",
      "lua/duet/health.lua",
      { "-- Built-in checks. Add feature checks here", 'M.register("duet", check_core)' },
      {},
    },
    {
      "launch.lua's built-in section",
      "lua/duet/launch.lua",
      { "-- The built-in system prompt. A feature adds its part here", "M.register_system_prompt(" },
      {},
    },
    {
      "a header in another file",
      "lua/duet/show.lua",
      { "-- Built-in checks.", 'M.register("x", f)' },
      { "2 load-time" },
    },
    {
      "a marked line",
      "lua/duet/show.lua",
      { 'M.register("x", f) -- convention-ok: load-time: the module is required by setup()' },
      {},
    },
  },
})

T["load-time"]["%s"] = function(_, rel, lines, want)
  eq(broken(rel, lines), want)
end

T["sync-wait"] = MiniTest.new_set({
  parametrize = {
    { "a system wait", "lua/duet/review/source.lua", { "local r = vim.system(cmd):wait()" }, { "1 sync-wait" } },
    {
      "a wait on the next line",
      "lua/duet/watch.lua",
      { "local r = vim.system(cmd)", "  :wait(ms)" },
      { "2 sync-wait" },
    },
    { "vim.fn.system", "lua/duet/util.lua", { 'local out = vim.fn.system({ "git" })' }, { "1 sync-wait" } },
    { "systemlist", "lua/duet/util.lua", { "local out = vim.fn.systemlist(cmd)" }, { "1 sync-wait" } },
    { "fn.system", "lua/duet/util.lua", { "local out = fn.system(cmd)" }, { "1 sync-wait" } },
    { "io.popen", "lua/duet/util.lua", { 'local out = io.popen("git status"):read("*a")' }, { "1 sync-wait" } },
    { "os.execute", "lua/duet/util.lua", { 'os.execute("git fetch")' }, { "1 sync-wait" } },
    { "jobwait", "lua/duet/terminal/windows.lua", { "vim.fn.jobwait({ job }, ms)" }, { "1 sync-wait" } },
    { "a system call with a callback", "lua/duet/review/source.lua", { "vim.system(cmd, opts, function(res)" }, {} },
    { "vim.wait", "bridge/rpc.lua", { "vim.wait(ms, function() return done end)" }, {} },
    { "a health check", "lua/duet/health.lua", { "local r = vim.system(cmd):wait(ms)" }, {} },
    { "the exec wait", "lua/duet/terminal/exec.lua", { "local r = vim.system(cmd):wait(ms)" }, {} },
    { "the health probe", "lua/duet/agents/probe.lua", { "local r = vim.system(cmd):wait(ms)" }, { "1 sync-wait" } },
    { "a wait in a comment", "lua/duet/terminal/exec.lua", { "-- SystemObj:wait() would wait again" }, {} },
    {
      "a marked line",
      "lua/duet/agents/claude.lua",
      { "return vim.system(argv):wait(ms) -- convention-ok: sync-wait: health" },
      {},
    },
  },
})

T["sync-wait"]["%s"] = function(_, rel, lines, want)
  eq(broken(rel, lines), want)
end

T["violations() names the file, the line and the rule"] = function()
  eq(violations("lua/duet/send.lua", { "local x = 1", 'if agent.name == "claude" then' }), {
    "lua/duet/send.lua:2: agent-name: a branch on agent.name: branch on agent.capabilities",
  })
end

T["every built-in section has its header"] = function()
  local missing = {}
  for rel, header in pairs(BUILTIN_SECTIONS) do
    local seen = false
    for _, line in ipairs(vim.fn.readfile(ROOT .. "/" .. rel)) do
      seen = seen or line:find(header) ~= nil
    end
    if not seen then
      table.insert(missing, rel)
    end
  end
  eq(missing, {})
end

T["the built-in adapters are known"] = function()
  eq(vim.tbl_contains(ADAPTERS, "claude"), true)
  eq(vim.tbl_contains(ADAPTERS, "codex"), true)
  eq(vim.tbl_contains(ADAPTERS, "copilot"), true)
  eq(vim.tbl_contains(ADAPTERS, "opencode"), true)
  eq(vim.tbl_contains(ADAPTERS, "pi"), true)
  eq(vim.tbl_contains(ADAPTERS, "kiro"), true)
  eq(vim.tbl_contains(ADAPTERS, "init"), false)
  eq(vim.tbl_contains(ADAPTERS, "probe"), false)
end

T["the plugin's sources follow the conventions"] = function()
  local files = vim.fn.globpath(ROOT, "{lua,bridge,plugin}/**/*.lua", true, true)
  local found = {}
  -- The scan runs no counted file: off the coverage line hook, it takes seconds, not minutes.
  linecov.paused(function()
    for _, file in ipairs(files) do
      local rel = vim.fs.normalize(file):sub(#ROOT + 2)
      vim.list_extend(found, violations(rel, vim.fn.readfile(file)))
    end
  end)
  eq(#files > 20, true)
  eq(found, {})
end

return T
