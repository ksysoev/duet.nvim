-- Acceptance tests of duet's foundation (issue #100): plugin startup and lazy loading,
-- :Duet without setup(), setup() called again or with bad options, the :Duet dispatcher
-- (unknown subcommands, completion, subcommands registered at runtime), the log file and
-- its level, and :checkhealth duet with a check registered at runtime. Completion is read
-- from the command line as the user types it. A "bare" child is a user's Neovim with the
-- plugin on 'runtimepath' and nothing else; its agent is a `claude` on PATH that runs the
-- fake agent in its Claude-like mode (e.claude_on_path).
--
-- Criterion 5 (`:Duet` with no arguments toggles the agent terminal) is covered by
-- tests/e2e/test_terminal.lua, ":Duet toggles".

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local ERROR, WARN = vim.log.levels.ERROR, vim.log.levels.WARN

local T = MiniTest.new_set()

---Names of the duet modules loaded in the child, sorted.
---@param child table
---@return string[]
local function loaded_modules(child)
  local names = child.lua_get([[vim.tbl_filter(function(name)
    return name == "duet" or vim.startswith(name, "duet.")
  end, vim.tbl_keys(package.loaded))]])
  table.sort(names)
  return names
end

---Notifications at WARN level or above.
---@param child table
---@return { msg: string, level: integer }[]
local function problems(child)
  return vim.tbl_filter(function(note)
    return note.level >= WARN
  end, e.notes(child))
end

---Type `keys` on the command line (from Normal mode), wait until the command line is `want`
---(trailing spaces left out), then leave it with <Esc>. Fails the case with the command line
---it shows if it isn't `want` in time.
---@param child table
---@param keys string e.g. "Duet <C-a>"
---@param want string e.g. "Duet ask close open"
local function expect_cmdline(child, keys, want)
  e.type(child, ":" .. keys)
  local line
  h.wait(function()
    line = vim.trim(child.fn.getcmdline())
    return line == want
  end, e.TIMEOUT)
  e.type(child, "<Esc>")
  eq(line, want)
  e.wait_for_mode(child, "n")
end

---Run `:checkhealth duet` and return the report's text.
---@param child table
---@return string
local function checkhealth(child)
  e.cmd(child, "checkhealth duet")
  return table.concat(child.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
end

---Check that `report` has each of `needles`; fails the case with the report if not.
---@param report string
---@param needles string[]
local function expect_report(report, needles)
  for _, needle in ipairs(needles) do
    if not report:find(needle, 1, true) then
      error(("the report does not have %q:\n%s"):format(needle, report), 2)
    end
  end
end

---Run setup() in the child with `opts` as given, without the fake agent added.
---@param child table
---@param opts table
---@return { ok: boolean, err: string|nil }
local function setup(child, opts)
  local result = child.lua(
    [[
    local ok, err = require("duet").setup(...)
    return { ok = ok == true, err = err or vim.NIL }
  ]],
    { opts }
  )
  if result.err == vim.NIL then
    result.err = nil
  end
  return result
end

---Open the agent with `:Duet` and wait until it is ready.
---@param child table
local function open(child)
  e.cmd(child, "Duet")
  e.wait_for_event(child, "ready")
end

---The current tab's single floating window, when it is the agent's terminal.
---@param child table
---@return boolean
local function agent_in_float(child)
  local layout = e.layout(child)
  return #layout.floats == 1 and layout.floats[1].duet
end

-- Criteria 1, 2, 10 and 11: a user's Neovim with only the plugin -----------------------

local bare, bare_child = e.new_set({ bare = true })
T["without setup()"] = bare

-- Criterion 1
bare["defines :Duet and loads no duet module until it is used"] = function()
  eq(bare_child.fn.exists(":Duet"), 2)
  -- Let the callbacks scheduled at startup run first, so a deferred require would show.
  bare_child.lua("vim.schedule(function() _G.ticked = true end)")
  h.wait(function()
    return bare_child.lua_get("_G.ticked") == true
  end)
  eq(loaded_modules(bare_child), {})
  e.cmd(bare_child, "Duet nosuch")
  eq(vim.tbl_contains(loaded_modules(bare_child), "duet.commands"), true)
end

-- Criterion 2
bare[":Duet opens the default agent"] = function()
  e.claude_on_path(bare_child)
  e.cmd(bare_child, "Duet")
  e.wait_for_event(bare_child, "ready")
  e.wait_for_terminal(bare_child, "⏵⏵ auto mode on")
  local session = assert(e.session(bare_child))
  eq({ session.agent, session.visible }, { "claude", true })
  -- The agent that runs is the `claude` on PATH.
  e.wait_for_info(bare_child)
  eq(problems(bare_child), {})
end

-- Criterion 10
bare[":checkhealth duet reports the core, the links and the agent"] = function()
  local path = e.claude_on_path(bare_child)
  eq(setup(bare_child, { agent = "claude", nosuch = 1 }), { ok = true })
  local version = bare_child.lua_get("tostring(vim.version())")
  local report = checkhealth(bare_child)
  -- Whether claude is signed in, never the account it is signed in with.
  eq(report:find("user@example.com", 1, true), nil)
  expect_report(report, {
    "OK Neovim " .. version,
    "OK git found on PATH",
    "OK config is valid",
    "WARNING unknown option(s): nosuch",
    "log file: " .. vim.fs.joinpath(bare_child.log_dir, "duet.log"),
    "OK MCP bridge: " .. vim.fs.normalize(vim.fn.fnamemodify("bridge/mcp.lua", ":p")),
    "OK <C-LeftMouse> opens links ('mouse' is ",
    "OK claude (default): `claude` → " .. path,
    "OK claude version: " .. e.CLAUDE_VERSION,
    "OK claude: signed in (claude.ai)",
  })
end

bare[":checkhealth duet reports a missing agent command as an error"] = function()
  local cmd = { "duet-no-such-agent" }
  eq(setup(bare_child, { agent = "claude", agents = { claude = { cmd = cmd } } }), { ok = true })
  expect_report(checkhealth(bare_child), {
    "OK config is valid",
    "ERROR claude (default): `duet-no-such-agent` not found on PATH",
  })
end

-- Criterion 11
bare[":checkhealth duet shows a check registered at runtime"] = function()
  bare_child.lua([[
    require("duet.health").register("e2e custom", function()
      vim.health.ok("custom check ran")
    end)
  ]])
  local report = checkhealth(bare_child)
  expect_report(report, { "OK Neovim ", "OK custom check ran" })
  -- A section of its own, after the built-in ones.
  local lines = vim.split(report, "\n")
  local function section(name)
    for i, line in ipairs(lines) do
      if vim.startswith(line, name .. " ") or line == name then
        return i
      end
    end
    return nil
  end
  local custom, links = section("e2e custom"), section("links")
  eq({ custom ~= nil, links ~= nil }, { true, true })
  eq(custom > links, true)
end

-- Criteria 3, 4, 6, 7 and 8: duet set up with the fake agent ---------------------------

local fake, child = e.new_set()
T["with setup()"] = fake

-- Criterion 3

local again = MiniTest.new_set()
fake["setup() again"] = again

again["applies the second call's options: tables merge deeply, lists replace"] = function()
  e.setup(child, { terminal = { layout = "float" }, prompts = { mine = "Mine" } })
  e.setup(child, {
    terminal = { split = { width = 50 } },
    prompts = { other = "Other {file}" },
    links = { replace_filetypes = { "mydash" } },
  })
  -- The user's prompts merge with the defaults; the first call's are gone.
  expect_cmdline(child, "Duet ask <C-a>", "Duet ask critique explain fix other")
  -- A list replaces the default one instead of merging by index.
  eq(child.lua_get("require('duet.config').get().links.replace_filetypes"), { "mydash" })
  -- The default layout again (no float), with the split's width from the second call.
  open(child)
  local layout = e.layout(child)
  eq(layout.floats, {})
  eq(layout.layout[1], "row")
  local wins = layout.layout[2]
  eq({ #wins, wins[2][2].duet, wins[2][2].width }, { 2, true, 50 })
  eq(problems(child), {})
end

-- Criterion 4

local bad = MiniTest.new_set()
fake["setup() with bad options"] = bad

bad["an invalid value keeps the previous config and shows an error"] = function()
  eq(setup(child, { agent = "fake", terminal = { layout = "float" } }), { ok = true })
  local result = setup(child, { agent = "fake", terminal = { layout = "nope" } })
  eq(result.ok, false)
  eq(vim.startswith(result.err, "terminal.layout"), true)
  local notes = e.notes(child)
  eq(#notes, 1)
  eq(notes[1].level, ERROR)
  eq(vim.startswith(notes[1].msg, "[duet] invalid config: terminal.layout"), true)
  open(child)
  eq(agent_in_float(child), true)
end

bad["an unknown key gives one warning and the rest applies"] = function()
  eq(setup(child, { agent = "fake", nosuch = 1, terminal = { layout = "float" } }), { ok = true })
  eq(e.notes(child), { { msg = "[duet] unknown option(s): nosuch", level = WARN } })
  open(child)
  eq(agent_in_float(child), true)
  eq(#e.notes(child), 1)
end

-- Issue #13: an agent whose adapter has no MCP gets no agent → editor tools, and the health
-- report says so.
fake[":checkhealth duet reports the features an agent without MCP goes without"] = function()
  expect_report(checkhealth(child), {
    "OK fake (default): ",
    "fake: not supported, so disabled: agent → editor tools (MCP), plan review, system prompt",
  })
end

-- Criterion 6

local dispatcher = MiniTest.new_set()
fake[":Duet dispatcher"] = dispatcher

dispatcher["an unknown subcommand shows an error with the available ones"] = function()
  e.cmd(child, "Duet nosuch")
  eq(e.notes(child), {
    {
      msg = "[duet] unknown subcommand 'nosuch'. Available: annotate, ask, close, explain, history, info, note, open, question, restart, review, send, toggle",
      level = ERROR,
    },
  })
  eq(e.session(child), nil)
end

-- Issue #437: the diff subcommand is gone (:Duet review takes its arguments).
dispatcher["the removed diff subcommand is unknown, and <Tab> does not offer it"] = function()
  local removed = "diff"
  e.cmd(child, "Duet " .. removed .. " HEAD~1 HEAD")
  eq(#e.notes(child), 1)
  eq(e.notes(child)[1].level, ERROR)
  eq(e.notes(child)[1].msg:find("[duet] unknown subcommand 'diff'. Available: ", 1, true), 1)
  eq(child.lua("return #vim.api.nvim_list_tabpages()"), 1)
  eq(vim.tbl_contains(child.fn.getcompletion("Duet ", "cmdline"), removed), false)
  eq(child.fn.getcompletion("Duet d", "cmdline"), {})
end

-- Criterion 7

dispatcher["completes subcommands, agent names and prompt names"] = function()
  e.setup(child, { prompts = { mine = "Mine {file}" } })
  expect_cmdline(
    child,
    "Duet <C-a>",
    "Duet annotate ask close explain history info note open question restart review send toggle"
  )
  expect_cmdline(child, "Duet o<Tab>", "Duet open")
  expect_cmdline(child, "Duet open <C-a>", "Duet open claude codex copilot fake kiro opencode pi")
  expect_cmdline(child, "Duet open f<Tab>", "Duet open fake")
  expect_cmdline(child, "Duet ask <C-a>", "Duet ask critique explain fix mine")
  expect_cmdline(child, "Duet ask m<Tab>", "Duet ask mine")
end

-- Criterion 8

dispatcher["runs a subcommand registered at runtime, with its range, ! and completion"] = function()
  child.lua([[
    _G.calls = {}
    require("duet.commands").register("hello", {
      desc = "A subcommand of the test",
      impl = function(args, opts)
        table.insert(_G.calls, {
          args = args,
          range = opts.range,
          line1 = opts.line1,
          line2 = opts.line2,
          bang = opts.bang,
          rest = opts.rest,
        })
      end,
      complete = function(arglead)
        return vim.tbl_filter(function(word)
          return vim.startswith(word, arglead)
        end, { "alpha", "beta" })
      end,
    })
  ]])
  e.write_file(child, "a.txt", e.numbered(5))
  e.cmd(child, "edit a.txt")
  e.cmd(child, "2,4Duet! hello a  b")
  e.cmd(child, "Duet hello")
  eq(child.lua_get("_G.calls"), {
    { args = { "a", "b" }, range = 2, line1 = 2, line2 = 4, bang = true, rest = "a  b" },
    { args = {}, range = 0, line1 = 1, line2 = 1, bang = false, rest = "" },
  })
  expect_cmdline(child, "Duet hel<Tab>", "Duet hello")
  expect_cmdline(child, "Duet hello <C-a>", "Duet hello alpha beta")
  expect_cmdline(child, "Duet hello b<Tab>", "Duet hello beta")
  eq(e.notes(child), {})
end

-- Criterion 9 -------------------------------------------------------------------------

---The DEBUG lines of the child's duet.log ({} without the file).
---@param log_child table
---@return string[]
local function debug_lines(log_child)
  local file = io.open(vim.fs.joinpath(log_child.log_dir, "duet.log"), "rb")
  if not file then
    return {}
  end
  local text = file:read("*a")
  file:close()
  return vim.tbl_filter(function(line)
    return line:find(" DEBUG [parent] ", 1, true) ~= nil
  end, vim.split(text, "\n", { trimempty = true }))
end

-- $DUET_LOG_LEVEL is "" when not set: an empty value is no level, so the option applies.
local log_cases = {
  { name = "log_level = 'debug' writes debug lines", env = "", log_level = "debug", debug = true },
  { name = "the default level writes no debug line", env = "", debug = false },
  { name = "$DUET_LOG_LEVEL=debug overrides log_level = 'error'", env = "debug", log_level = "error", debug = true },
  { name = "$DUET_LOG_LEVEL=error overrides log_level = 'debug'", env = "error", log_level = "debug", debug = false },
}

T["log file"] = MiniTest.new_set()
for _, case in ipairs(log_cases) do
  local set, log_child = e.new_set({
    env = { DUET_LOG_LEVEL = case.env },
    config = case.log_level and { log_level = case.log_level } or nil,
  })
  T["log file"][case.name] = set
  set["opening the agent"] = function()
    open(log_child)
    local lines = debug_lines(log_child)
    if case.debug then
      local started = vim.tbl_filter(function(line)
        return line:find("started", 1, true) ~= nil
      end, lines)
      eq(#started > 0, true)
    else
      eq(lines, {})
    end
  end
end

return T
