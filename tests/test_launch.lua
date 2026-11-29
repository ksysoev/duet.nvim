local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local function launch()
  return require("duet.launch")
end

local NONE = { mcp = false, plan_hook = false, system_prompt = false }

local function agent(capabilities, launch_fn)
  return {
    name = "fake",
    cmd = { "fake" },
    capabilities = capabilities or NONE,
    launch = launch_fn or function(_, spec)
      return { argv = { "fake" }, env = { FAKE = "1" }, files = { { path = spec.run_dir .. "/a.json", content = "a" } } }
    end,
  }
end

local function exists(path)
  return vim.uv.fs_stat(path) ~= nil
end

local function mode(path)
  return vim.uv.fs_stat(path).mode % 512
end

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      h.reset_modules()
    end,
  },
})

-- spec() ---------------------------------------------------------------------

T["spec()"] = MiniTest.new_set()

local MCP = { name = "duet", command = { "nvim", "-l", "mcp.lua" }, env = { A = "1" } }
local HOOK = { command = { "nvim", "-l", "hook.lua" }, timeout_s = 5 }
local ALL = {
  cwd = "/w",
  session_id = "s1",
  mcp = MCP,
  hooks = { plan_review = HOOK },
  system_prompt = "be nice",
  tool_timeout_ms = 1000,
}
-- The base fields every spec has; the run dir is always under run_root(), so remove() can delete it.
local function base()
  return { cwd = "/w", session_id = "s1", run_dir = vim.fs.joinpath(launch().run_root(), "s1") }
end

local spec_cases = {
  { name = "no capabilities keeps only the base fields", caps = NONE, want = {} },
  {
    name = "mcp keeps mcp and tool_timeout_ms",
    caps = { mcp = true, plan_hook = false, system_prompt = false },
    want = { mcp = MCP, tool_timeout_ms = 1000 },
  },
  {
    name = "plan_hook keeps hooks.plan_review",
    caps = { mcp = false, plan_hook = true, system_prompt = false },
    want = { hooks = { plan_review = HOOK } },
  },
  {
    name = "system_prompt keeps system_prompt",
    caps = { mcp = false, plan_hook = false, system_prompt = true },
    want = { system_prompt = "be nice" },
  },
  {
    name = "all capabilities keep every part",
    caps = { mcp = true, plan_hook = true, system_prompt = true },
    want = { mcp = MCP, tool_timeout_ms = 1000, hooks = { plan_review = HOOK }, system_prompt = "be nice" },
  },
}

for _, case in ipairs(spec_cases) do
  T["spec()"][case.name] = function()
    eq(launch().spec(agent(case.caps), ALL), vim.tbl_extend("force", base(), case.want))
  end
end

T["spec()"]["keeps no optional part the caller did not pass"] = function()
  local all = { mcp = true, plan_hook = true, system_prompt = true }
  eq(launch().spec(agent(all), { cwd = "/w", session_id = "s1" }), base())
end

T["spec()"]["puts the run dir under run_root()"] = function()
  local spec = launch().spec(agent(), { cwd = "/w", session_id = "s1" })
  eq(spec.run_dir, vim.fs.joinpath(launch().run_root(), "s1"))
  eq(launch().run_root(), vim.fs.joinpath(vim.fn.stdpath("run"), "duet"))
end

-- check() --------------------------------------------------------------------

T["check()"] = MiniTest.new_set()

local RUN = "/run/duet/s1"

local check_errors = {
  { name = "plan not a table", plan = "argv", err = "launch: adapter returned no launch plan" },
  { name = "plan nil", plan = nil, err = "launch: adapter returned no launch plan" },
  { name = "argv missing", plan = { env = {} }, err = "launch: plan has an empty argv" },
  { name = "argv empty", plan = { argv = {} }, err = "launch: plan has an empty argv" },
  { name = "argv not a list", plan = { argv = "fake" }, err = "launch: plan has an empty argv" },
  { name = "argv word not a string", plan = { argv = { "fake", 1 } }, err = "launch: plan argv must be strings" },
  { name = "env wrong type", plan = { argv = { "fake" }, env = "A=1" }, err = "launch: plan env must be a table" },
  { name = "files wrong type", plan = { argv = { "fake" }, files = "a" }, err = "launch: plan files must be a list" },
  {
    name = "file entry not a table",
    plan = { argv = { "fake" }, files = { "a" } },
    err = "launch: plan has a malformed file entry",
  },
  {
    name = "file without a path",
    plan = { argv = { "fake" }, files = { { content = "a" } } },
    err = "launch: plan has a malformed file entry",
  },
  {
    name = "file content not a string",
    plan = { argv = { "fake" }, files = { { path = RUN .. "/a", content = 1 } } },
    err = "launch: plan has a malformed file entry",
  },
  {
    name = "file outside the run dir",
    plan = { argv = { "fake" }, files = { { path = "/tmp/evil.json", content = "a" } } },
    err = "launch: file '/tmp/evil.json' is outside the run dir " .. RUN,
  },
  {
    name = "file path escaping the run dir",
    plan = { argv = { "fake" }, files = { { path = RUN .. "/../s2/a", content = "a" } } },
    err = ("launch: file '%s/../s2/a' is outside the run dir %s"):format(RUN, RUN),
  },
  {
    name = "file path equal to the run dir",
    plan = { argv = { "fake" }, files = { { path = RUN, content = "a" } } },
    err = ("launch: file '%s' is outside the run dir %s"):format(RUN, RUN),
  },
}

for _, case in ipairs(check_errors) do
  T["check()"]["rejects " .. case.name] = function()
    eq({ launch().check(case.plan, RUN) }, { nil, case.err })
  end
end

T["check()"]["defaults env and files to empty tables"] = function()
  eq(launch().check({ argv = { "fake", "-x" } }, RUN), { argv = { "fake", "-x" }, env = {}, files = {} })
end

T["check()"]["returns a new plan and leaves the adapter's alone"] = function()
  local plan = { argv = { "fake" }, files = { { path = RUN .. "/a", content = "a" } } }
  local copy = vim.deepcopy(plan)
  local checked = launch().check(plan, RUN)
  eq(checked, { argv = copy.argv, env = {}, files = copy.files })
  eq(checked ~= plan, true)
  eq(plan, copy)
  table.insert(checked.argv, "--more")
  table.insert(checked.files, { path = RUN .. "/b", content = "b" })
  eq(plan, copy)
end

-- write() --------------------------------------------------------------------

T["write()"] = MiniTest.new_set()

T["write()"]["writes nested files with mode 0600 in a run dir with mode 0700"] = function()
  local run_dir = vim.fs.joinpath(h.tmp_dir(), "s1")
  local ok = launch().write(run_dir, {
    { path = run_dir .. "/a.json", content = "a" },
    { path = run_dir .. "/sub/b.json", content = "b" },
  })
  eq(ok, true)
  eq(mode(run_dir), tonumber("700", 8))
  eq(mode(run_dir .. "/sub"), tonumber("700", 8))
  eq(mode(run_dir .. "/a.json"), tonumber("600", 8))
  eq(vim.fn.readfile(run_dir .. "/sub/b.json"), { "b" })
end

T["write()"]["removes the run dir when a file cannot be written"] = function()
  local run_dir = vim.fs.joinpath(h.tmp_dir(), "s1")
  -- `a` is written as a file first, so `a/b` cannot be.
  local ok, err = launch().write(run_dir, {
    { path = run_dir .. "/a", content = "a" },
    { path = run_dir .. "/a/b", content = "b" },
  })
  eq(ok, nil)
  eq(vim.startswith(err, ("launch: cannot write %s/a/b: "):format(run_dir)), true)
  eq(exists(run_dir), false)
end

T["write()"]["reports a run dir it cannot create"] = function()
  local parent = h.tmp_dir()
  vim.uv.fs_chmod(parent, tonumber("500", 8))
  local run_dir = vim.fs.joinpath(parent, "s1")
  local ok, err = launch().write(run_dir, { { path = run_dir .. "/a", content = "a" } })
  vim.uv.fs_chmod(parent, tonumber("700", 8))
  eq(ok, nil)
  eq(vim.startswith(err, ("launch: cannot create run dir %s: "):format(run_dir)), true)
  eq(exists(run_dir), false)
end

-- prepare() ------------------------------------------------------------------

T["prepare()"] = MiniTest.new_set()

local function spec_in_tmp()
  return { cwd = "/w", session_id = "s1", run_dir = vim.fs.joinpath(h.tmp_dir(), "s1") }
end

T["prepare()"]["writes the files and adds $NVIM to the adapter's env"] = function()
  local spec = spec_in_tmp()
  local plan, err = launch().prepare(agent(), spec)
  eq(err, nil)
  eq(plan, {
    argv = { "fake" },
    env = { FAKE = "1", NVIM = vim.v.servername },
    files = { { path = spec.run_dir .. "/a.json", content = "a" } },
  })
  eq(vim.v.servername ~= "", true)
  eq(mode(spec.run_dir), tonumber("700", 8))
  eq(mode(spec.run_dir .. "/a.json"), tonumber("600", 8))
end

T["prepare()"]["$NVIM overrides the adapter's"] = function()
  local plan = launch().prepare(
    agent(nil, function()
      return { argv = { "fake" }, env = { NVIM = "/elsewhere" } }
    end),
    spec_in_tmp()
  )
  eq(plan.env, { NVIM = launch().servername() })
end

local prepare_errors = {
  {
    name = "an adapter whose launch throws",
    launch = function()
      error("boom")
    end,
    err = "^launch: adapter error: .*boom",
  },
  {
    name = "a bad plan",
    launch = function()
      return { argv = {} }
    end,
    err = "^launch: plan has an empty argv$",
  },
  {
    name = "a file that cannot be written",
    launch = function(_, spec)
      return {
        argv = { "fake" },
        files = { { path = spec.run_dir .. "/a", content = "a" }, { path = spec.run_dir .. "/a/b", content = "b" } },
      }
    end,
    err = "^launch: cannot write ",
  },
}

for _, case in ipairs(prepare_errors) do
  T["prepare()"]["fails with no run dir left for " .. case.name] = function()
    local spec = spec_in_tmp()
    local plan, err = launch().prepare(agent(nil, case.launch), spec)
    eq(plan, nil)
    eq(err:match(case.err) ~= nil, true)
    eq(exists(spec.run_dir), false)
  end
end

T["prepare()"]["fails with no run dir left when the RPC server cannot start"] = function()
  local spec = spec_in_tmp()
  local L = launch()
  local servername = L.servername
  L.servername = function()
    error("Vim:E5555: no socket", 0)
  end
  local plan, err = L.prepare(agent(), spec)
  L.servername = servername
  eq(plan, nil)
  eq(err, "launch: cannot start the RPC server: E5555: no socket")
  eq(exists(spec.run_dir), false)
end

-- remove() -------------------------------------------------------------------

local child = h.new_child()

T["remove()"] = MiniTest.new_set({ hooks = { pre_case = child.setup, post_case = child.stop } })

T["remove()"]["deletes a run dir under run_root() and nothing outside it"] = function()
  local outside = h.tmp_dir()
  local result = child.lua(
    [[
    local L = require("duet.launch")
    local inside = vim.fs.joinpath(L.run_root(), "s1")
    vim.fn.mkdir(inside, "p")
    L.remove(inside)
    L.remove(...)
    L.remove(L.run_root())
    return {
      inside = vim.uv.fs_stat(inside) ~= nil,
      root = vim.uv.fs_stat(L.run_root()) ~= nil,
    }
  ]],
    { outside }
  )
  eq(result, { inside = false, root = true })
  eq(exists(outside), true)
end

return T
