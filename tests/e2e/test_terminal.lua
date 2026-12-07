-- Acceptance tests of the agent terminal: sessions, the :Duet commands, the terminal buffer,
-- the agent's command line and environment, its run dir, and quitting Neovim (issue #101).
-- Layouts and sizes are in test_terminal_layout.lua, keys and exits in test_terminal_exit.lua.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

---Whether buffer `buf` of the child is valid.
---@param child table
---@param buf integer
---@return boolean
local function buf_valid(child, buf)
  return child.api.nvim_buf_is_valid(buf)
end

---The sessions shown in each tab page of the child, in tab order: for each tab, the ids of
---the sessions its windows show.
---@param child table
---@return string[][]
local function shown_per_tab(child)
  return child.lua([[
    local shown = {}
    for i, tab in ipairs(vim.api.nvim_list_tabpages()) do
      shown[i] = {}
      for _, win in ipairs(vim.api.nvim_tabpage_list_wins(tab)) do
        local id = vim.b[vim.api.nvim_win_get_buf(win)].duet_session
        if id ~= nil then
          table.insert(shown[i], id)
        end
      end
    end
    return shown
  ]])
end

---How many sessions the child has.
---@param child table
---@return integer
local function session_count(child)
  return child.lua_get("#require('duet.terminal').list()")
end

---Register a second fake adapter, `other`, that runs the fake agent too.
---@param child table
local function register_other(child)
  child.lua(
    [[
    local script, events = ...
    h.fake_agent({
      name = "other",
      cmd = { vim.v.progpath, "--clean", "-l", script },
      env = { FAKE_AGENT_EVENTS = events },
    })
  ]],
    { e.FAKE_AGENT, child.home .. "/other.events" }
  )
end

-- Criterion 1 -------------------------------------------------------------------------

local toggle, child = e.new_set()
T[":Duet toggles"] = toggle

toggle["opens on the right, hides with the agent running, shows the same session again"] = function()
  e.cmd(child, "Duet")
  e.wait_for_event(child, "ready")
  local layout = e.layout(child)
  eq(layout.floats, {})
  eq(layout.layout[1], "row")
  local wins = layout.layout[2]
  eq(#wins, 2)
  eq({ wins[1][2].duet, wins[1][2].width }, { false, 39 })
  eq({ wins[2][2].duet, wins[2][2].current, wins[2][2].width, wins[2][2].height }, { true, true, 80, 38 })
  e.cmd(child, "Duet send hello")
  e.wait_for_terminal(child, "echo: hello")
  local shown = assert(e.session(child))

  e.cmd(child, "Duet")
  layout = e.layout(child)
  eq(layout.layout[1], "leaf")
  eq(layout.layout[2].duet, false)
  eq(layout.floats, {})
  eq(e.job_running(child, shown.job), true)
  eq(buf_valid(child, shown.buf), true)

  e.cmd(child, "Duet")
  local again = assert(e.session(child))
  eq({ again.id, again.buf, again.job, again.visible }, { shown.id, shown.buf, shown.job, true })
  eq(e.layout(child).layout[2][2][2].current, true)
  e.wait_for_screen(child, "echo: hello")
  eq(session_count(child), 1)
  eq(e.notes(child), {})
end

-- Criterion 2 -------------------------------------------------------------------------

-- Each command bare, and with the agent's name.
local commands, cmd_child = e.new_set({ parametrize = { { "" }, { " fake" } } })
T["commands"] = commands

commands[":Duet open starts the agent, and focuses it when it runs"] = function(name)
  e.cmd(cmd_child, "Duet open" .. name)
  e.wait_for_event(cmd_child, "ready")
  local first = assert(e.session(cmd_child))
  eq({ first.agent, first.visible }, { "fake", true })
  -- From the code window, open focuses the running session.
  e.cmd(cmd_child, "wincmd p")
  eq(cmd_child.api.nvim_get_current_win() ~= first.window, true)
  e.cmd(cmd_child, "Duet open" .. name)
  local again = assert(e.session(cmd_child))
  eq({ again.id, again.job }, { first.id, first.job })
  eq(cmd_child.api.nvim_get_current_win(), first.window)
  eq(#e.events(cmd_child), 1)
  eq(e.notes(cmd_child), {})
end

commands[":Duet close hides the terminal, the agent runs on"] = function(name)
  e.cmd(cmd_child, "Duet open")
  e.wait_for_event(cmd_child, "ready")
  local session = assert(e.session(cmd_child))
  e.cmd(cmd_child, "Duet close" .. name)
  eq(e.layout(cmd_child).layout[1], "leaf")
  eq(e.session(cmd_child).visible, false)
  eq(e.job_running(cmd_child, session.job), true)
  eq(buf_valid(cmd_child, session.buf), true)
  eq(e.notes(cmd_child), {})
end

commands[":Duet! close stops the agent and wipes its buffer"] = function(name)
  e.cmd(cmd_child, "Duet open")
  e.wait_for_event(cmd_child, "ready")
  local session = assert(e.session(cmd_child))
  local pid = e.wait_for_info(cmd_child).pid
  e.cmd(cmd_child, "Duet! close" .. name)
  eq(
    h.wait(function()
      return not e.process_alive(pid)
    end, e.TIMEOUT),
    true
  )
  eq(buf_valid(cmd_child, session.buf), false)
  eq(e.layout(cmd_child).layout[1], "leaf")
  eq(e.session(cmd_child), nil)
  eq(e.notes(cmd_child), {})
end

commands[":Duet restart starts a new session in the same window"] = function(name)
  e.cmd(cmd_child, "Duet open")
  e.wait_for_event(cmd_child, "ready")
  local old = assert(e.session(cmd_child))
  local old_pid = e.wait_for_info(cmd_child).pid
  e.cmd(cmd_child, "Duet restart" .. name)
  e.wait_for_event(cmd_child, "ready", 2)
  local new = assert(e.session(cmd_child))
  eq(new.id ~= old.id, true)
  eq({ new.window, new.visible }, { old.window, true })
  eq(
    h.wait(function()
      return not e.process_alive(old_pid)
    end, e.TIMEOUT),
    true
  )
  eq(buf_valid(cmd_child, old.buf), false)
  eq(e.job_running(cmd_child, new.job), true)
  eq(session_count(cmd_child), 1)
  eq(e.notes(cmd_child), {})
end

local names, names_child = e.new_set()
T["commands with agent names"] = names

names["act on the named agent's session"] = function()
  register_other(names_child)
  e.cmd(names_child, "Duet open fake")
  e.wait_for_event(names_child, "ready")
  local fake = assert(e.session(names_child))
  e.cmd(names_child, "Duet open other")
  local other = assert(e.session(names_child))
  -- The other agent writes no info file: its pid comes from the job.
  local other_pid = names_child.lua_get("vim.fn.jobpid(...)", { other.job })
  eq({ other.agent, other.visible }, { "other", true })
  eq(other.id ~= fake.id, true)
  -- One terminal per tab: the fake's is hidden, and runs on.
  eq(shown_per_tab(names_child), { { other.id } })
  eq(e.job_running(names_child, fake.job), true)

  -- Restart the hidden fake: other's session is left alone.
  e.cmd(names_child, "Duet restart fake")
  e.wait_for_event(names_child, "ready", 2)
  local restarted = assert(e.session(names_child))
  eq({ restarted.agent, restarted.visible }, { "fake", true })
  eq(restarted.id ~= fake.id, true)
  eq(e.job_running(names_child, other.job), true)

  e.cmd(names_child, "Duet! close other")
  eq(
    h.wait(function()
      return not e.process_alive(other_pid)
    end, e.TIMEOUT),
    true
  )
  eq(buf_valid(names_child, other.buf), false)
  eq(e.job_running(names_child, restarted.job), true)
  eq(session_count(names_child), 1)
  eq(e.notes(names_child), {})
end

names["an unknown agent is an error"] = function()
  e.cmd(names_child, "Duet open nosuch")
  e.cmd(names_child, "Duet restart nosuch")
  e.cmd(names_child, "Duet close nosuch")
  -- The list of available agents that follows grows with the adapters: left out.
  local unknown = "[duet] agents: unknown agent 'nosuch'"
  local shown = vim.tbl_map(function(note)
    local prefix = vim.startswith(note.msg, unknown) and unknown or note.msg
    return { msg = prefix, level = note.level }
  end, e.notes(names_child))
  eq(shown, {
    { msg = unknown, level = vim.log.levels.ERROR },
    { msg = unknown, level = vim.log.levels.ERROR },
    { msg = "[duet] terminal: no nosuch session for this project", level = vim.log.levels.ERROR },
  })
  eq(e.session(names_child), nil)
  eq(e.layout(names_child).layout[1], "leaf")
end

-- Criterion 6 -------------------------------------------------------------------------

local projects, proj_child = e.new_set()
T["sessions per project"] = projects

projects["two git roots get two sessions"] = function()
  local a, b = e.git_repo(proj_child, "a"), e.git_repo(proj_child, "b")
  e.cmd(proj_child, "cd " .. a)
  e.cmd(proj_child, "Duet")
  e.wait_for_event(proj_child, "ready")
  local first = assert(e.session(proj_child))
  eq(first.root, a)
  e.cmd(proj_child, "Duet") -- hide, back in the code window
  e.cmd(proj_child, "cd " .. b)
  e.cmd(proj_child, "Duet")
  e.wait_for_event(proj_child, "ready", 2)
  local second = assert(e.session(proj_child))
  eq(second.root, b)
  eq(second.id ~= first.id, true)
  eq(session_count(proj_child), 2)
  eq(e.job_running(proj_child, first.job), true)
end

projects["two directories of one git root share a session"] = function()
  local root = e.git_repo(proj_child, "repo")
  vim.fn.mkdir(root .. "/x/deep", "p")
  vim.fn.mkdir(root .. "/y", "p")
  e.cmd(proj_child, "cd " .. root .. "/x/deep")
  e.cmd(proj_child, "Duet")
  e.wait_for_event(proj_child, "ready")
  local first = assert(e.session(proj_child))
  eq(first.root, root)
  e.cmd(proj_child, "Duet")
  e.cmd(proj_child, "cd " .. root .. "/y")
  e.cmd(proj_child, "Duet")
  local again = assert(e.session(proj_child))
  eq({ again.id, again.job, again.visible }, { first.id, first.job, true })
  eq(session_count(proj_child), 1)
  eq(#e.events(proj_child), 1)
end

projects["one duet terminal is shown per tab page"] = function()
  local a, b = e.git_repo(proj_child, "a"), e.git_repo(proj_child, "b")
  e.cmd(proj_child, "cd " .. a)
  e.cmd(proj_child, "Duet")
  e.wait_for_event(proj_child, "ready")
  local first = assert(e.session(proj_child))
  -- Another project's session in the same tab hides the first.
  e.cmd(proj_child, "wincmd p")
  e.cmd(proj_child, "cd " .. b)
  e.cmd(proj_child, "Duet open fake")
  e.wait_for_event(proj_child, "ready", 2)
  local second = assert(e.session(proj_child))
  eq(second.id ~= first.id, true)
  eq(shown_per_tab(proj_child), { { second.id } })

  -- In a new tab page, the first project's session shows; the first tab keeps the second's.
  e.cmd(proj_child, "tabnew")
  e.cmd(proj_child, "cd " .. a)
  e.cmd(proj_child, "Duet")
  eq(e.session(proj_child).id, first.id)
  eq(shown_per_tab(proj_child), { { second.id }, { first.id } })
  e.cmd(proj_child, "wincmd p")
  e.cmd(proj_child, "cd " .. b)
  e.cmd(proj_child, "Duet open fake")
  eq(e.session(proj_child).id, second.id)
  eq(shown_per_tab(proj_child), { { second.id }, { second.id } })
  e.cmd(proj_child, "tabfirst")
  eq(shown_per_tab(proj_child), { { second.id }, { second.id } })
  eq(session_count(proj_child), 2)
end

-- Criteria 7 and 9 --------------------------------------------------------------------

local buffer, buf_child = e.new_set()
T["the terminal"] = buffer

buffer["has the duet filetype and name, and the agent gets $NVIM"] = function()
  e.cmd(buf_child, "Duet")
  e.wait_for_event(buf_child, "ready")
  local session = assert(e.session(buf_child))
  local function option(name)
    return buf_child.api.nvim_get_option_value(name, { buf = session.buf })
  end
  eq({ option("filetype"), option("buftype") }, { "duet_terminal", "terminal" })
  eq(session.id:match("^%d+%-%d+%-%d+$") ~= nil, true)
  eq(buf_child.api.nvim_buf_get_name(session.buf), "duet://fake/" .. session.id)
  local info = e.wait_for_info(buf_child)
  eq(info.env.NVIM, buf_child.v.servername)
  eq(info.cwd, buf_child.project)
end

buffer["has a run dir while the agent runs, removed when it exits"] = function()
  e.cmd(buf_child, "Duet")
  e.wait_for_event(buf_child, "ready")
  local session = assert(e.session(buf_child))
  local dir = buf_child.fn.stdpath("run") .. "/duet/" .. session.id
  eq(session.run_dir, dir)
  local stat = assert(vim.uv.fs_stat(dir))
  eq(stat and stat.type, "directory")
  eq(stat.mode % 512, tonumber("700", 8))
  e.cmd(buf_child, "Duet send /exit")
  eq(
    h.wait(function()
      return vim.uv.fs_stat(dir) == nil
    end, e.TIMEOUT),
    true
  )
  eq(e.session(buf_child), nil)
end

-- Criterion 8 -------------------------------------------------------------------------

local overrides, over_child = e.new_set({
  config = {
    agents = {
      fake = {
        cmd = { vim.v.progpath, "--clean", "-l", e.FAKE_AGENT, "--from-cmd" },
        args = { "--flag", "x y" },
        env = { DUET_TEST_VAR = "from setup" },
      },
    },
  },
})
T["agents overrides"] = overrides

overrides["cmd, args and env from setup() start the agent"] = function()
  e.cmd(over_child, "Duet")
  e.wait_for_event(over_child, "ready")
  local info = e.wait_for_info(over_child)
  eq(info.args, { "--from-cmd", "--flag", "x y" })
  eq(info.env.DUET_TEST_VAR, "from setup")
  -- The adapter's own env is kept.
  eq(info.env.FAKE_AGENT_EVENTS, e.events_path(over_child))
end

-- Criterion 17 ------------------------------------------------------------------------

local quit, quit_child = e.new_set({ parametrize = { { "shown" }, { "hidden" } } })
T[":qa"] = quit

quit["exits Neovim and stops the agent"] = function(how)
  e.cmd(quit_child, "Duet")
  e.wait_for_event(quit_child, "ready")
  if how == "hidden" then
    e.cmd(quit_child, "Duet")
  end
  local pid = e.wait_for_info(quit_child).pid
  local dir = e.session(quit_child).run_dir
  eq(e.process_alive(pid), true)
  quit_child.api.nvim_input("<C-\\><C-n>:qa<CR>")
  eq(e.wait_for_exit(quit_child), true)
  -- Neovim exits, and the agent and its run dir are gone. Which path removed them (duet
  -- stopping its sessions, or the pty's hangup and the exit handler) is not checked.
  eq(
    h.wait(function()
      return not e.process_alive(pid)
    end, e.TIMEOUT),
    true
  )
  eq(vim.uv.fs_stat(dir), nil)
end

-- #500: hidden from one of two windows that show it, the agent leaves that window, not the other.

local two, two_child = e.new_set({
  parametrize = {
    { ":Duet toggle" },
    { ":Duet close" },
    { "<Plug>(duet-toggle)" },
    { "<Plug>(duet-close)" },
    { "terminal.keys hide" },
  },
})
T["two windows"] = two

two["hiding from the lower window closes that one"] = function(how)
  if how == "terminal.keys hide" then
    e.setup_terminal(two_child, { keys = { ["<C-x>"] = "hide" } })
  elseif how:sub(1, 1) == "<" then
    two_child.lua("vim.keymap.set('t', '<C-x>', ...)", { how })
  end
  e.cmd(two_child, "Duet")
  e.wait_for_event(two_child, "ready")
  local session = assert(e.session(two_child))
  e.normal_mode(two_child)
  e.cmd(two_child, "split")
  local upper = two_child.api.nvim_get_current_win()
  e.cmd(two_child, "wincmd j")
  local lower = two_child.api.nvim_get_current_win()
  eq(two_child.fn.win_findbuf(session.buf), { upper, lower })
  if how:sub(1, 1) == ":" then
    e.cmd(two_child, how:sub(2))
  else
    e.type(two_child, "i")
    e.wait_for_mode(two_child, "t")
    e.type(two_child, "<C-x>")
  end
  eq(
    h.wait(function()
      return not two_child.api.nvim_win_is_valid(lower)
    end, e.TIMEOUT),
    true
  )
  eq(two_child.fn.win_findbuf(session.buf), { upper })
  eq(e.session(two_child).visible, true)
  eq(e.job_running(two_child, session.job), true)
  eq(e.notes(two_child), {})
end

return T
