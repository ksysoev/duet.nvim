local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local child = h.new_child()

local T = MiniTest.new_set()

-- Isolated children -------------------------------------------------------------

T["new_child()"] = MiniTest.new_set({ hooks = { pre_case = child.setup, post_once = child.stop } })

---@param path string
---@return string
local function real(path)
  return vim.uv.fs_realpath(path) or path
end

T["new_child()"]["puts stdpath() under the case dir"] = MiniTest.new_set({
  parametrize = { { "run" }, { "log" }, { "state" }, { "data" }, { "cache" }, { "config" } },
})

T["new_child()"]["puts stdpath() under the case dir"]["%s"] = function(name)
  local path = child.lua_get("vim.fn.stdpath(...)", { name })
  eq(vim.startswith(real(path), real(child.home) .. "/"), true)
end

T["new_child()"]["puts HOME under the case dir"] = MiniTest.new_set({
  parametrize = { { "$HOME", "vim.env.HOME" }, { "~", "vim.fn.expand('~')" } },
})

T["new_child()"]["puts HOME under the case dir"]["%s"] = function(_, expr)
  local path = child.lua_get(expr)
  eq(vim.startswith(real(path), real(child.home) .. "/"), true)
end

T["new_child()"]["leaves this process's environment as it was"] = function()
  local before = vim.fn.environ()
  child.setup()
  eq(vim.fn.environ(), before)
end

T["new_child()"]["gives each setup a new dir and removes the old one"] = function()
  local first = child.home
  child.setup()
  eq(first ~= child.home, true)
  eq(vim.uv.fs_stat(first), nil)
  eq(vim.uv.fs_stat(child.home) ~= nil, true)
end

T["new_child()"]["removes the case dir on stop"] = function()
  local dir = child.home
  child.stop()
  eq({ vim.uv.fs_stat(dir), child.home }, { nil, nil })
end

T["new_child()"]["lets env override the isolated paths"] = function()
  local state = h.tmp_dir()
  local other = h.new_child({ XDG_STATE_HOME = state })
  local ok, log = pcall(function()
    other.setup()
    return other.lua_get("vim.fn.stdpath('log')")
  end)
  other.stop()
  vim.fn.delete(state, "rf")
  assert(ok, log)
  eq(vim.startswith(real(log), state .. "/"), true)
end

T["new_child()"]["bootstraps the child-side helpers"] = function()
  child.lua("vim.notify('hello', vim.log.levels.WARN)")
  eq(child.lua_get("_G.notes"), { { msg = "hello", level = vim.log.levels.WARN } })
  eq(child.lua_get("_G.wait == h.wait"), true)
end

-- Child-side fixtures -----------------------------------------------------------

T["fake_agent()"] = MiniTest.new_set({ hooks = { pre_case = child.setup, post_once = child.stop } })

local fake_cases = {
  {
    name = "defaults",
    spec = { script = "cat" },
    want = {
      name = "fake",
      cmd = { "sh", "-c", "cat" },
      capabilities = { mcp = false, plan_hook = false, system_prompt = false, skills = false },
      plan = { argv = { "sh", "-c", "cat" }, env = {}, files = {} },
    },
  },
  {
    name = "cmd, env and files",
    spec = { name = "other", cmd = { "x", "y" }, env = { A = "1" }, files = { "mcp.json", "/abs/f" } },
    want = {
      name = "other",
      cmd = { "x", "y" },
      capabilities = { mcp = false, plan_hook = false, system_prompt = false, skills = false },
      plan = {
        argv = { "x", "y" },
        env = { A = "1" },
        files = {
          { path = "/run/dir/mcp.json", content = "content of mcp.json" },
          { path = "/abs/f", content = "content of /abs/f" },
        },
      },
    },
  },
  {
    name = "capabilities",
    spec = { cmd = { "sh" }, capabilities = { mcp = true, plan_hook = false, system_prompt = true } },
    want = {
      name = "fake",
      cmd = { "sh" },
      capabilities = { mcp = true, plan_hook = false, system_prompt = true },
      plan = { argv = { "sh" }, env = {}, files = {} },
    },
  },
}

for _, case in ipairs(fake_cases) do
  T["fake_agent()"][case.name] = function()
    local got = child.lua(
      [[
      h.fake_agent(...)
      local agent = require("duet.agents").get(select(1, ...).name or "fake")
      return {
        name = agent.name,
        cmd = agent.cmd,
        capabilities = agent.capabilities,
        plan = agent:launch({ cwd = "/", session_id = "1", run_dir = "/run/dir" }),
      }
    ]],
      { case.spec }
    )
    eq(got, case.want)
  end
end

T["fake_agent()"]["launches with the user's args and env, as adapters do"] = function()
  local got = child.lua([[
    h.fake_agent({ cmd = { "x" }, env = { A = "1", B = "2" } })
    require("duet").setup({ agents = { fake = { args = { "--flag" }, env = { B = "user", C = "3" } } } })
    local agent = require("duet.agents").get("fake")
    local plan = agent:launch({ cwd = "/", session_id = "1", run_dir = "/run/dir" })
    return { plan.argv, plan.env }
  ]])
  eq(got, { { "x", "--flag" }, { A = "1", B = "user", C = "3" } })
end

T["fake_agent()"]["passes launch and read_screen through"] = function()
  local got = child.lua([[
    h.fake_agent({
      cmd = { "sh" },
      launch = function() return { argv = { "custom" }, env = {}, files = {} } end,
      read_screen = function(_, lines) return { ready = lines[1] == "ready", input = lines[1] } end,
    })
    local agent = require("duet.agents").get("fake")
    return { agent:launch({}).argv, agent:read_screen({ "ready" }).ready, agent:read_screen({ "box" }).input }
  ]])
  eq(got, { { "custom" }, true, "box" })
end

T["terminal text"] = MiniTest.new_set({ hooks = { pre_case = child.setup, post_once = child.stop } })

T["terminal text"]["joins lines and waits for a needle"] = function()
  local got = child.lua([[
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "wrapped li", "ne here" })
    vim.defer_fn(function() vim.api.nvim_buf_set_lines(buf, -1, -1, false, { "late" }) end, 50)
    return { h.terminal_text(buf), h.wait_for_text(buf, "line here"), h.wait_for_text(buf, "late"),
      h.wait_for_text(buf, "never", 50) }
  ]])
  eq(got, { "wrapped line here", true, true, false })
end

-- The command-line window -------------------------------------------------------

T["leave_cmdwin()"] = MiniTest.new_set({ hooks = { pre_case = child.setup, post_once = child.stop } })

-- #273: a <C-c> typed while a vim.wait() runs in the child ends that wait (-2) and is taken by
-- it, so the command-line window stays open: the tests waited in the child for it to close.
-- leave_cmdwin() waits from here, so the window reads the key.
T["leave_cmdwin()"]["closes the window, with no wait in the child to take the key"] = function()
  local th = dofile("tests/terminal_helpers.lua")
  child.type_keys("q:")
  eq(child.fn.getcmdwintype(), ":")
  child.lua([[
    _G.waits = 0
    local wait = vim.wait
    vim.wait = function(...)
      _G.waits = _G.waits + 1
      return wait(...)
    end
  ]])
  eq(th.leave_cmdwin(child), true)
  eq(child.lua_get("_G.waits"), 0)
end

-- What the old way did when its wait ran before the key was read.
T["leave_cmdwin()"]["a wait in the child as <C-c> comes takes the key"] = function()
  child.type_keys("q:")
  eq(child.fn.getcmdwintype(), ":")
  child.lua_notify("_G.waiting = true; _G.waited = { vim.wait(h.timeout(200), function() return false end, 10) }")
  eq(
    vim.wait(h.timeout(), function()
      return child.lua_get("_G.waiting") == true
    end, 10),
    true
  )
  child.type_keys("<C-c>")
  eq(
    vim.wait(h.timeout(), function()
      return child.lua_get("_G.waited") ~= nil
    end, 10),
    true
  )
  eq({ child.lua_get("_G.waited"), child.fn.getcmdwintype() }, { { false, -2 }, ":" })
end

-- Mode changes ------------------------------------------------------------------

T["mode_becomes()"] = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.setup()
      child.cmd("vnew | terminal cat")
    end,
    post_once = child.stop,
  },
})

T["mode_becomes()"]["sees a mode change the child is late to make"] = function()
  child.lua_notify("vim.cmd.startinsert(); h.settle(100)")
  eq(h.mode_becomes(child, "t"), "t")
end

-- Why it polls from the runner (#842): the mode changes only once the wait is over. A wait in a
-- request of its own does the same when the child gets to it before its main loop.
T["mode_becomes()"]["a wait in the child holds the mode change back"] = function()
  child.lua([[
    vim.cmd.startinsert()
    _G.waited = wait(function() return vim.api.nvim_get_mode().mode == "t" end, 200)
  ]])
  eq(child.lua_get("_G.waited"), false)
  eq(h.mode_becomes(child, "t"), "t")
end

T["mode_becomes()"]["returns the mode the child has when the wait times out"] = function()
  child.cmd("startinsert")
  eq(h.mode_becomes(child, "t"), "t")
  eq(h.mode_becomes(child, "i", 50), "t")
end

-- Timeouts ----------------------------------------------------------------------

local timeout_cases = {
  { name = "default", scale = nil, ms = nil, want = 3000 },
  { name = "explicit ms", scale = nil, ms = 500, want = 500 },
  { name = "scaled default", scale = "2", ms = nil, want = 6000 },
  { name = "scaled ms", scale = "1.5", ms = 100, want = 150 },
  { name = "not a number", scale = "x", ms = 100, want = 100 },
  { name = "zero scale is ignored", scale = "0", ms = 100, want = 100 },
  { name = "negative scale is ignored", scale = "-1", ms = 100, want = 100 },
  { name = "tiny scale waits at least 1 ms", scale = "0.0001", ms = 100, want = 1 },
}

T["timeout()"] = MiniTest.new_set()

for _, case in ipairs(timeout_cases) do
  T["timeout()"][case.name] = function()
    local saved = vim.env.DUET_TEST_TIMEOUT_SCALE
    vim.env.DUET_TEST_TIMEOUT_SCALE = case.scale
    local got = h.timeout(case.ms)
    vim.env.DUET_TEST_TIMEOUT_SCALE = saved
    eq(got, case.want)
  end
end

-- The suite uses the helpers ----------------------------------------------------

---Lines of tests/test_*.lua (except `skip`) that match the Lua pattern `pattern`.
---@param pattern string
---@param skip? string file name to leave out
---@return string[] "file:line: text"
local function grep_tests(pattern, skip)
  local hits = {}
  for _, path in ipairs(vim.fn.glob("tests/test_*.lua", true, true)) do
    local name = vim.fs.basename(path)
    if name ~= skip and name ~= "test_helpers.lua" then
      for i, line in ipairs(vim.fn.readfile(path)) do
        if line:find(pattern) then
          hits[#hits + 1] = ("%s:%d: %s"):format(name, i, line)
        end
      end
    end
  end
  return hits
end

-- Best effort: they catch the usual spellings, not every alias (e.g. a local for duet.agents).
local grep_cases = {
  { name = "every child is made by h.new_child", pattern = "new_child_neovim" },
  { name = "no child is restarted around h.new_child", pattern = "child%.restart" },
  { name = "no second notify recorder", pattern = "vim%.notify%s*=" },
  { name = "no second wait poller", pattern = "_G%.wait = function" },
  -- test_agents tests the registry itself, in this process.
  { name = "no inline fake agents", pattern = "agents['\"]%)%.register%(", skip = "test_agents.lua" },
}

T["suite"] = MiniTest.new_set()

for _, case in ipairs(grep_cases) do
  T["suite"][case.name] = function()
    eq(grep_tests(case.pattern, case.skip), {})
  end
end

return T
