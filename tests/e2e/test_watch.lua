-- Acceptance tests of reloading the files the agent changes (issue #105): while an agent
-- runs, a file its process rewrites, replaces by rename, or writes in a directory it removed
-- and created again is reloaded in its buffer; unsaved changes are kept and the user asked;
-- a check that would ask waits while the user types; leaving the agent's terminal checks at
-- once; nothing is reloaded without an agent, after the last one ends, or with
-- `watch.enabled = false`; 'autoread' is turned on while watching and put back.
--
-- The fake agent changes the files itself, with its file commands (see its header), sent
-- with `:Duet send`. On Neovim 0.13 and later, Neovim watches 'autoread' files itself and
-- duet only turns 'autoread' on (see |duet-watch|): the same cases run against that, and the
-- few assertions about what only duet's own watching does say so where they branch.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

-- watch.debounce_ms by default.
local DEBOUNCE_MS = 100

---Whether Neovim watches 'autoread' files itself (0.13 and later): duet then leaves the
---watching to it.
---@param child table
---@return boolean
local function native(child)
  return child.lua_get("require('duet.watch').native()")
end

---Absolute path of `rel` in the child's project.
---@param child table
---@param rel string
---@return string
local function path_of(child, rel)
  return vim.fs.joinpath(child.project, rel)
end

---Write `rel` in the project with `lines` and open it in the current window, as the user does.
---@param child table
---@param rel string
---@param lines string[]
local function open_file(child, rel, lines)
  e.write_file(child, rel, lines)
  e.cmd(child, "edit " .. rel)
end

---The lines of the buffer of `rel`; {} without one.
---@param child table
---@param rel string
---@return string[]
local function buffer_lines(child, rel)
  return child.lua(
    [[
    local buf = vim.fn.bufnr(...)
    return buf == -1 and {} or vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  ]],
    { path_of(child, rel) }
  )
end

---The lines of the file `rel` on disk.
---@param child table
---@param rel string
---@return string[]
local function file_lines(child, rel)
  return vim.fn.readfile(path_of(child, rel))
end

---Wait until the buffer of `rel` holds `lines`, for at most `ms` (scaled). Fails the case
---with what it holds if it doesn't.
---@param child table
---@param rel string
---@param lines string[]
---@param ms? integer default `e.TIMEOUT`
local function wait_for_buffer(child, rel, lines, ms)
  if not h.wait(function()
    return vim.deep_equal(buffer_lines(child, rel), lines)
  end, ms or e.TIMEOUT) then
    error(("buffer %s holds %s, not %s"):format(rel, vim.inspect(buffer_lines(child, rel)), vim.inspect(lines)), 2)
  end
end

---Whether `fn` stays true for `ms` (scaled). For what must NOT happen, with nothing that
---comes after it to wait for instead: a watcher that should not reload has no event to wait on.
---@param fn fun(): boolean
---@param ms integer
---@return boolean
local function stays(fn, ms)
  local changed = vim.wait(h.timeout(ms), function()
    return not fn()
  end, 10)
  return not changed
end

-- How long a change that must not reload is given to do so: three debounces and the time
-- the watcher takes to report it.
local QUIET_MS = 3 * DEBOUNCE_MS + 700

---Whether the buffer of `rel` keeps `lines` for QUIET_MS (see `stays`).
---@param child table
---@param rel string
---@param lines string[]
---@return boolean
local function keeps(child, rel, lines)
  return stays(function()
    return vim.deep_equal(buffer_lines(child, rel), lines)
  end, QUIET_MS)
end

---How many times the fake agent has had `name`.
---@param child table
---@param name string
---@return integer
local function count_event(child, name)
  return #vim.tbl_filter(function(ev)
    return ev == name
  end, e.events(child))
end

---Check that duet is not watching: no watcher, and no check of a changed file has run. A
---check would have warned: with 'autoread' off, :checktime of a changed file gives W11
---(without a UI, Neovim keeps the buffer and only warns, see `warning`).
---@param child table
local function not_watching(child)
  local state = child.lua_get("require('duet.watch')._state()")
  eq({ active = state.active, dirs = state.dirs }, { active = false, dirs = {} })
  eq(child.lua_get("vim.v.warningmsg"), "")
end

---The event the fake agent writes once the last command of `line` is done, and how many of
---it there will be then.
---@param child table
---@param line string file commands (see the fake agent's header)
---@return string event, integer count
local function done_event(child, line)
  local commands = vim.split(line, " && ", { plain = true })
  local verb, path = commands[#commands]:match("^/(%a+) (%S+)")
  local name = ("done %s %s"):format(verb, path)
  return name, count_event(child, name) + 1
end

---Have the agent run the file commands of `line` (`:Duet send`), and wait until it has done
---the last one.
---@param child table
---@param line string
local function agent_does(child, line)
  local name, count = done_event(child, line)
  e.cmd(child, "Duet send " .. line)
  e.wait_for_event(child, name, count)
end

---Have the agent run the file commands of `line` `ms` (scaled) after it takes them in
---(`/later`), and wait until it has taken them in. Returns a function that waits until it
---has done the last one, and one that says whether it has.
---@param child table
---@param ms integer
---@param line string
---@return fun() wait, fun(): boolean landed
local function agent_does_later(child, ms, line)
  local name, count = done_event(child, line)
  local submits = count_event(child, "submit") + 1
  e.cmd(child, ("Duet send /later %d %s"):format(h.timeout(ms), line))
  e.wait_for_event(child, "submit", submits)
  return function()
    e.wait_for_event(child, name, count)
  end, function()
    return count_event(child, name) >= count
  end
end

---Open the agent with `:Duet`, wait until it is ready, and go back to the code window, in
---Normal mode.
---@param child table
local function start_agent(child)
  e.cmd(child, "Duet")
  e.wait_for_event(child, "ready")
  e.wait_for_mode(child, "t")
  e.normal_mode(child)
  e.type(child, "<C-w>p")
  e.wait_for_mode(child, "n")
  eq(child.lua_get("vim.bo.buftype"), "")
end

---Wait until duet's watcher of the directory `rel` reports changes. macOS starts the
---watching of a directory (FSEvents) on another thread, so a change right after a watch
---starts can go unseen; a real agent writes long after the buffer is opened. A file no
---buffer shows is written there until duet has it pending, then the check of it is waited
---for. Neovim's own watching (0.13+) watches files, with no such delay.
---@param child table
---@param rel string "." for the project
local function wait_watching(child, rel)
  if native(child) then
    return
  end
  local dir = vim.fs.normalize(path_of(child, rel))
  local probe = vim.fs.joinpath(dir, ".probe")
  local n = 0
  local function pending()
    return vim.tbl_contains(child.lua_get("require('duet.watch')._state().pending"), dir)
  end
  -- Only the probe may make the directory pending: a check from elsewhere (e.g. leaving the
  -- terminal) is waited out first.
  eq(
    h.wait(function()
      return not pending()
    end, e.TIMEOUT),
    true
  )
  local seen = h.wait(function()
    n = n + 1
    vim.fn.writefile({ tostring(n) }, probe)
    return pending()
  end, e.TIMEOUT)
  eq({ "watching " .. rel, seen }, { "watching " .. rel, true })
  eq(
    h.wait(function()
      return not pending()
    end, e.TIMEOUT),
    true
  )
end

---The warning Neovim gave last ('v:warningmsg'). A child has no UI, so the question about a
---changed file (W12, |W11|, |W13|) shows no dialog there: Neovim takes the default answer
---(OK, keep the buffer) at once, and the warning is what tells the user.
---@param child table
---@return string
local function warning(child)
  return child.lua_get("vim.v.warningmsg")
end

---Wait until Neovim has warned with `code` (e.g. "W12") about the file `rel`. Fails the case
---with the last warning if it doesn't.
---@param child table
---@param code string
---@param rel string
local function wait_for_warning(child, code, rel)
  local want = ('%s: Warning: File "%s" has changed'):format(code, rel)
  if not h.wait(function()
    return vim.startswith(warning(child), want)
  end, e.TIMEOUT) then
    error(("the last warning is %q, not %q"):format(warning(child), want), 2)
  end
end

-- Criteria 1 and 10 ------------------------------------------------------------------

local rewrite, rewrite_child = e.new_set()
T["rewrite"] = rewrite

rewrite["reloads at once, without a question, with 'autoread' on while the agent runs"] = function()
  local child = rewrite_child
  open_file(child, "a.txt", { "v1" })
  e.cmd(child, "set noautoread")
  start_agent(child)
  eq(child.lua_get("vim.go.autoread"), true)
  -- Criterion 10: on Neovim 0.13+, the reload below is Neovim's own watching.
  eq(child.lua_get("require('duet.watch')._state().native"), child.fn.has("nvim-0.13") == 1)
  wait_watching(child, ".")
  agent_does(child, "/write a.txt v2 from the agent")
  -- Within the debounce, and the time the watcher takes to report the change.
  wait_for_buffer(child, "a.txt", { "v2 from the agent" }, DEBOUNCE_MS + 900)
  eq(child.api.nvim_get_mode(), { mode = "n", blocking = false })
  eq(child.lua_get("vim.bo.modified"), false)
  eq(warning(child), "")
  eq(e.notes(child), {})

  e.cmd(child, "Duet send /exit")
  e.wait_for_agent_exit(child)
  eq(child.lua_get("vim.go.autoread"), false)
end

-- Criterion 2 ------------------------------------------------------------------------

rewrite["a file replaced by rename is reloaded"] = function()
  local child = rewrite_child
  open_file(child, "a.txt", { "v1" })
  start_agent(child)
  wait_watching(child, ".")
  agent_does(child, "/replace a.txt v2 renamed over")
  wait_for_buffer(child, "a.txt", { "v2 renamed over" })
  eq(warning(child), "")
  -- And again: the file is a new one (inode) now.
  agent_does(child, "/replace a.txt v3 renamed over again")
  wait_for_buffer(child, "a.txt", { "v3 renamed over again" })
end

-- Criterion 3 ------------------------------------------------------------------------

rewrite["unsaved changes are kept, and the user is asked"] = function()
  local child = rewrite_child
  open_file(child, "a.txt", { "v1" })
  start_agent(child)
  wait_watching(child, ".")
  e.type(child, "ccmine<Esc>")
  e.wait_for_mode(child, "n")
  agent_does(child, "/write a.txt theirs")
  wait_for_warning(child, "W12", "a.txt")
  eq(buffer_lines(child, "a.txt"), { "mine" })
  eq(child.lua_get("vim.bo.modified"), true)
  eq(file_lines(child, "a.txt"), { "theirs" })
end

-- Criterion 4 ------------------------------------------------------------------------

rewrite["a buffer opened after the agent started is watched"] = function()
  local child = rewrite_child
  e.write_file(child, "b.txt", { "v1" })
  start_agent(child)
  e.cmd(child, "edit b.txt")
  wait_watching(child, ".")
  agent_does(child, "/write b.txt v2 from the agent")
  wait_for_buffer(child, "b.txt", { "v2 from the agent" })
end

rewrite["a file in a directory made after the agent started is reloaded"] = function()
  local child = rewrite_child
  start_agent(child)
  agent_does(child, "/mkdir new && /write new/c.txt v1")
  e.cmd(child, "edit new/c.txt")
  eq(buffer_lines(child, "new/c.txt"), { "v1" })
  wait_watching(child, "new")
  agent_does(child, "/write new/c.txt v2 from the agent")
  wait_for_buffer(child, "new/c.txt", { "v2 from the agent" })
end

-- Criterion 5 ------------------------------------------------------------------------

rewrite["a directory removed and created again keeps reloading"] = function()
  local child = rewrite_child
  open_file(child, "sub/a.txt", { "v1" })
  start_agent(child)
  wait_watching(child, "sub")
  agent_does(child, "/rm sub && /mkdir sub && /write sub/a.txt v2 in a new directory")
  wait_for_buffer(child, "sub/a.txt", { "v2 in a new directory" })
  wait_watching(child, "sub")
  agent_does(child, "/write sub/a.txt v3 again")
  wait_for_buffer(child, "sub/a.txt", { "v3 again" })
  eq(warning(child), "")
end

-- Criterion 6 ------------------------------------------------------------------------

-- On 0.13+ Neovim's own watching checks at once, whatever the mode (see |duet-watch|).
local function skip_native(child)
  if native(child) then
    MiniTest.skip("Neovim watches 'autoread' files itself here, and does not wait while the user types")
  end
end

local typing, typing_child = e.new_set()
T["while the user types"] = typing

-- b.txt, unchanged, reloads in the same check that leaves a.txt for later: it says the check
-- has run.
typing["in Insert mode, the question waits until they stop"] = function()
  local child = typing_child
  skip_native(child)
  open_file(child, "b.txt", { "b1" })
  open_file(child, "a.txt", { "v1" })
  start_agent(child)
  wait_watching(child, ".")
  -- Typing first, so the change lands while the buffer has unsaved changes.
  e.type(child, "Amine")
  e.wait_for_mode(child, "i")
  eq(child.lua_get("vim.bo.modified"), true)
  agent_does(child, "/write a.txt theirs && /write b.txt b2")
  wait_for_buffer(child, "b.txt", { "b2" })
  eq(child.api.nvim_get_mode(), { mode = "i", blocking = false })
  eq(warning(child), "")
  eq(buffer_lines(child, "a.txt"), { "v1mine" })

  e.type(child, " typed<Esc>")
  wait_for_warning(child, "W12", "a.txt")
  eq(buffer_lines(child, "a.txt"), { "v1mine typed" })
  eq(child.lua_get("vim.bo.modified"), true)
end

typing["on the command line, the question waits until it is closed"] = function()
  local child = typing_child
  skip_native(child)
  open_file(child, "a.txt", { "v1" })
  start_agent(child)
  wait_watching(child, ".")
  e.type(child, "ccmine<Esc>")
  e.wait_for_mode(child, "n")
  local done, landed = agent_does_later(child, 1000, "/write a.txt theirs")
  e.type(child, ":let g:typed = 1")
  e.wait_for_mode(child, "c")
  -- The change must land while the command line is open, not before.
  eq(landed(), false)
  done()
  eq(
    stays(function()
      return child.api.nvim_get_mode().mode == "c" and warning(child) == ""
    end, QUIET_MS),
    true
  )
  e.type(child, "<CR>")
  wait_for_warning(child, "W12", "a.txt")
  eq(child.lua_get("vim.g.typed"), 1)
  eq(buffer_lines(child, "a.txt"), { "mine" })
end

-- Criterion 7 ------------------------------------------------------------------------

-- A debounce so long that only leaving the terminal can check before the case ends.
local leave, leave_child = e.new_set({ config = { watch = { debounce_ms = 60000 } } })
T["leaving the terminal"] = leave

leave["brings the buffers up to date at once"] = function()
  local child = leave_child
  open_file(child, "a.txt", { "v1" })
  e.cmd(child, "Duet")
  e.wait_for_event(child, "ready")
  e.wait_for_mode(child, "t")
  local name, count = done_event(child, "/write a.txt v2 from the agent")
  e.type(child, "/write a.txt v2 from the agent<CR>")
  e.wait_for_event(child, name, count)
  -- duet's own watching waits for the debounce; Neovim's (0.13+) may have reloaded already.
  -- So on 0.13+ this case only shows the buffer is up to date once the user leaves: duet
  -- does no check of its own there (see |duet-watch|), Neovim's watching reloads it.
  if not native(child) then
    eq(buffer_lines(child, "a.txt"), { "v1" })
  end
  e.type(child, "<C-\\><C-n><C-w>p")
  wait_for_buffer(child, "a.txt", { "v2 from the agent" }, 500)
  eq(warning(child), "")
end

-- Criterion 8 ------------------------------------------------------------------------

local idle, idle_child = e.new_set({ config = { terminal = { close_on_exit = "never" } } })
T["without an agent"] = idle

idle["a changed file is not reloaded"] = function()
  local child = idle_child
  e.cmd(child, "set noautoread")
  open_file(child, "a.txt", { "v1" })
  e.write_file(child, "a.txt", { "v2 not from an agent" })
  eq(keeps(child, "a.txt", { "v1" }), true)
  not_watching(child)
end

idle["watching stops when the last session ends"] = function()
  local child = idle_child
  e.cmd(child, "set noautoread")
  open_file(child, "a.txt", { "v1" })
  -- Two sessions, one per git root, each hidden once ready: watching goes on while one runs.
  local first, second = e.git_repo(child, "first"), e.git_repo(child, "second")
  for i, root in ipairs({ first, second }) do
    e.cmd(child, "cd " .. root)
    e.cmd(child, "Duet")
    e.wait_for_event(child, "ready", i)
    -- The agent's ready once its terminal shows the prompt: a send before that reveals it
    -- (the agent is still starting up), and `:Duet send` would then target it from `first`.
    e.wait_for_terminal(child, "fake>")
    e.cmd(child, "Duet")
    e.wait_for_mode(child, "n")
  end
  wait_watching(child, ".")
  e.cmd(child, "Duet send /exit")
  e.wait_for_agent_exit(child)
  eq(e.session(child).root, second)
  eq(e.session(child).visible, false)
  e.cmd(child, "cd " .. first)
  eq(e.session(child).root, first)
  eq(e.session(child).exit_code, nil)
  -- The first agent's cwd is its root.
  agent_does(child, "/write ../a.txt v2 from the first agent")
  wait_for_buffer(child, "a.txt", { "v2 from the first agent" })

  e.cmd(child, "Duet send /exit")
  e.wait_for_agent_exit(child)
  eq(child.lua_get("vim.go.autoread"), false)
  e.write_file(child, "a.txt", { "v3 after the agents" })
  eq(keeps(child, "a.txt", { "v2 from the first agent" }), true)
  not_watching(child)
end

-- Criterion 9 ------------------------------------------------------------------------

local disabled, disabled_child = e.new_set({ config = { watch = { enabled = false } } })
T["watch.enabled = false"] = disabled

disabled["nothing is reloaded and 'autoread' is left alone"] = function()
  local child = disabled_child
  e.cmd(child, "set noautoread")
  open_file(child, "a.txt", { "v1" })
  start_agent(child)
  eq(child.lua_get("vim.go.autoread"), false)
  agent_does(child, "/write a.txt v2 from the agent")
  eq(keeps(child, "a.txt", { "v1" }), true)
  not_watching(child)
end

local no_autoread, no_autoread_child = e.new_set({ config = { watch = { autoread = false } } })
T["watch.autoread = false"] = no_autoread

no_autoread["'autoread' is left alone"] = function()
  local child = no_autoread_child
  e.cmd(child, "set noautoread")
  open_file(child, "a.txt", { "v1" })
  start_agent(child)
  eq(child.lua_get("vim.go.autoread"), false)
  e.cmd(child, "Duet send /exit")
  e.wait_for_agent_exit(child)
  eq(child.lua_get("vim.go.autoread"), false)
end

return T
