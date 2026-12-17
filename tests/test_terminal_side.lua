-- Side sessions of duet.terminal in a child Neovim: start_side()'s options and defaults, what the
-- lookups give with one running, the kept terminal of one that exited, and its release. What the
-- user's commands do beside one is in tests/e2e/test_terminal_side.lua.
local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local th = dofile("tests/terminal_helpers.lua")
local eq = MiniTest.expect.equality

local child = h.new_child()

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      th.start(child)
      th.fake(child, "fake", th.CAT)
    end,
    post_once = child.stop,
  },
})

T["start_side()"] = MiniTest.new_set()

T["start_side()"]["throws on invalid options"] = function()
  local cases = {
    { "no options", "nil", "opts" },
    { "no owner", "{}", "opts.owner" },
    { "a blank owner", "{ owner = ' ' }", "opts.owner" },
    { "an agent that is not a name", "{ owner = 'x', agent = {} }", "opts.agent" },
    { "a root that is not a path", "{ owner = 'x', root = 1 }", "opts.root" },
    { "hidden not a boolean", "{ owner = 'x', hidden = 'yes' }", "opts.hidden" },
    { "tools_off a string", "{ owner = 'x', tools_off = 'show' }", "opts.tools_off" },
    { "hooks_off a set", "{ owner = 'x', hooks_off = { status = true } }", "opts.hooks_off" },
  }
  for _, case in ipairs(cases) do
    local got = child.lua(("return { pcall(T.start_side, %s) }"):format(case[2]))
    eq({ case[1], got[1], tostring(got[2]):find(case[3], 1, true) ~= nil }, { case[1], false, true })
  end
  eq(child.lua_get("#T.list()"), 0)
end

T["start_side()"]["an unknown agent is an error, and nothing starts"] = function()
  local got = child.lua([[
    local s, err = T.start_side({ owner = "a test", agent = "nope" })
    return { s == nil, err, #T.list(), run_entries() }
  ]])
  eq({ got[1], got[2]:find("nope", 1, true) ~= nil, got[3], got[4] }, { true, true, 0, {} })
end

T["start_side()"]["a root that does not exist is an error, and leaves nothing behind"] = function()
  local got = child.lua([[
    local wins = #vim.api.nvim_list_wins()
    local s, err = T.start_side({ owner = "a test", root = "/no/such/root" })
    return { s == nil, type(err), #T.list(), run_entries(), #vim.api.nvim_list_wins() == wins }
  ]])
  eq(got, { true, "string", 0, {}, true })
end

T["start_side()"]["takes the agent option's agent, else the project session's; focus stays"] = function()
  child.lua([[h.fake_agent({ name = "other", cmd = { "sh", "-c", "cat" } })]])
  local got = child.lua([[
    local code = vim.api.nvim_get_current_win()
    local alone = assert(T.start_side({ owner = "a test" }))
    local main = assert(T.ensure("other"))
    local beside = assert(T.start_side({ owner = "a test", hidden = true }))
    local named = assert(T.start_side({ owner = "a test", agent = "fake", hidden = true }))
    return {
      agents = { alone.agent.name, beside.agent.name, named.agent.name },
      sides = { alone.side, main.side or false, beside.side },
      labels = { alone:label(), main:label() },
      root = alone.root == T.root(),
      shown = { alone:is_visible(), beside:is_visible() },
      focus = vim.api.nvim_get_current_win() == code,
      distinct = beside.id ~= named.id and beside.id ~= alone.id,
    }
  ]])
  eq(got, {
    agents = { "fake", "other", "fake" },
    sides = { "a test", false, "a test" },
    labels = { "fake (side)", "other" },
    root = true,
    shown = { true, false },
    focus = true,
    distinct = true,
  })
end

T["lookups"] = MiniTest.new_set()

T["lookups"]["find(), current(), target() and the status's session skip it, in its own terminal too"] = function()
  local got = child.lua([[
    local status = require("duet.status")
    local side = assert(T.start_side({ owner = "a test" }))
    assert(side:focus())
    local function lookups()
      local ids = {}
      for i, s in ipairs({ T.find("fake", T.root()) or 0, T.current() or 0, T.target() or 0, T.target("fake") or 0,
        status.current() or 0 }) do
        ids[i] = s == 0 and "none" or s.side and "side" or "main"
      end
      return table.concat(ids, " ")
    end
    local alone = lookups()
    local main = assert(T.ensure())
    side:focus()
    return {
      alone = alone,
      both = lookups(),
      all = { T.list()[1].id == side.id, #T.list() },
      project = { T.list({ side = false })[1].id == main.id, #T.list({ side = false }) },
      held = T.get(side.id) == side and T.session_of(side.buf) == side,
    }
  ]])
  eq(got, {
    alone = "none none none none none",
    both = "main main main main main",
    all = { true, 2 },
    project = { true, 1 },
    held = true,
  })
end

T["restart() of a side session is refused, and it runs on"] = function()
  local got = child.lua([[
    local side = assert(T.start_side({ owner = "a test" }))
    local new, err = side:restart()
    return { new == nil, err, running(side.job), #T.list() }
  ]])
  eq(got, {
    true,
    "terminal: a side session is not restarted: it belongs to a test, which can start a new one",
    true,
    1,
  })
end

T["an agent that exits"] = MiniTest.new_set({ parametrize = { { "shown" }, { "hidden" } } })

T["an agent that exits"]["keeps its terminal with q alone; the error names it and no command"] = function(how)
  th.fake(child, "fake", { "sh", "-c", "echo boom; read line; exit 3" })
  child.lua([[_G.side = assert(T.start_side({ owner = "a test", hidden = ... }))]], { how == "hidden" })
  child.lua([[vim.fn.chansend(side.job, "\r")]])
  eq(child.lua_get("wait(function() return #_G.notes > 0 end)"), true)
  local msg = child.lua_get("_G.notes[1].msg")
  eq(vim.startswith(msg, "[duet] fake (side) exited with code 3"), true)
  eq({ msg, msg:find(":Duet", 1, true), msg:find("restart", 1, true) }, { msg })
  eq(vim.endswith(msg, "In the terminal, press q to close it."), how == "shown")
  eq(
    child.lua([[
      return vim.tbl_map(function(lhs)
        return vim.api.nvim_buf_call(side.buf, function()
          return vim.fn.maparg(lhs, "n", false, true).buffer == 1
        end)
      end, { "i", "a", "I", "A", "q" })
    ]]),
    { false, false, false, false, true }
  )
  child.lua("side:focus()")
  child.type_keys("q")
  eq(child.lua_get("wait(function() return #T.list() == 0 end)"), true)
end

T["a main float under the side one with the cursor is not in view: its done stays and notifies"] = function()
  local got = child.lua([[
    h.fake_agent({
      name = "reporter",
      cmd = { "sh", "-c", "cat" },
      capabilities = { status = { "busy", "done", "needs_you", "idle" } },
    })
    require("duet").setup({ agent = "reporter", terminal = { layout = "float" } })
    local status = require("duet.status")
    local main = assert(T.open())
    local side = assert(T.start_side({ owner = "a test" }))
    local out = { main:is_in_view() }
    side:focus()
    vim.list_extend(out, { main:is_visible(), main:is_in_view(), side:is_in_view() })
    status.report(main, "busy")
    status.report(main, "done")
    table.insert(out, status.get(main))
    table.insert(out, #notes)
    main:focus()
    out[#out + 1] = wait(function() return status.get(main) == "idle" end)
    table.insert(out, side:is_in_view())
    return out
  ]])
  eq(got, { true, true, false, true, "done", 1, true, false })
end

T["stop_all() stops it as the main one"] = function()
  local got = child.lua([[
    local side, main = assert(T.start_side({ owner = "a test", hidden = true })), assert(T.ensure())
    local jobs, before = { side.job, main.job }, #run_entries()
    T.stop_all()
    return {
      before,
      wait(function() return not running(jobs[1]) and not running(jobs[2]) end),
      #run_entries(),
      #T.list(),
    }
  ]])
  eq(got, { 2, true, 0, 0 })
end

return T
