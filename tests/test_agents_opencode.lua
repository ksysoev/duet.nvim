local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local captures = dofile("tests/captures/load.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set({
  hooks = {
    pre_case = h.reset_modules,
  },
})

local RUN = "/run/duet/s1"
local PROMPT_FILE = RUN .. "/system-prompt.md"

local function opencode()
  return assert(require("duet.agents").get("opencode"))
end

local function spec(extra)
  return vim.tbl_extend("force", { cwd = "/work", session_id = "s1", run_dir = RUN }, extra or {})
end

local MCP = { name = "duet", command = { "/bin/nvim", "-l", "/p/bridge/mcp.lua" }, env = { NVIM = "/s.sock" } }

---duet's server entry of MCP above, with `extra` over it.
local function server(extra)
  return vim.tbl_extend("force", {
    type = "local",
    command = { "/bin/nvim", "-l", "/p/bridge/mcp.lua" },
    environment = { NVIM = "/s.sock" },
    enabled = true,
  }, extra or {})
end

---The plan's OPENCODE_CONFIG_CONTENT, decoded (nil without one).
local function content(plan)
  local value = (plan.env or {}).OPENCODE_CONFIG_CONTENT
  return value and vim.json.decode(value) or nil
end

---The plan's OPENCODE_CONFIG_CONTENT as it is (it must have one).
---@param plan duet.LaunchPlan
---@return string
local function raw(plan)
  local value = (plan.env or {}).OPENCODE_CONFIG_CONTENT
  assert(type(value) == "string", "no OPENCODE_CONFIG_CONTENT")
  return value
end

T["launch()"] = MiniTest.new_set()

local launch_cases = {
  { name = "nothing offered: no config", spec = {}, config = nil, files = {} },
  {
    name = "an mcp server",
    spec = { mcp = MCP },
    config = { mcp = { duet = server() } },
    files = {},
  },
  {
    name = "an mcp server with a tool timeout, in ms",
    spec = { mcp = MCP, tool_timeout_ms = 3600000 },
    config = { mcp = { duet = server({ timeout = 3600000 }) } },
    files = {},
  },
  { name = "a tool timeout without mcp: nothing", spec = { tool_timeout_ms = 1000 }, config = nil, files = {} },
  {
    name = "the system prompt: a file in the run dir, in instructions",
    spec = { system_prompt = 'Use duet.\nCall "open_file".' },
    config = { instructions = { PROMPT_FILE } },
    files = { { path = PROMPT_FILE, content = 'Use duet.\nCall "open_file".' } },
  },
  {
    name = "everything, with the user's args after cmd and their env",
    opts = { args = { "--model", "x/y" }, env = { EXTRA = "1" } },
    spec = { mcp = MCP, system_prompt = "hi", tool_timeout_ms = 1000 },
    argv = { "opencode", "--model", "x/y" },
    env = { EXTRA = "1" },
    config = { mcp = { duet = server({ timeout = 1000 }) }, instructions = { PROMPT_FILE } },
    files = { { path = PROMPT_FILE, content = "hi" } },
  },
  {
    name = "a wrapper cmd",
    opts = { cmd = { "npx", "opencode-ai" } },
    spec = { mcp = MCP },
    argv = { "npx", "opencode-ai" },
    config = { mcp = { duet = server() } },
    files = {},
  },
}

for _, case in ipairs(launch_cases) do
  T["launch()"][case.name] = function()
    require("duet.config").setup({ agents = { opencode = case.opts } })
    local plan = opencode():launch(spec(case.spec))
    eq(plan.argv, case.argv or { "opencode" })
    eq(content(plan), case.config)
    local env = vim.deepcopy(plan.env)
    env.OPENCODE_CONFIG_CONTENT = nil
    eq(env, case.env or {})
    eq(plan.files, case.files)
  end
end

T["launch()"]["gives an empty environment as an object"] = function()
  local plan = opencode():launch(spec({ mcp = vim.tbl_extend("force", MCP, { env = {} }) }))
  eq(raw(plan):find('"environment":{}', 1, true) ~= nil, true)
end

T["launch()"]["the user's OPENCODE_CONFIG_CONTENT"] = MiniTest.new_set()

local user_cases = {
  {
    name = "keeps their other keys",
    user = '{"model":"anthropic/x","share":"disabled"}',
    spec = { mcp = MCP },
    config = { model = "anthropic/x", share = "disabled", mcp = { duet = server() } },
  },
  {
    name = "keeps their MCP servers",
    user = '{"mcp":{"other":{"type":"remote","url":"https://x"}}}',
    spec = { mcp = MCP },
    config = { mcp = { other = { type = "remote", url = "https://x" }, duet = server() } },
  },
  {
    name = "replaces their server named like duet's",
    user = '{"mcp":{"duet":{"type":"local","command":["mine"]}}}',
    spec = { mcp = MCP },
    config = { mcp = { duet = server() } },
  },
  {
    name = "puts their instructions, a string, before duet's",
    user = '{"instructions":"mine.md"}',
    spec = { system_prompt = "hi" },
    config = { instructions = { "mine.md", PROMPT_FILE } },
  },
  {
    name = "puts their instructions, a list, before duet's",
    user = '{"instructions":["a.md","b.md"]}',
    spec = { system_prompt = "hi" },
    config = { instructions = { "a.md", "b.md", PROMPT_FILE } },
  },
  {
    name = "takes null as none",
    user = '{"mcp":null,"instructions":null}',
    spec = { mcp = MCP, system_prompt = "hi" },
    config = { mcp = { duet = server() }, instructions = { PROMPT_FILE } },
  },
  {
    name = "is passed as it is when duet offers nothing",
    user = "{ // mine\n}",
    spec = {},
    raw = "{ // mine\n}",
  },
  {
    name = "is replaced when blank",
    user = "  ",
    spec = { mcp = MCP },
    config = { mcp = { duet = server() } },
  },
}

for _, case in ipairs(user_cases) do
  T["launch()"]["the user's OPENCODE_CONFIG_CONTENT"][case.name] = function()
    require("duet.config").setup({ agents = { opencode = { env = { OPENCODE_CONFIG_CONTENT = case.user } } } })
    local plan = opencode():launch(spec(case.spec))
    if case.raw then
      eq(plan.env.OPENCODE_CONFIG_CONTENT, case.raw)
    else
      eq(content(plan), case.config)
    end
  end
end

T["launch()"]["the user's OPENCODE_CONFIG_CONTENT"]["keeps an empty object and null as they were"] = function()
  require("duet.config").setup({
    agents = { opencode = { env = { OPENCODE_CONFIG_CONTENT = '{"provider":{},"x":null}' } } },
  })
  local plan = opencode():launch(spec({ mcp = MCP }))
  local text = raw(plan)
  eq(text:find('"provider":{}', 1, true) ~= nil, true)
  eq(text:find('"x":null', 1, true) ~= nil, true)
end

T["launch()"]["refuses a user config duet cannot merge"] = MiniTest.new_set({
  parametrize = {
    {
      "JSONC",
      '{"model":"x" // mine\n}',
      "^opencode: agents%.opencode%.env%.OPENCODE_CONFIG_CONTENT is not valid JSON %(comments are not allowed%): ",
    },
    { "an array", '["x"]', "^opencode: agents%.opencode%.env%.OPENCODE_CONFIG_CONTENT is not a JSON object$" },
    { "a string", '"x"', "^opencode: agents%.opencode%.env%.OPENCODE_CONFIG_CONTENT is not a JSON object$" },
    {
      "mcp not an object",
      '{"mcp":["x"]}',
      "^opencode: agents%.opencode%.env%.OPENCODE_CONFIG_CONTENT: `mcp` is not an object$",
    },
    {
      "instructions not a list",
      '{"instructions":{"a":1}}',
      "^opencode: agents%.opencode%.env%.OPENCODE_CONFIG_CONTENT: `instructions` is not a string or a list$",
    },
    {
      "not UTF-8",
      '{"model":"\255"}',
      "^opencode: agents%.opencode%.env%.OPENCODE_CONFIG_CONTENT is not valid UTF%-8, which JSON must be$",
    },
  },
})

T["launch()"]["refuses a user config duet cannot merge"]["works"] = function(_, user, pattern)
  require("duet.config").setup({ agents = { opencode = { env = { OPENCODE_CONFIG_CONTENT = user } } } })
  local ok, err = pcall(opencode().launch, opencode(), spec({ mcp = MCP, system_prompt = "hi" }))
  eq(ok, false)
  eq(tostring(err):find(pattern) ~= nil, true)
  -- duet.launch reports it, and writes nothing.
  local run_dir = vim.fs.joinpath(require("duet.launch").run_root(), "user-" .. vim.fn.rand())
  local s = vim.tbl_extend("force", spec({ mcp = MCP, system_prompt = "hi" }), { run_dir = run_dir })
  local plan, perr = require("duet.launch").prepare(opencode(), s)
  eq(plan, nil)
  eq(perr, "launch: adapter error: " .. err)
  eq(vim.uv.fs_stat(run_dir), nil)
end

T["launch()"]["refuses a value that is not UTF-8"] = MiniTest.new_set({
  parametrize = {
    {
      "a bridge path",
      { mcp = vim.tbl_extend("force", MCP, { command = { "/bin/nvim", "-l", "/caf\233/bridge/mcp.lua" } }) },
      "opencode: cannot pass '/caf\239\191\189/bridge/mcp.lua': it is not valid UTF-8, which JSON must be",
    },
    {
      "an env value",
      { mcp = vim.tbl_extend("force", MCP, { env = { NVIM = "/tmp/\255.sock" } }) },
      "opencode: cannot pass '/tmp/\239\191\189.sock': it is not valid UTF-8, which JSON must be",
    },
    {
      "the run dir, in instructions",
      { run_dir = "/run/\255", system_prompt = "hi" },
      "opencode: cannot pass '/run/\239\191\189/system-prompt.md': it is not valid UTF-8, which JSON must be",
    },
  },
})

T["launch()"]["refuses a value that is not UTF-8"]["works"] = function(_, extra, want)
  local ok, err = pcall(opencode().launch, opencode(), spec(extra))
  eq({ ok, err }, { false, want })
end

T["launch()"]["writes every file in the run dir"] = function()
  local plan = opencode():launch(spec({ mcp = MCP, system_prompt = "hi" }))
  for _, file in ipairs(plan.files) do
    eq(vim.startswith(file.path, RUN .. "/"), true)
  end
  for _, path in ipairs(content(plan).instructions) do
    eq(vim.startswith(path, RUN .. "/"), true)
  end
end

T["launch()"]["does no I/O"] = function()
  local run_dir = vim.fn.tempname()
  opencode():launch({ cwd = "/w", session_id = "s", run_dir = run_dir, mcp = MCP, system_prompt = "x" })
  eq(vim.uv.fs_stat(run_dir), nil)
end

T["launch()"]["requires run_dir"] = function()
  MiniTest.expect.error(function()
    ---@diagnostic disable-next-line: missing-fields -- no run_dir, on purpose
    opencode():launch({ cwd = "/w", session_id = "s" })
  end)
end

T["launch()"]["gets what duet.launch offers an opencode session"] = function()
  local launch = require("duet.launch")
  local s = launch.spec(opencode(), assert(launch.options(opencode(), "s1", "/work")))
  eq(s.hooks, nil)
  eq(s.skills, nil)
  local plan = opencode():launch(s)
  local config = assert(content(plan))
  eq(config.mcp.duet.command, s.mcp.command)
  eq(config.mcp.duet.timeout, s.tool_timeout_ms)
  eq(config.instructions, { vim.fs.joinpath(s.run_dir, "system-prompt.md") })
  eq(plan.files, { { path = config.instructions[1], content = s.system_prompt } })
end

T["format_ref()"] = MiniTest.new_set({
  parametrize = {
    { "file", { path = "src/a.lua" }, "src/a.lua" },
    { "one line", { path = "src/a.lua", range = { 7, 7 } }, "src/a.lua (line 7)" },
    { "lines", { path = "src/a.lua", range = { 10, 20 } }, "src/a.lua (lines 10-20)" },
    { "path with a space", { path = "docs/my notes.md", range = { 3, 5 } }, "docs/my notes.md (lines 3-5)" },
  },
})

T["format_ref()"]["works"] = function(_, args, want)
  eq(opencode():format_ref(args.path, args.range), want)
end

T["format_ref()"]["is what a {file} placeholder gives"] = function()
  local ctx = { agent = opencode(), cwd = "/work" }
  eq(require("duet.context").ref(ctx, "/work/src/a.lua", { 2, 4 }), "src/a.lua (lines 2-4)")
end

T["parse_version()"] = MiniTest.new_set({
  parametrize = {
    { "v1", "1.19.6\n", "1.19.6" },
    { "v2", "opencode v2.5.1\n", "v2.5.1" },
    { "v2 with colour", "\27[1mopencode\27[0m v2.5.1\27[0m\n", "v2.5.1" },
    { "blank lines first", "\n  \n1.2.3\n", "1.2.3" },
    { "nothing", "  \n", nil },
  },
})

T["parse_version()"]["works"] = function(_, output, want)
  eq(require("duet.agents.opencode").parse_version(output), want)
end

T["health()"] = MiniTest.new_set()

---Run the adapter's health() with `cmd` a script of `lines` (after the shebang) and the adapter's
---`env`; give its reports as "<kind>: <message>", and their advice by index.
---@param lines string[]
---@param env? table<string, string>
---@param editor? string the editor's OPENCODE_CONFIG_CONTENT while it runs
---@return string[] reports
---@return table<integer, any> advice
local function health_reports(lines, env, editor)
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  local script = dir .. "/opencode"
  vim.fn.writefile(vim.list_extend({ "#!/bin/sh" }, lines), script)
  vim.uv.fs_chmod(script, tonumber("755", 8))
  require("duet.config").setup({ agents = { opencode = { cmd = { script }, env = env } } })
  local reports, advice = {}, {}
  local saved = { ok = vim.health.ok, warn = vim.health.warn, info = vim.health.info, error = vim.health.error }
  for kind in pairs(saved) do
    vim.health[kind] = function(msg, adv)
      reports[#reports + 1] = kind .. ": " .. msg
      advice[#reports] = adv
    end
  end
  local before = vim.env.OPENCODE_CONFIG_CONTENT
  vim.env.OPENCODE_CONFIG_CONTENT = editor
  local ok, err = pcall(opencode().health, opencode())
  vim.env.OPENCODE_CONFIG_CONTENT = before
  for kind, fn in pairs(saved) do
    vim.health[kind] = fn
  end
  vim.fn.delete(dir, "rf")
  eq({ ok, err }, { true, nil })
  return reports, advice
end

T["health()"]["reports the version of v1, with the adapter's env"] = function()
  eq(health_reports({ 'echo "$FAKE_VERSION"' }, { FAKE_VERSION = "1.19.6" }), { "ok: opencode version: 1.19.6" })
end

T["health()"]["reports the version of v2, without its escapes"] = function()
  eq(health_reports({ [[printf '\033[1mopencode\033[0m v2.5.1\n']] }), { "ok: opencode version: v2.5.1" })
end

T["health()"]["warns when the version check fails"] = function()
  local reports = health_reports({ "echo boom >&2; exit 3" })
  eq(#reports, 1)
  eq(reports[1]:find("^warn: .*/opencode %-%-version exited with 3: boom$") ~= nil, true)
end

T["health()"]["says a user config duet cannot merge is an error"] = function()
  local reports, advice = health_reports({ "echo 1.0.0" }, { OPENCODE_CONFIG_CONTENT = "[1]" })
  eq(reports, {
    "ok: opencode version: 1.0.0",
    "error: opencode: agents.opencode.env.OPENCODE_CONFIG_CONTENT is not a JSON object",
  })
  eq(type(advice[2]), "table")
end

T["health()"]["says a user config whose mcp duet cannot merge is an error"] = function()
  local reports = health_reports({ "echo 1.0.0" }, { OPENCODE_CONFIG_CONTENT = '{"mcp":[]}' })
  eq(reports, {
    "ok: opencode version: 1.0.0",
    "error: opencode: agents.opencode.env.OPENCODE_CONFIG_CONTENT: `mcp` is not an object",
  })
end

T["health()"]["says nothing of a user config duet can merge"] = function()
  eq(health_reports({ "echo 1.0.0" }, { OPENCODE_CONFIG_CONTENT = '{"model":"x"}' }, '{"a":1}'), {
    "ok: opencode version: 1.0.0",
  })
end

T["health()"]["warns that duet replaces a config only in the editor's environment"] = function()
  local reports, advice = health_reports({ "echo 1.0.0" }, nil, '{"model":"x"}')
  eq(reports, {
    "ok: opencode version: 1.0.0",
    "warn: OPENCODE_CONFIG_CONTENT is set in Neovim's environment: duet's own config replaces it in the sessions it starts",
  })
  eq(advice[2], { "Set it in agents.opencode.env.OPENCODE_CONFIG_CONTENT instead: duet merges that with its own" })
end

T["capabilities"] = function()
  local agent = opencode()
  eq(agent.capabilities.screen_busy, true)
  eq(require("duet.agents").reads_busy(agent), true)
end

-- Every capture: read_screen gives the input it shows (without the box's `┃` margin) and
-- whether a turn runs, or why the box is not live.
T["read_screen()"] = MiniTest.new_set()

---A capture's expected input without the box's margin: the indent, `┃` and the two spaces
---after it.
---@param input string
---@return string
local function unmargined(input)
  local rows = vim.split(input, "\n", { plain = true })
  for i, row in ipairs(rows) do
    rows[i] = row:gsub("^ *\226\148\131", ""):gsub("^  ?", "")
  end
  return table.concat(rows, "\n")
end

for _, capture in ipairs(captures.all("opencode")) do
  T["read_screen()"][capture.name] = function()
    if capture.ready and not capture.busy_given then
      error(capture.file .. ": a ready opencode capture needs a busy line")
    end
    local want = capture.ready
        and {
          ready = true,
          input = unmargined(assert(capture.input, "a ready capture has an input")),
          busy = capture.busy,
        }
      or { ready = false, reason = capture.reason }
    eq(opencode():read_screen(capture.lines), want)
  end
end

-- With 'ambiwidth' "double", `┃`, `╹` and `▀` take two columns each: the box is still read.
T["read_screen()"]["the sidebar with 'ambiwidth' double"] = function()
  local capture = captures.get("opencode", "real-1.19.6-wide-sidebar")
  local saved = vim.o.ambiwidth
  vim.o.ambiwidth = "double"
  local ok, state = pcall(opencode().read_screen, opencode(), capture.lines)
  vim.o.ambiwidth = saved
  eq(ok, true)
  eq({ state.ready, state.input, state.busy }, { true, "", false })
end

local B = "\226\148\131" -- ┃
local EDGE = "\226\149\185" .. ("\226\150\128"):rep(30) -- ╹ and 30 ▀: 31 cells
local HALVES = ("\226\150\128"):rep(6) -- ▀▀▀▀▀▀

---A box at `indent` holding `rows` (each `┃  <row>`, a blank one `┃`), its edge, and the footer
---`footer` (none when nil).
---@param indent string
---@param rows string[]
---@param footer? string
---@return string[]
local function box(indent, rows, footer)
  local lines = { indent .. B }
  for _, row in ipairs(rows) do
    lines[#lines + 1] = indent .. B .. (row == "" and "" or ("  " .. row))
  end
  vim.list_extend(lines, { indent .. B, indent .. B .. "  Build · Big Pickle OpenCode", indent .. EDGE })
  if footer then
    lines[#lines + 1] = footer
  end
  return lines
end

---`lines` after `above`.
---@param above string[]
---@param lines string[]
---@return string[]
local function after(above, lines)
  return vim.list_extend(vim.deepcopy(above), lines)
end

---A popup row at indent `  ` holding `text`, closed by a `┃` at the box's right end (33
---characters, as long as box()'s edge).
---@param text string
---@return string
local function popup(text)
  return "  " .. B .. text .. (" "):rep(29 - #text) .. B
end

local IDLE = "   ~/project:main          ctrl+p commands"

T["parse()"] = MiniTest.new_set()

local parse_cases = {
  { name = "no lines", lines = {}, want = { reason = "no input box on screen" } },
  { name = "only blank lines", lines = { "", "  " }, want = { reason = "no input box on screen" } },
  {
    name = "a box of one input row",
    lines = box("  ", { "hi" }, IDLE),
    want = { edge = 5, first = 2, last = 2, width = 33 },
  },
  {
    name = "the edge without a box above it",
    lines = { "", "  " .. EDGE, IDLE },
    want = { reason = "no input box on screen" },
  },
  {
    name = "a box of three rows: no input row",
    lines = { "  " .. B, "  " .. B, "  " .. B .. "  Build", "  " .. EDGE },
    want = { reason = "no input box on screen" },
  },
  {
    name = "a corner without a run is no edge",
    lines = { "  " .. B, "  " .. B .. "  hi", "  " .. B, "  " .. B .. "  Build", "  \226\149\185" },
    want = { reason = "no input box on screen" },
  },
  {
    name = "rows at another indent are not the box's",
    lines = { "  " .. B, "  " .. B .. "  hi", "   " .. B, "  " .. B .. "  Build", "  " .. EDGE },
    want = { reason = "no input box on screen" },
  },
  {
    name = "a row with no space after the bar is not the box's",
    lines = after({ "  " .. B .. "x" }, box("  ", { "hi" })),
    want = { edge = 6, first = 3, last = 3, width = 33 },
  },
  {
    name = "the popup's rows above the box are not its own",
    lines = after(
      { popup(" /agents      Switch agent"), popup(" /compact     Compact session") },
      box("  ", { "/" }, IDLE)
    ),
    want = { edge = 7, first = 4, last = 4, width = 33 },
  },
  {
    name = "an input row that ends in a bar short of the box's end is the box's",
    lines = box("  ", { "a " .. B }, IDLE),
    want = { edge = 5, first = 2, last = 2, width = 33 },
  },
  {
    name = "a cold start: the model row empty",
    lines = { "  " .. B, "  " .. B .. "  Ask anything", "  " .. B, "  " .. B, "  " .. EDGE, IDLE },
    want = { reason = "no model yet: starting up" },
  },
  {
    name = "a cold start: no provider selected",
    lines = {
      "  " .. B,
      "  " .. B .. "  Ask anything",
      "  " .. B,
      "  " .. B .. "  Build · No provider selected Connect a provider",
      "  " .. EDGE,
      IDLE,
    },
    want = { reason = "no provider selected" },
  },
  {
    name = "the sidebar's text right of an empty model row is not a model",
    lines = { "  " .. B, "  " .. B .. "  hi", "  " .. B, "  " .. B .. (" "):rep(40) .. "main", "  " .. EDGE },
    want = { reason = "no model yet: starting up" },
  },
  {
    name = "a transcript prompt above the box, a blank row between",
    lines = after({ "  " .. B, "  " .. B .. "  an earlier prompt", "  " .. B, "" }, box("  ", { "" }, IDLE)),
    want = { edge = 9, first = 6, last = 6, width = 33 },
  },
  {
    name = "a multi-line input with a blank row, in the first column",
    lines = box("", { "one", "", "three" }, IDLE),
    want = { edge = 7, first = 2, last = 4, width = 31 },
  },
  {
    name = "the sidebar's text after the edge",
    lines = box("  ", { "hi" }, IDLE),
    edit = function(lines)
      lines[5] = lines[5] .. "     ~/project:main"
    end,
    want = { edge = 5, first = 2, last = 2, width = 33 },
  },
  {
    name = "a dialog's title row in a session view, the box intact",
    lines = after({ "     a reply                 Sessions                     esc" }, box("  ", { "" }, IDLE)),
    want = { reason = "a dialog is open: Sessions" },
  },
  {
    name = "a dialog's title row over the transcript's text, trailing spaces",
    lines = after({ "     a reply   Select model    esc   " }, box("  ", { "" }, IDLE)),
    want = { reason = "a dialog is open: Select model" },
  },
  {
    name = "a dialog's title row over a transcript prompt's bar row, the box intact",
    lines = after(
      { "  " .. B, "  " .. B .. "  Use the bash tool    Select model        esc", "  " .. B, "" },
      box("  ", { "" }, IDLE)
    ),
    want = { reason = "a dialog is open: Select model" },
  },
  {
    name = "a later input row that ends in two spaces and esc is no title",
    lines = box("  ", { "first line", "then press  esc" }, IDLE),
    want = { edge = 6, first = 2, last = 3, width = 33 },
  },
  {
    name = "a row that ends in esc after one space is no title",
    lines = after({ "     to stop it, press esc" }, box("  ", { "" }, IDLE)),
    want = { edge = 6, first = 3, last = 3, width = 33 },
  },
  {
    name = "a row that is only esc is no title",
    lines = after({ "                    esc" }, box("  ", { "" }, IDLE)),
    want = { edge = 6, first = 3, last = 3, width = 33 },
  },
  {
    name = "input that ends in two spaces and esc is no title",
    lines = box("  ", { "press it  esc" }, IDLE),
    want = { edge = 5, first = 2, last = 2, width = 33 },
  },
  {
    name = "a broken edge: a dialog drawn over the box",
    lines = {
      "  " .. B,
      "  " .. B .. "  hi",
      "  " .. B,
      "  " .. B .. "  Buil",
      "  " .. EDGE .. "    Hide tips    " .. HALVES,
    },
    want = { reason = "a dialog is open" },
  },
  {
    name = "a permission request",
    lines = { "  " .. B, "  " .. B .. "  △ Permission required", "  " .. B .. "   Allow once   Reject" },
    want = { reason = "a permission request is open" },
  },
  {
    name = "a question",
    lines = { "  " .. B, "  " .. B .. "  Red or blue?", "  " .. B .. "  ↑↓ select  enter submit  esc dismiss" },
    want = { reason = "a question is open" },
  },
  {
    name = "a question's hint words outside a bar row",
    lines = { "     enter submit  esc dismiss" },
    want = { reason = "no input box on screen" },
  },
}

for _, case in ipairs(parse_cases) do
  T["parse()"][case.name] = function()
    local lines = vim.deepcopy(case.lines)
    if case.edit then
      case.edit(lines)
    end
    eq(require("duet.agents.opencode.screen").parse(lines), case.want)
  end
end

T["input()"] = MiniTest.new_set()

T["input()"]["drops the sidebar's text right of the box"] = function()
  local lines = box("  ", { "hi", "there" }, IDLE)
  lines[2] = lines[2] .. (" "):rep(40) .. "Context"
  lines[3] = lines[3] .. (" "):rep(40) .. "14,481 tokens"
  local screen = require("duet.agents.opencode.screen")
  eq(screen.input(lines, screen.parse(lines)), "hi\nthere")
end

T["input()"]["cuts a row of wide characters at the box's end"] = function()
  local lines = box("  ", { ("日"):rep(14) .. "x" }, IDLE)
  local screen = require("duet.agents.opencode.screen")
  -- 33 cells: the indent, the bar, two spaces and 14 wide characters; `x` is past the end.
  eq(screen.input(lines, screen.parse(lines)), ("日"):rep(14))
end

T["busy()"] = MiniTest.new_set()

local busy_cases = {
  { name = "an idle footer", footer = IDLE, want = false },
  {
    name = "the progress bar and esc interrupt",
    footer = "   ■■■■⬝⬝⬝⬝  esc interrupt     tab agents",
    want = true,
  },
  { name = "after one Esc", footer = "   ⬝⬝⬝⬝⬝⬝⬝⬝  esc again to interrupt", want = true },
  {
    name = "a remapped interrupt key: the progress bar",
    footer = "   ⬝⬝■■■■⬝⬝  ctrl+c interrupt",
    want = true,
  },
  { name = "another key's hint without the bar", footer = "   ctrl+c again to interrupt", want = true },
  { name = "no footer: the edge is the last row", want = nil },
  { name = "a blank row below the edge", footer = "   ", want = nil },
}

for _, case in ipairs(busy_cases) do
  T["busy()"][case.name] = function()
    local lines = box("  ", { "" }, case.footer)
    local screen = require("duet.agents.opencode.screen")
    eq(screen.busy(lines, screen.parse(lines)), case.want)
  end
end

T["read_screen()"]["gives the box's input and busy"] = function()
  local lines = box("  ", { "hi" }, "   ⬝⬝⬝⬝■■■■ esc interrupt")
  eq(opencode():read_screen(lines), { ready = true, input = "hi", busy = true })
end

return T
