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
    { "fork not a session", "{ owner = 'x', fork = 'c1' }", "opts.fork" },
    { "read_only not a boolean", "{ owner = 'x', read_only = 'yes' }", "opts.read_only" },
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

-- #751: `fork` and `read_only`, which the adapter gets with the capability only. Each case changes the
-- main session (`main`) or the options (`opts`); `spec` is what launch() got.
T["start_side()"]["fork and read_only"] = MiniTest.new_set({
  parametrize = {
    { "a conversation with a turn", "", { "c1", true, "c1" } },
    { "no turn yet", "main.conversation_empty = true", { false, true, false } },
    { "no id", "main.conversation_id = nil", { false, true, false } },
    { "the main agent gone", "main:stop()", { false, true, false } },
    { "another agent", "opts.agent = 'plain'", { false, false, false } },
    { "another root", "opts.root = h.tmp_dir()", { false, true, false } },
    { "an agent without the capabilities", "main.agent.name = 'plain' opts.agent = 'plain'", { false, false, false } },
    { "neither asked", "opts.fork, opts.read_only = nil, nil", { false, false, false } },
    { "a plan that declines the fork", "_G.fork_off = 'too old'", { "c1", true, false } },
  },
})

T["start_side()"]["fork and read_only"]["work"] = function(_, change, want)
  child.lua([[
    local caps = { mcp = false, plan_hook = false, system_prompt = false }
    local function launch(_, spec)
      _G.spec = spec
      return { argv = { "sh", "-c", "cat" }, fork_off = _G.fork_off }
    end
    local function adapter(name, more)
      h.fake_agent({
        name = name,
        cmd = { "sh" },
        launch = launch,
        capabilities = vim.tbl_extend("force", caps, more),
        read_conversation = function() end,
      })
    end
    adapter("forks", { fork = true, read_only = true })
    adapter("plain", {})
  ]])
  local got = child.lua(([[
    _G.fork_off = nil
    local main = assert(T.ensure("forks"))
    main.conversation_id = "c1"
    local opts = { owner = "a test", hidden = true, fork = main, read_only = true }
    %s
    local side = assert(T.start_side(opts))
    return { _G.spec.fork or false, _G.spec.read_only or false, side.forked_from or false }
  ]]):format(change))
  eq(got, want)
end

-- `side`, which every adapter gets, whatever its capabilities: a side session's spec has it, a
-- main session's not.
T["start_side()"]["tells the adapter it is a side session, whatever its capabilities"] = function()
  local got = child.lua([[
    local specs = {}
    h.fake_agent({
      name = "plain",
      cmd = { "sh" },
      capabilities = { mcp = false, plan_hook = false, system_prompt = false },
      launch = function(_, spec)
        specs[#specs + 1] = spec.side == nil and "nil" or spec.side
        return { argv = { "sh", "-c", "cat" } }
      end,
    })
    assert(T.ensure("plain"))
    assert(T.start_side({ owner = "a test", agent = "plain", hidden = true }))
    assert(T.start_side({ owner = "a test", agent = "plain", hidden = true, read_only = true }))
    return specs
  ]])
  eq(got, { "nil", true, true })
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

-- Both float in the same place: `_G.main` in the tab with the cursor in a code window, then `_G.side`.
T["floats in one place"] = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.lua([[
        h.fake_agent({
          name = "reporter",
          cmd = { "sh", "-c", "read code; echo bye; exit $code" },
          capabilities = { status = { "busy", "done", "needs_you", "idle" } },
        })
        require("duet").setup({ agent = "reporter", terminal = { layout = "float", auto_insert = false } })
        _G.code_win = vim.api.nvim_get_current_win()
        _G.main = assert(T.ensure(nil, { show = true }))
        -- What is in view of the two, and the order of their windows.
        _G.views = function()
          local function z(s)
            return vim.api.nvim_win_get_config(s:window()).zindex
          end
          return { main:is_in_view(), side:is_in_view(), z(main), z(side) }
        end
      ]])
    end,
  },
})

T["floats in one place"]["the one shown or entered last is in view, wherever the cursor is"] = function()
  local got = child.lua([[
    local out = { main:is_in_view() }
    _G.side = assert(T.start_side({ owner = "a test" }))
    table.insert(out, views())
    main:show()
    table.insert(out, views())
    side:focus()
    table.insert(out, views())
    vim.api.nvim_set_current_win(code_win)
    table.insert(out, views())
    vim.api.nvim_set_current_win(main:window())
    table.insert(out, views())
    side:hide()
    table.insert(out, main:is_in_view() and not side:is_in_view())
    -- Never over the one the user types in.
    side:show()
    table.insert(out, views())
    side:toggle()
    table.insert(out, views())
    side:toggle()
    table.insert(out, { side:is_visible(), main:is_in_view() })
    return out
  ]])
  local main_up, side_up = { true, false, 50, 49 }, { false, true, 49, 50 }
  eq(got, { true, side_up, main_up, side_up, side_up, main_up, true, main_up, side_up, { false, true } })
end

T["floats in one place"]["of three, the one left on top covers the other"] = function()
  local got = child.lua([[
    _G.side = assert(T.start_side({ owner = "a test" }))
    local second = assert(T.start_side({ owner = "another" }))
    local out = { main:is_in_view(), side:is_in_view(), second:is_in_view() }
    second:hide()
    vim.list_extend(out, { main:is_in_view(), side:is_in_view() })
    return out
  ]])
  eq(got, { false, false, true, false, true })
end

T["floats in one place"]["a covered one's done turns idle when the float over it closes"] = function()
  local got = child.lua([[
    local status = require("duet.status")
    _G.side = assert(T.start_side({ owner = "a test" }))
    status.report(main, "busy")
    status.report(main, "done")
    local out = { status.get(main) }
    side:hide()
    table.insert(out, (wait(function() return status.get(main) == "idle" end)))
    return out
  ]])
  eq(got, { "done", true })
end

T["a split behind the side float, with the default sizes, is not in view unless it has the cursor"] = function()
  local got = child.lua([[
    require("duet").setup({ agent = "fake" })
    local main = assert(T.ensure(nil, { show = true }))
    local side = assert(T.start_side({ owner = "a test" }))
    local out = { main:is_visible(), main:is_on_top(), main:is_in_view(), side:is_in_view() }
    vim.api.nvim_set_current_win(main:window())
    table.insert(out, main:is_in_view())
    vim.cmd.wincmd("p")
    side:hide()
    table.insert(out, main:is_in_view())
    return out
  ]])
  eq(got, { true, true, false, true, true, true })
end

T["floats in one place"]["a covered one's done stays and notifies; a send that waits raises it"] = function()
  local got = child.lua([[
    local status = require("duet.status")
    _G.side = assert(T.start_side({ owner = "a test" }))
    status.report(main, "busy")
    status.report(main, "done")
    local out = { status.get(main), #notes }
    require("duet.send.delivery").Delivery.reveal({ session = main })
    table.insert(out, main:is_in_view())
    main:focus()
    table.insert(out, (wait(function() return status.get(main) == "idle" end)))
    return out
  ]])
  eq(got, { "done", 1, true, true })
end

T["floats in one place"]["a covered agent's exit is not seen: :Duet open shows it first"] = function()
  local got = child.lua([[
    _G.side = assert(T.start_side({ owner = "a test" }))
    main:write("3\r")
    local out = { (wait(function() return not main:is_running() end)), (main:state()) }
    local shown = assert(T.open())
    vim.list_extend(out, { shown == main, main:is_in_view(), (main:state()) })
    return out
  ]])
  eq(got, { true, "exited", true, true, "exited_seen" })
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
