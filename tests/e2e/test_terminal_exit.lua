-- Acceptance tests of the agent terminal's keys and of the agent's exit (issue #101):
-- terminal.auto_insert, terminal.keys, terminal.close_on_exit, the error shown on an exit,
-- the keys of an exited terminal, and an exit while the terminal is hidden.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local ERROR = vim.log.levels.ERROR

local T = MiniTest.new_set()

---The bytes the agent has read, once it has read all sent so far: a sentinel line is sent,
---and its echo waited for.
---@param child table
---@return string
local function record_now(child)
  e.cmd(child, "Duet send sentinel")
  e.wait_for_terminal(child, "echo: sentinel")
  return e.record(child)
end

---The child's mode once it has handled all that came before: a key is typed, and the mode
---read by a request the child answers from its main loop, after that key. A mode change
---duet made (`:startinsert`) has landed by then.
---@param child table
---@return string
local function settled_mode(child)
  e.type(child, "<Ignore>")
  return child.lua_get("vim.api.nvim_get_mode().mode")
end

---Whether the current window shows a duet terminal.
---@param child table
---@return boolean
local function in_terminal(child)
  return child.lua_get("vim.b.duet_session ~= nil")
end

-- Criterion 10 ------------------------------------------------------------------------

local insert, child = e.new_set()
T["auto_insert"] = insert

insert["on: Terminal mode when the terminal opens and when its window is entered"] = function()
  e.cmd(child, "Duet")
  e.wait_for_mode(child, "t")
  e.type(child, "<C-q>")
  e.wait_for_mode(child, "nt")
  e.type(child, "<C-w>p")
  e.wait_for_mode(child, "n")
  eq(in_terminal(child), false)
  e.type(child, "<C-w>p")
  e.wait_for_mode(child, "t")
  eq(in_terminal(child), true)
end

-- The Terminal mode asked for as the terminal opens must not land in the window the cursor
-- moves to when the terminal goes in the same call (#168).
insert["on: Normal mode in the window left current after an immediate wipe"] = function()
  e.edit(child, "a.txt", { "one" })
  child.lua("vim.cmd('Duet'); vim.cmd('bwipeout!')")
  eq({ in_terminal(child), settled_mode(child) }, { false, "n" })
  eq(vim.fs.basename(e.where(child).name), "a.txt")
end

insert["on: Normal mode in the window left current after an immediate hide"] = function()
  e.edit(child, "a.txt", { "one" })
  child.lua("vim.cmd('Duet'); vim.cmd('Duet')")
  eq({ in_terminal(child), settled_mode(child) }, { false, "n" })
  eq(e.session(child).visible, false)
  eq(vim.fs.basename(e.where(child).name), "a.txt")
end

-- Only a Terminal mode duet asked for is taken back: not one already on when it asked, nor
-- the user's own Insert mode.
insert["on: leaving the terminal keeps an Insert mode asked for elsewhere"] = function()
  e.edit(child, "a.txt", { "one" })
  e.cmd(child, "Duet")
  e.wait_for_mode(child, "t")
  -- Already in Terminal mode: nothing for duet to ask.
  child.lua("vim.cmd('Duet open')")
  e.normal_mode(child)
  child.lua("vim.cmd('startinsert'); vim.cmd('wincmd p')")
  eq({ in_terminal(child), settled_mode(child) }, { false, "i" })
end

insert["on: the user's Insert mode survives the terminal opened and left in one call"] = function()
  e.edit(child, "a.txt", { "one" })
  e.type(child, "i")
  e.wait_for_mode(child, "i")
  child.lua("vim.cmd('Duet'); vim.cmd('wincmd p')")
  eq({ in_terminal(child), settled_mode(child) }, { false, "i" })
end

insert["off: Normal mode when the terminal opens and when its window is entered"] = function()
  e.setup_terminal(child, { auto_insert = false })
  e.cmd(child, "Duet")
  -- Ready: duet has long finished opening the terminal.
  e.wait_for_event(child, "ready")
  eq({ in_terminal(child), settled_mode(child) }, { true, "nt" })
  e.type(child, "<C-w>p")
  e.wait_for_mode(child, "n")
  e.type(child, "<C-w>p")
  eq({ in_terminal(child), settled_mode(child) }, { true, "nt" })
end

-- Criterion 11 ------------------------------------------------------------------------

local keys, keys_child = e.new_set()
T["keys"] = keys

keys["<C-q> leaves Terminal mode"] = function()
  e.cmd(keys_child, "Duet")
  e.wait_for_event(keys_child, "ready")
  e.wait_for_mode(keys_child, "t")
  e.type(keys_child, "<C-q>")
  e.wait_for_mode(keys_child, "nt")
  eq(in_terminal(keys_child), true)
  eq(record_now(keys_child):find("\17", 1, true), nil)
end

keys["a key mapped to hide hides the terminal"] = function()
  e.setup_terminal(keys_child, { keys = { ["<C-x>"] = "hide" } })
  e.cmd(keys_child, "Duet")
  e.wait_for_event(keys_child, "ready")
  e.wait_for_mode(keys_child, "t")
  local session = assert(e.session(keys_child))
  e.type(keys_child, "<C-x>")
  eq(
    h.wait(function()
      return not e.session(keys_child).visible
    end, e.TIMEOUT),
    true
  )
  eq(e.layout(keys_child).layout[1], "leaf")
  eq(e.job_running(keys_child, session.job), true)
  e.wait_for_mode(keys_child, "n")
  eq(record_now(keys_child):find("\24", 1, true), nil)
end

keys["an action set to false leaves the key to the agent"] = function()
  e.setup_terminal(keys_child, { keys = { ["<C-q>"] = false } })
  e.cmd(keys_child, "Duet")
  e.wait_for_event(keys_child, "ready")
  e.wait_for_mode(keys_child, "t")
  local buf = e.session(keys_child).buf
  local mapped = keys_child.lua_get(
    "vim.tbl_filter(function(m) return m.lhs == '<C-Q>' end, vim.api.nvim_buf_get_keymap(..., 't'))",
    { buf }
  )
  eq(mapped, {})
  e.type(keys_child, "<C-q>")
  eq(
    h.wait(function()
      return e.record(keys_child):find("\17", 1, true) ~= nil
    end, e.TIMEOUT),
    true
  )
  eq(e.mode(keys_child), "t")
end

-- Criterion 12 ------------------------------------------------------------------------

local POLICIES = {}
for _, policy in ipairs({ "success", "always", "never" }) do
  for _, code in ipairs({ 0, 3 }) do
    POLICIES[#POLICIES + 1] = { policy, code }
  end
end

local close, close_child = e.new_set({ parametrize = POLICIES })
T["close_on_exit"] = close

close["closes or keeps the terminal"] = function(policy, code)
  e.setup_terminal(close_child, { close_on_exit = policy })
  e.cmd(close_child, "Duet")
  e.wait_for_event(close_child, "ready")
  local session = assert(e.session(close_child))
  e.cmd(close_child, "Duet send /exit " .. code)
  e.wait_for_agent_exit(close_child)
  local closes = policy == "always" or (policy == "success" and code == 0)
  if closes then
    eq(e.session(close_child), nil)
    eq(close_child.api.nvim_buf_is_valid(session.buf), false)
    eq(e.layout(close_child).layout[1], "leaf")
    eq(in_terminal(close_child), false)
  else
    local now = assert(e.session(close_child))
    eq({ now.id, now.exit_code, now.visible, now.window }, { session.id, code, true, session.window })
    e.wait_for_mode(close_child, "nt")
  end
  local notes = e.notes(close_child)
  if code == 0 then
    eq(notes, {})
  else
    eq(#notes, 1)
    eq(notes[1].level, ERROR)
    eq(vim.startswith(notes[1].msg, "[duet] fake exited with code 3: see the terminal output\n"), true)
    -- A hint about the keys of the kept terminal only.
    eq(notes[1].msg:find("In the terminal, press i", 1, true) ~= nil, not closes)
  end
end

-- Criterion 13 ------------------------------------------------------------------------

local output, out_child =
  e.new_set({ agent_env = { FAKE_AGENT_PRINT = "zero\none\ntwo\nthree\nfour\nboom", FAKE_AGENT_EXIT = "3" } })
T["error exit"] = output

output["shows the code, its reason and the last lines of output"] = function()
  e.cmd(out_child, "Duet")
  e.wait_for_agent_exit(out_child)
  eq(
    h.wait(function()
      return #e.notes(out_child) > 0
    end, e.TIMEOUT),
    true
  )
  eq(e.notes(out_child), {
    {
      msg = "[duet] fake exited with code 3: see the terminal output\none\ntwo\nthree\nfour\nboom\n"
        .. "In the terminal, press i to restart the agent or q to close it.",
      level = ERROR,
    },
  })
end

local reasons, reason_child = e.new_set()
T["error exit reason"] = reasons

reasons["names the signal that killed the agent"] = function()
  e.cmd(reason_child, "Duet")
  e.wait_for_event(reason_child, "ready")
  local pid = e.wait_for_info(reason_child).pid
  vim.uv.kill(pid, "sigkill")
  e.wait_for_agent_exit(reason_child)
  local notes = e.notes(reason_child)
  eq(#notes, 1)
  eq(notes[1].level, ERROR)
  eq(notes[1].msg:match("^[^\n]*"), "[duet] fake exited with code 137: killed (SIGKILL)")
end

reasons["says the command was not found"] = function()
  reason_child.lua(
    "require('duet').setup(...)",
    { { agent = "fake", agents = { fake = { cmd = { "sh", "-c", "exec duet-no-such-command" } } } } }
  )
  e.cmd(reason_child, "Duet")
  e.wait_for_agent_exit(reason_child)
  local notes = e.notes(reason_child)
  eq(#notes, 1)
  eq(notes[1].level, ERROR)
  local lines = vim.split(notes[1].msg, "\n")
  eq(lines[1], "[duet] fake exited with code 127: command not found")
  -- The shell's own words, which differ between shells.
  eq(notes[1].msg:find("duet-no-such-command", 1, true) ~= nil, true)
end

-- Criterion 14 ------------------------------------------------------------------------

local exited, exited_child = e.new_set()
T["exited terminal"] = exited

---Start the agent, and make it exit with code 3 while its terminal is shown.
---@param c table child
---@return duet.e2e.Session session
local function exit_shown(c)
  e.cmd(c, "Duet")
  e.wait_for_event(c, "ready")
  local session = assert(e.session(c))
  e.cmd(c, "Duet send /exit 3")
  e.wait_for_agent_exit(c)
  e.wait_for_mode(c, "nt")
  return session
end

exited["i restarts the agent in the same window"] = function()
  local old = exit_shown(exited_child)
  e.type(exited_child, "i")
  e.wait_for_event(exited_child, "ready", 2)
  local new = assert(e.session(exited_child))
  eq(new.id ~= old.id, true)
  eq({ new.window, new.visible, new.job ~= nil }, { old.window, true, true })
  e.wait_for_mode(exited_child, "t")
  eq(exited_child.api.nvim_buf_is_valid(old.buf), false)
end

exited["q closes the terminal and ends the session"] = function()
  local old = exit_shown(exited_child)
  e.type(exited_child, "q")
  eq(
    h.wait(function()
      return e.session(exited_child) == nil
    end, e.TIMEOUT),
    true
  )
  eq(exited_child.api.nvim_buf_is_valid(old.buf), false)
  eq(e.layout(exited_child).layout[1], "leaf")
  eq(in_terminal(exited_child), false)
end

---@type { [1]: string, [2]: table, [3]: string }[] name, terminal.keys, the hint
local HINTS = {
  { "default keys", {}, "In the terminal, press i to restart the agent or q to close it." },
  { "q taken", { q = "hide" }, "In the terminal, press i to restart the agent." },
  { "i taken", { i = "next_link" }, "In the terminal, press a to restart the agent or q to close it." },
  {
    "q taken by normal_mode",
    { q = "normal_mode" },
    "In the terminal, press i to restart the agent or q to close it.",
  },
}

for _, case in ipairs(HINTS) do
  local name, terminal_keys, hint = case[1], case[2], case[3]
  exited["the hint names only the keys mapped: " .. name] = function()
    e.setup_terminal(exited_child, { keys = terminal_keys })
    exit_shown(exited_child)
    local notes = e.notes(exited_child)
    eq(#notes, 1)
    local lines = vim.split(notes[1].msg, "\n")
    eq(lines[#lines], hint)
  end
end

exited["a key mapped in terminal.keys keeps its action"] = function()
  e.setup_terminal(exited_child, { keys = { q = "hide" } })
  local old = exit_shown(exited_child)
  e.type(exited_child, "q")
  eq(
    h.wait(function()
      return not e.session(exited_child).visible
    end, e.TIMEOUT),
    true
  )
  eq(e.session(exited_child).id, old.id)
end

-- Criterion 15 ------------------------------------------------------------------------

local unseen, unseen_child = e.new_set({ parametrize = { { "Duet" }, { "Duet open" } } })
T["exit while hidden"] = unseen

unseen["the terminal is shown first, the next open restarts the agent"] = function(open)
  e.cmd(unseen_child, "Duet")
  -- Ready on screen: a send to an agent that is not shows its terminal.
  e.wait_for_terminal(unseen_child, "fake>")
  e.cmd(unseen_child, "Duet")
  local old = assert(e.session(unseen_child))
  eq(old.visible, false)
  e.cmd(unseen_child, "Duet send /exit 3")
  e.wait_for_agent_exit(unseen_child)
  local notes = e.notes(unseen_child)
  eq(#notes, 1)
  local lines = vim.split(notes[1].msg, "\n")
  eq(lines[#lines], "Run :Duet open to see the output, then press i to restart the agent or q to close it.")

  e.cmd(unseen_child, open)
  local shown = assert(e.session(unseen_child))
  eq({ shown.id, shown.visible, shown.job, shown.exit_code }, { old.id, true, nil, 3 })
  e.wait_for_terminal(unseen_child, "echo: /exit 3")
  if open == "Duet" then
    -- :Duet toggles: hide it, then open it.
    e.cmd(unseen_child, "Duet")
    eq(e.session(unseen_child).visible, false)
  end
  e.cmd(unseen_child, open)
  e.wait_for_event(unseen_child, "ready", 2)
  local new = assert(e.session(unseen_child))
  eq(new.id ~= old.id, true)
  eq({ new.visible, new.job ~= nil }, { true, true })
  eq(#e.notes(unseen_child), 1)
end

-- #193: the window opened on the exited terminal showed the top of the buffer.
unseen["the terminal opens at the end of the output"] = function(open)
  -- An agent that waits, hidden, for a file the case writes, then prints more than its
  -- screen (40 rows) and exits.
  e.setup(unseen_child, {
    agents = {
      fake = {
        cmd = { "sh", "-c", "printf 'fake> '; while [ ! -e go ]; do sleep 0.05; done; seq 1 300; exit 3" },
      },
    },
  })
  e.cmd(unseen_child, "Duet")
  e.wait_for_terminal(unseen_child, "fake>")
  e.cmd(unseen_child, "Duet")
  eq(e.session(unseen_child).visible, false)
  e.write_file(unseen_child, "go", {})
  e.wait_for_agent_exit(unseen_child)
  -- The job's on_exit can run before the terminal buffer holds the end of the output:
  -- Neovim refreshes the buffer on a timer, and 0.11 writes its exit line there after the
  -- exit. Open only once the output is complete, so the case checks where it opens.
  local final = unseen_child.lua_get("vim.fn.has('nvim-0.12') == 1") and "300" or "[Process exited 3]"
  local output_end
  local complete = h.wait(function()
    local lines = e.terminal_lines(unseen_child)
    local last = #lines
    while last > 1 and vim.trim(lines[last]) == "" do
      last = last - 1
    end
    output_end = lines[last]
    return output_end == final
  end, e.TIMEOUT)
  eq({ complete, output_end }, { true, final })

  e.cmd(unseen_child, open)
  local shown = assert(e.session(unseen_child))
  eq({ shown.visible, shown.exit_code }, { true, 3 })
  local view = unseen_child.lua_get(
    [[(function(win)
      local info = vim.fn.getwininfo(win)[1]
      local buf = vim.api.nvim_win_get_buf(win)
      local last = vim.api.nvim_buf_line_count(buf)
      while last > 1 and vim.trim(vim.fn.getbufline(buf, last)[1]) == "" do
        last = last - 1
      end
      local text = vim.fn.getbufline(buf, last)[1]
      local has_300 = false
      for l = info.topline, info.botline do
        has_300 = has_300 or vim.fn.getbufline(buf, l)[1] == "300"
      end
      return {
        cursor = vim.api.nvim_win_get_cursor(win)[1],
        last = last,
        visible = last >= info.topline and last <= info.botline,
        text = text,
        has_300 = has_300,
      }
    end)(...)]],
    { shown.window }
  )
  eq(view.cursor, view.last)
  eq(view.visible, true)
  eq(view.has_300, true)
  eq(view.text, final)
end

return T
