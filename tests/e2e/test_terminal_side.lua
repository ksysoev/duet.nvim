-- Acceptance tests of side sessions (issue #748): a second session of an agent beside the
-- project's, held by the feature that started it. No command starts one, so the case is the
-- feature: it starts the session with the documented `duet.terminal.start_side()` and holds it.
-- Everything else goes through what the user and the agent have: the `:Duet` commands, a review's
-- keys, the hide key, the status hooks, the MCP bridge and the hook bridge.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local OWNER = "a test"

-- The child of the case running: each set's hook sets it.
local child

---@param opts duet.e2e.SetOpts
---@return table set
local function new_set(opts)
  local set, own
  opts.hooks = {
    pre_case = function()
      child = own
    end,
  }
  set, own = e.new_set(opts)
  return set
end

---Start a side session, kept in the child as `_G.side`, and wait until its agent is ready.
---@param ready integer how many agents have been ready by then
---@param opts? table over `{ owner = OWNER }`
---@return { id: string, buf: integer, job: integer, run_dir: string }
local function start_side(ready, opts)
  local side = child.lua(
    [[
    _G.side = assert(require("duet.terminal").start_side(...))
    return { id = side.id, buf = side.buf, job = side.job, run_dir = side.run_dir }
  ]],
    { vim.tbl_extend("force", { owner = OWNER }, opts or {}) }
  )
  e.wait_for_event(child, "ready", ready)
  return side
end

---The project's session, nil without one: its id, job and whether it is shown.
---@return { id: string, buf: integer, job: integer, visible: boolean }|nil
local function main()
  local s = child.lua([[
    local s = require("duet.terminal").list({ side = false })[1]
    return s and { id = s.id, buf = s.buf, job = s.job, visible = s:is_visible() } or vim.NIL
  ]])
  return s ~= vim.NIL and s or nil
end

---@return boolean
local function side_visible()
  return child.lua_get("_G.side:is_visible()")
end

---Whether the terminal `buf` shows `text` (its lines joined).
---@param buf integer
---@param text string
---@return boolean
local function shows(buf, text)
  return child.lua_get("h.terminal_text(...)", { buf }):find(text, 1, true) ~= nil
end

---Wait until the project's terminal shows `text`, and check the side one does not.
---@param side { buf: integer }
---@param text string
local function reached_main(side, text)
  eq(
    h.wait(function()
      local session = main()
      return session ~= nil and shows(session.buf, text)
    end, e.TIMEOUT),
    true
  )
  eq(shows(side.buf, text), false)
end

-- Criterion 1 -----------------------------------------------------------------------------

-- What the user did with the side session before each command.
local BEFORE = {
  ["was used last"] = function()
    child.lua("_G.side:show(); _G.side:hide()")
  end,
  ["is the only one shown"] = function()
    child.lua([[
      require("duet.terminal").list({ side = false })[1]:hide()
      _G.side:show()
    ]])
  end,
  ["holds the cursor"] = function()
    child.lua("_G.side:focus()")
  end,
}

local commands = new_set({
  claude = true,
  parametrize = { { "was used last" }, { "is the only one shown" }, { "holds the cursor" } },
})
T["commands reach the project's session when the side one"] = commands

commands["send, toggle, restart and stop"] = function(how)
  e.open_claude(child)
  local first = assert(main())
  e.cmd(child, "wincmd p")
  local side = start_side(2)
  local before = BEFORE[how]

  before()
  e.cmd(child, "Duet send to the main one")
  reached_main(side, "to the main one")
  eq(#e.wait_for_prompts(child, 1), 1)

  before()
  local was = { main = assert(main()).visible, side = side_visible() }
  e.cmd(child, "Duet toggle")
  eq({ main = assert(main()).visible, side = side_visible() }, { main = not was.main, side = was.side })

  before()
  e.cmd(child, "Duet restart")
  e.wait_for_event(child, "ready", 3)
  local second = assert(main())
  eq(second.id ~= first.id, true)
  eq(e.job_running(child, side.job), true)

  before()
  e.cmd(child, "Duet! close")
  eq(main(), nil)
  eq(e.job_running(child, second.job), false)
  eq(e.job_running(child, side.job), true)
  eq(child.lua_get("#require('duet.terminal').list()"), 1)
  eq(e.notes(child), {})
end

local review = new_set({ claude = true })
T["a review"] = review

review["O and q hand the annotations to the project's session"] = function()
  h.git_repo({
    { files = { ["mod.lua"] = { "a", "b", "c" } }, message = "initial" },
    { files = { ["mod.lua"] = { "a", "B", "c" } }, message = "change" },
  }, { root = child.project })
  e.open_claude(child)
  e.cmd(child, "wincmd p")
  local side = start_side(2)
  child.lua("_G.side:hide()")
  ---The review's window with the cursor: "new", or another kind.
  local function in_new_window()
    return child.lua([[
      local view = require("duet.review.ui").current()
      return view ~= nil and view.shown == "mod.lua"
        and view.renderer:windows().new == vim.api.nvim_get_current_win()
    ]])
  end
  e.cmd(child, "Duet review HEAD~1 HEAD")
  e.wait_for_screen(child, "mod.lua")
  eq(
    h.wait(function()
      return child.lua_get("(require('duet.review.ui').current() or {}).shown") == "mod.lua"
    end, e.TIMEOUT),
    true
  )
  e.search(child, "mod.lua")
  e.type(child, "<CR>")
  eq(h.wait(in_new_window, e.TIMEOUT), true)

  ---Annotate line 2, then make the side session the only terminal of the tab, used last.
  ---@param text string
  local function annotate(text)
    e.type(child, "2G", "a", text, "<C-s>")
    child.lua("_G.side:show()")
    eq({ side_visible(), assert(main()).visible, in_new_window() }, { true, false, true })
  end
  annotate("first note")
  e.type(child, "O")
  e.wait_for_prompts(child, 1)
  reached_main(side, "first note")
  annotate("second note")
  e.type(child, "q")
  e.wait_for_prompts(child, 2)
  reached_main(side, "second note")
end

-- Criterion 2 -----------------------------------------------------------------------------

local only = new_set({ claude = true, parametrize = { { "Duet toggle" }, { "Duet send hello there" } } })
T["with only a side session"] = only

only["the command starts the project's, as if no agent ran"] = function(command)
  local side = start_side(1)
  eq(child.lua_get("require('duet').status()"), "")
  child.lua("_G.side:focus()")
  e.cmd(child, command)
  e.wait_for_event(child, "ready", 2)
  local session = assert(main())
  eq({ session.id ~= side.id, session.visible, side_visible() }, { true, true, true })
  if command:find("send", 1, true) then
    reached_main(side, "hello there")
  else
    eq(child.api.nvim_get_current_buf(), session.buf)
  end
  eq(e.job_running(child, side.job), true)
end

-- Criterion 3 -----------------------------------------------------------------------------

---Set duet up with the fake agent and a float of half the editor.
---@param layout string
---@param keys? table<string, string>
local function setup_half_float(layout, keys)
  e.setup_terminal(child, {
    layout = layout,
    float = { width = 0.5, height = 0.5, border = "rounded" },
    keys = keys,
  })
end

---The floats of the current tab: whether it is a duet terminal, and its size.
---@return table[]
local function floats()
  return vim.tbl_map(function(win)
    return { win.duet, win.width, win.height }
  end, e.layout(child).floats)
end

local float = new_set({})
T["the float"] = float

float["is sized by terminal.float beside a split on the right, in either order, and on a resize"] = function()
  setup_half_float("right")
  -- The side one first: showing the main one does not hide it.
  start_side(1)
  -- Half of 120 columns and 38 rows without the border.
  eq(floats(), { { true, 59, 18 } })
  e.cmd(child, "Duet")
  e.wait_for_event(child, "ready", 2)
  eq({ side_visible(), floats() }, { true, { { true, 59, 18 } } })
  local wins = e.layout(child).layout[2]
  eq({ #wins, wins[2][2].duet, wins[2][2].width }, { 2, true, 80 })
  -- Then the side one with the main one shown.
  child.lua("_G.side:hide()")
  eq(floats(), {})
  child.lua("_G.side:show()")
  eq({ side_visible(), assert(main()).visible }, { true, true })
  eq(e.layout(child).layout[2][2][2].width, 80)
  e.cmd(child, "set columns=160")
  eq(
    h.wait(function()
      return vim.deep_equal(floats(), { { true, 79, 18 } })
    end, e.TIMEOUT),
    true
  )
  eq(e.notes(child), {})
end

float["started hidden gets the float's size"] = function()
  setup_half_float("right")
  start_side(1, { hidden = true })
  eq(side_visible(), false)
  local info = e.wait_for_info(child)
  eq({ info.columns, info.rows }, { 59, 18 })
end

float["beside a main one that floats too, the one with the cursor is on top"] = function()
  setup_half_float("float")
  e.cmd(child, "Duet")
  e.wait_for_event(child, "ready")
  start_side(2)
  eq(#floats(), 2)
  -- Neovim raises the float with the cursor only with a UI attached: e.focus() attaches one.
  e.focus(child, true)
  child.lua("_G.side:focus()")
  e.wait_for_screen(child, " fake (side) ")
  e.cmd(child, "Duet open")
  eq(child.api.nvim_get_current_buf(), assert(main()).buf)
  e.wait_for_screen(child, "─ fake ─")
  eq(#floats(), 2)
end

float["over a main one that floats too: :Duet toggle brings the main one up, then hides it"] = function()
  setup_half_float("float")
  e.cmd(child, "Duet")
  e.wait_for_event(child, "ready")
  e.normal_mode(child)
  e.cmd(child, "wincmd p")
  -- Shown over the main one, though the cursor stays outside both.
  start_side(2)
  e.cmd(child, "Duet toggle")
  eq(child.api.nvim_get_current_buf(), assert(main()).buf)
  eq(#floats(), 2)
  e.cmd(child, "Duet toggle")
  eq({ assert(main()).visible, side_visible() }, { false, true })
end

-- Criterion 4 -----------------------------------------------------------------------------

float["the hide key hides it, its agent runs on, and the owner shows it again"] = function()
  setup_half_float("right", { ["<C-x>"] = "hide" })
  e.cmd(child, "Duet")
  e.wait_for_event(child, "ready")
  e.normal_mode(child)
  e.cmd(child, "wincmd p")
  local side = start_side(2)
  child.lua("_G.side:focus()")
  e.wait_for_mode(child, "t")
  e.type(child, "<C-x>")
  eq(
    h.wait(function()
      return not side_visible()
    end, e.TIMEOUT),
    true
  )
  eq({ floats(), assert(main()).visible, e.job_running(child, side.job) }, { {}, true, true })
  child.lua("_G.side:show()")
  eq(floats(), { { true, 59, 18 } })
  eq(child.lua_get("_G.side.buf"), side.buf)
  e.wait_for_screen(child, "fake>")
end

-- Criterion 5 -----------------------------------------------------------------------------

-- No screen check within a case (an hour): a status a hook reported stays.
local status = new_set({
  claude = true,
  config = { title = { enabled = true }, status = { screen_check_ms = 3600 * 1000 } },
})
T["status"] = status

---Wait until the statusline text and the terminal title's icon are these.
---@param text string
---@param icon string
local function wait_status(text, icon)
  local got
  if
    not h.wait(function()
      got = child.lua("return { (require('duet').status({ icons = false })), vim.o.titlestring }")
      return got[1] == text and vim.startswith(got[2], icon)
    end, e.TIMEOUT)
  then
    error(("the status and title are %s, not %q and %q"):format(vim.inspect(got), text, icon), 2)
  end
end

status["a side session's reports leave the project's status and the title alone"] = function()
  local HOURGLASS = vim.fn.nr2char(0xF252)
  child.o.titlestring = "mine"
  -- The side one first: e.claude_hook() runs the hooks of the agent started last.
  local side = start_side(1, { hidden = true })
  e.cmd(child, "Duet")
  e.wait_for_event(child, "ready", 2)
  local session = assert(main())
  child.lua([[
    _G.data = {}
    vim.api.nvim_create_autocmd("User", {
      pattern = "DuetStatus",
      callback = function(args)
        table.insert(_G.data, { args.data.session_id, args.data.status, args.data.side })
      end,
    })
  ]])
  local ASK = { notification_type = "permission_prompt", message = "Claude needs your permission" }
  e.claude_hook(child, "UserPromptSubmit", { prompt = "hi" }, session.id)
  wait_status("busy", HOURGLASS)
  e.claude_hook(child, "Notification", ASK, side.id)
  eq(child.lua_get("_G.wait(function() return require('duet.status').get(_G.side) == 'needs_you' end)"), true)
  -- Longer than the title's poll.
  h.settle(1200)
  wait_status("busy", HOURGLASS)
  child.lua("_G.side:focus()")
  wait_status("busy", HOURGLASS)
  eq(child.lua_get("_G.data[#_G.data]"), { side.id, "needs_you", OWNER })
  eq(
    vim.tbl_map(function(note)
      return note.msg
    end, e.notes(child)),
    { "[duet] claude (side): needs your input" }
  )
  -- With only the side one left, no status, and the user's title is back.
  e.cmd(child, "Duet! close")
  wait_status("", "mine")
  eq(e.job_running(child, side.job), true)
end

-- Criterion 6 -----------------------------------------------------------------------------

local off = new_set({ claude = true })
T["tools and hooks that are off"] = off

local REFUSED = "open_file: turned off in this side session, which belongs to " .. OWNER

---Call `tool` through the bridge: `{ text, is_error }`.
---@param bridge duet.e2e.Bridge
---@param id integer
---@param tool string
---@param args? table
---@return table
local function call(bridge, id, tool, args)
  bridge:request(id, "tools/call", { name = tool, arguments = args or vim.empty_dict() })
  local response = bridge:wait_response(id)
  assert(response.result, "not a result: " .. vim.inspect(response))
  return { response.result.content[1].text, response.result.isError }
end

off["a tool is refused with the reason, also once the session is stopped; others work"] = function()
  e.write_file(child, "a.lua", { "one" })
  e.open_claude(child)
  e.cmd(child, "wincmd p")
  local side = start_side(2, { tools_off = { "open_file" } })
  local bridge = e.start_bridge(child, { session = side.id })
  bridge:initialize()
  eq(call(bridge, 1, "open_file", { path = "a.lua" }), { REFUSED, true })
  eq(child.fn.bufloaded("a.lua"), 0)
  eq(call(bridge, 2, "duet_ping")[2] ~= true, true)
  child.lua("_G.side:stop()")
  eq(call(bridge, 3, "open_file", { path = "a.lua" }), { REFUSED, true })
  eq(child.fn.bufloaded("a.lua"), 0)
  bridge:assert_clean()
  -- The project's session has them all.
  local own = e.start_bridge(child, { session = assert(main()).id })
  own:initialize()
  eq(call(own, 4, "open_file", { path = "a.lua" })[2] ~= true, true)
  eq(child.fn.bufloaded("a.lua"), 1)
end

---The events with a hook in the settings file the agent of `job` got (`--settings`), sorted.
---@param job integer
---@return string[]
local function hook_events(job)
  local pid = child.fn.jobpid(job)
  local args = e.wait_for_info(child, function(agent)
    return agent.pid == pid
  end).args
  local at = vim.fn.index(args, "--settings")
  if at < 0 then
    return {}
  end
  local events = vim.tbl_keys(vim.json.decode(table.concat(vim.fn.readfile(args[at + 2]), "\n")).hooks or {})
  table.sort(events)
  return events
end

off["a hook is not given to the agent, and gives no decision when it runs"] = function()
  e.open_claude(child)
  local given = hook_events(assert(main()).job)
  eq(vim.list_contains(given, "Stop"), true)
  local plan_hooks = vim.tbl_filter(function(event)
    return event == "PreToolUse" or event == "PermissionRequest"
  end, given)
  eq(#plan_hooks, 1)
  e.cmd(child, "wincmd p")
  local side = start_side(2, { hooks_off = { "plan_review", "ask_user", "status", "prompt_context" } })
  eq(hook_events(side.job), {})
  local plan = vim.json.encode({
    session_id = "abc123",
    cwd = child.project,
    hook_event_name = plan_hooks[1],
    tool_name = "ExitPlanMode",
    tool_input = { plan = "# Plan" },
  })
  local hook = e.start_hook(child, "plan_review", plan, { session = side.id })
  eq({ hook:wait_exit(), hook.stdout, hook.stderr }, { 0, "", "" })
  -- No review opened for it.
  eq(#child.api.nvim_list_tabpages(), 1)
  eq(child.lua_get("require('duet.review.ui').current() == nil"), true)
end

-- Criterion 7 -----------------------------------------------------------------------------

local info = new_set({ claude = true })
T[":Duet info"] = info

---The `session:` line of each block `command` prints, with the block's `side:` line when it has one.
---@param command string
---@return string[][]
local function blocks(command)
  return vim.tbl_map(function(block)
    local lines = vim.split(block, "\n")
    return { lines[1], vim.startswith(lines[2], "side:") and lines[2] or nil }
  end, vim.split(child.cmd_capture(command), "\n\n"))
end

info["lists the side session after the project's, marked; alone too, and by agent"] = function()
  local side = start_side(1)
  local marked = { "session: " .. side.id, "side:    belongs to " .. OWNER }
  eq(blocks("Duet info"), { marked })
  e.cmd(child, "Duet")
  e.wait_for_event(child, "ready", 2)
  local own = { "session: " .. assert(main()).id }
  eq(blocks("Duet info"), { own, marked })
  eq(blocks("Duet info claude"), { own, marked })
  eq(e.notes(child), {})
  e.cmd(child, "Duet info codex")
  eq(e.notes(child)[1].msg, "[duet] terminal: no codex session for this project")
end

-- Criterion 8 -----------------------------------------------------------------------------

-- A file opened for a terminal hides every duet float of the tab (issue #754) -----------------

local opened = new_set({})
T["a file opened"] = opened

---Edit a.lua in the code window and write b.lua; set duet up with the project's terminal laid
---out as `layout` (its agent printing `print` at start), run `:Duet`, go back to the code window
---and start a side session, shown over the code.
---@param layout string
---@param print? string
---@return integer code the code window
---@return { id: string, buf: integer, job: integer } side
local function code_under_side(layout, print)
  e.write_file(child, "b.lua", e.numbered(5))
  e.edit(child, "a.lua", { "a" })
  local code = child.api.nvim_get_current_win()
  e.setup(child, {
    terminal = { layout = layout, float = { width = 0.5, height = 0.5, border = "rounded" } },
    agents = { fake = { env = { FAKE_AGENT_PRINT = print } } },
  })
  e.cmd(child, "Duet")
  e.wait_for_event(child, "ready")
  e.normal_mode(child)
  child.api.nvim_set_current_win(code)
  local side = start_side(2)
  eq(#floats(), layout == "float" and 2 or 1)
  return code, side
end

---The name of the buffer `win` shows, without its directory.
---@param win integer
---@return string
local function file_in(win)
  return child.lua_get("vim.fn.fnamemodify(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(...)), ':t')", { win })
end

opened["open_file from the project's agent hides the side float, which stays hidden"] = function()
  local code, side = code_under_side("right")
  local bridge = e.start_bridge(child, { session = assert(main()).id })
  bridge:initialize()
  eq(call(bridge, 1, "open_file", { path = "b.lua", line = 2 })[1], "opened b.lua:2")
  eq({ file_in(code), floats(), side_visible(), e.job_running(child, side.job) }, { "b.lua", {}, false, true })
  eq(assert(main()).visible, true)
  -- Nothing shows it again by itself.
  h.settle(300)
  eq(side_visible(), false)
  bridge:assert_clean()
  eq(e.notes(child), {})
end

opened["a link followed in the project's terminal hides the side float"] = function()
  local code, side = code_under_side("right", "see b.lua:3 now")
  child.lua("assert(require('duet.terminal').list({ side = false })[1]:focus())")
  e.wait_for_terminal(child, "see b.lua:3 now")
  e.normal_mode(child)
  e.search(child, "b.lua")
  e.type(child, "gf")
  eq({ child.api.nvim_get_current_win(), file_in(code), child.fn.line(".") }, { code, "b.lua", 3 })
  eq({ floats(), side_visible(), e.job_running(child, side.job) }, { {}, false, true })
  eq(e.notes(child), {})
end

opened["with the project's terminal floating, open_file from the side session hides both floats"] = function()
  local code, side = code_under_side("float")
  local bridge = e.start_bridge(child, { session = side.id })
  bridge:initialize()
  eq(call(bridge, 1, "open_file", { path = "b.lua" })[1], "opened b.lua")
  eq({ file_in(code), floats(), side_visible(), assert(main()).visible }, { "b.lua", {}, false, false })
  eq(e.job_running(child, side.job), true)
  bridge:assert_clean()
end

opened["an open_file that fails shows both floats again, and the cursor stays where it was"] = function()
  local code, side = code_under_side("float")
  child.lua([[
    vim.api.nvim_create_autocmd("BufReadCmd", {
      pattern = "*/b.lua",
      callback = function() error("cannot read") end,
    })
  ]])
  child.lua("_G.side:focus()")
  e.wait_for_mode(child, "t")
  local bridge = e.start_bridge(child, { session = assert(main()).id })
  bridge:initialize()
  local got = call(bridge, 1, "open_file", { path = "b.lua" })
  eq({ got[1]:find("cannot read", 1, true) ~= nil, got[2] }, { true, true })
  eq({ #floats(), side_visible(), assert(main()).visible }, { 2, true, true })
  eq({ child.api.nvim_get_current_buf(), file_in(code) }, { side.buf, "a.lua" })
  -- Stacked as before: the one with the cursor on top.
  eq(
    child.lua_get([[vim.api.nvim_win_get_config(_G.side:window()).zindex
      > vim.api.nvim_win_get_config(require("duet.terminal").list({ side = false })[1]:window()).zindex]]),
    true
  )
  bridge:assert_clean()
end

local quit = new_set({ parametrize = { { "shown" }, { "hidden" } } })
T[":qa"] = quit

quit["stops the side session's agent and removes its run dir"] = function(how)
  local side = start_side(1, { hidden = how == "hidden" })
  local pid = e.wait_for_info(child).pid
  eq({ e.process_alive(pid), vim.uv.fs_stat(side.run_dir) ~= nil }, { true, true })
  child.api.nvim_input("<C-\\><C-n>:qa<CR>")
  eq(e.wait_for_exit(child), true)
  eq(
    h.wait(function()
      return not e.process_alive(pid)
    end, e.TIMEOUT),
    true
  )
  eq(vim.uv.fs_stat(side.run_dir), nil)
end

return T
