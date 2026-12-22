-- Acceptance tests of sending text (issue #102): `:Duet send`, require("duet").send(), the
-- send queue, the waits for the agent to be ready and to take the paste in, and the ways a
-- send fails. What reached the agent is read from the fake agent's byte record.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local ERROR = vim.log.levels.ERROR
local PASTE_START, PASTE_END = "\27[200~", "\27[201~"

local T = MiniTest.new_set()

---`text` as one bracketed paste, without Enter.
---@param text string
---@return string
local function pasted(text)
  return PASTE_START .. text .. PASTE_END
end

---`text` as one bracketed paste, then Enter.
---@param text string
---@return string
local function sent(text)
  return pasted(text) .. "\r"
end

---Open the agent with `:Duet` and wait until it is ready.
---@param child table
local function open(child)
  e.cmd(child, "Duet")
  e.wait_for_event(child, "ready")
  e.wait_for_terminal(child, "fake>")
end

---Send `text` with require("duet").send() and `opts`, with an `on_done` that appends what it
---gets to `_G.done` in the child (`false` for no error).
---@param child table
---@param text string
---@param opts? table
---@return { ok: boolean|nil, err: string|nil, done: integer } what send() returned, and how
---  many on_done calls had come when it returned
local function api_send(child, text, opts)
  return child.lua(
    [[
    local text, opts = ...
    _G.done = _G.done or {}
    opts.on_done = function(err)
      table.insert(_G.done, err or false)
    end
    local ok, err = require("duet").send(text, opts)
    return { ok = ok or vim.NIL, err = err or vim.NIL, done = #_G.done }
  ]],
    { text, opts or vim.empty_dict() }
  )
end

---The on_done calls so far (see `api_send`).
---@param child table
---@return (string|false)[]
local function done(child)
  return child.lua_get("_G.done or {}")
end

---Wait until on_done has been called `n` times in all (see `api_send`).
---@param child table
---@param n integer
---@param ms? integer
---@return (string|false)[]
local function wait_for_done(child, n, ms)
  if not h.wait(function()
    return #done(child) >= n
  end, ms or e.TIMEOUT) then
    error(("on_done was called %d times, not %d: %s"):format(#done(child), n, vim.inspect(done(child))), 2)
  end
  return done(child)
end

---Whether on_done is called more than `n` times in all, within the longest time a send
---waits after Enter (`settle_ms` in duet.send.delivery) and a margin: a late duplicate call.
---@param child table
---@param n integer
---@return boolean
local function more_done(child, n)
  local settle = child.lua_get("require('duet.send.delivery').timings().settle_ms")
  return h.wait(function()
    return #done(child) > n
  end, settle + 500)
end

---Milliseconds since `start` (from vim.uv.hrtime()).
---@param start number
---@return number
local function since(start)
  return (vim.uv.hrtime() - start) / 1e6
end

-- Criterion 1 ------------------------------------------------------------------------

local command, child = e.new_set()
T[":Duet send"] = command

command["sends the text as one paste, then Enter"] = function()
  open(child)
  e.cmd(child, "Duet send hello world")
  e.wait_for_terminal(child, "echo: hello world")
  eq(e.record(child), sent("hello world"))
  eq(e.notes(child), {})
end

command["with a bang, pastes the text without Enter"] = function()
  open(child)
  e.cmd(child, "Duet! send hello")
  e.wait_for_terminal(child, "fake> hello")
  -- Sends go in order, each once the one before is done: an Enter of the first would be
  -- in the record before the second paste. A send without submit goes after the box's text
  -- (a submitting one would wait for the box to be empty).
  e.cmd(child, "Duet! send  world")
  e.wait_for_terminal(child, "fake> hello world")
  eq(e.record(child), pasted("hello") .. pasted(" world"))
  -- The user submits it.
  e.cmd(child, "Duet open")
  e.type(child, "<CR>")
  e.wait_for_terminal(child, "echo: hello world")
  eq(e.record(child), pasted("hello") .. pasted(" world") .. "\r")
  eq(e.notes(child), {})
end

command["without text asks for it"] = MiniTest.new_set({
  parametrize = { { "Duet send" }, { "Duet send   " }, { "Duet! send" }, { "Duet send -i" } },
})

command["without text asks for it"]["and, cancelled, sends nothing"] = function(ex)
  e.type(child, ":" .. ex .. "<CR>")
  e.wait_for_screen(child, "duet> ")
  e.type(child, "<Esc>")
  e.wait_for_mode(child, "n")
  eq(e.notes(child), {})
  -- No agent was started for it.
  eq(e.session(child), nil)
  eq(e.record(child), "")
end

-- Criterion 2 ------------------------------------------------------------------------

local range, range_child = e.new_set()
T["range"] = range

---Edit a.lua in the project, 10 numbered lines.
---@param c table child
local function edit_file(c)
  e.write_file(c, "a.lua", e.numbered(10))
  e.cmd(c, "edit a.lua")
end

range[":{range}Duet send gives the range to {this}"] = function()
  -- Sent {this} is the reference alone: the lines go only into get_context (and typed placeholders).
  edit_file(range_child)
  e.cmd(range_child, "3,5Duet send explain {this}")
  e.wait_for_terminal(range_child, "echo: explain a.lua:L3-L5")
  eq(e.record(range_child), sent("explain a.lua:L3-L5"))
  eq(e.notes(range_child), {})
end

range["a visual selection gives its lines to {selection} and {this}"] = function()
  edit_file(range_child)
  local filetype = range_child.lua_get("vim.bo.filetype")
  -- `:` in Visual mode puts `'<,'>` on the command line.
  e.type(range_child, "3GVjj:")
  eq(range_child.fn.getcmdline(), "'<,'>")
  e.type(range_child, "Duet send fix {this}: {selection}<CR>")
  e.wait_for_event(range_child, "submit")
  local text = table.concat({
    "fix a.lua:L3-L5:",
    "a.lua:L3-L5",
    "```" .. filetype,
    "line 3",
    "line 4",
    "line 5",
    "```",
  }, "\n")
  eq(e.record(range_child), sent(text))
  eq(e.notes(range_child), {})
end

range["a charwise selection sent from a <Cmd> mapping gives only its characters"] = function()
  edit_file(range_child)
  local filetype = range_child.lua_get("vim.bo.filetype")
  -- A typed `:'<,'>` is whole lines; a <Cmd> mapping keeps the selection (|duet-context|).
  range_child.lua("vim.keymap.set('x', '<F2>', '<Cmd>Duet send fix {selection}<CR>')")
  e.type(range_child, "3G3|vjj<F2>")
  e.wait_for_event(range_child, "submit")
  local text = table.concat({
    "fix",
    "a.lua:L3-L5",
    "```" .. filetype,
    "ne 3",
    "line 4",
    "lin",
    "```",
  }, "\n")
  eq(e.record(range_child), sent(text))
  eq(e.mode(range_child), "n")
  eq(e.notes(range_child), {})
end

-- Criterion 3 ------------------------------------------------------------------------

local clean, clean_child = e.new_set()
T["sanitising"] = clean

clean["control characters, escape sequences and CRLF cannot end the paste or type keys"] = function()
  open(clean_child)
  -- An end marker, an arrow key, Ctrl-C, CRLF, a C1 control (CSI), DEL, a tab and a lone CR.
  local text = "a\27[201~b\27[Ac\3d\r\ne\194\155f\127g\tz\rq"
  eq(api_send(clean_child, text).ok, true)
  wait_for_done(clean_child, 1)
  eq(done(clean_child), { false })
  e.wait_for_event(clean_child, "submit")
  -- The ESC bytes are gone, so `[201~` and `[A` are plain text; line endings are "\n".
  eq(e.record(clean_child), sent("a[201~b[Acd\nef" .. "g\tz\nq"))
  e.wait_for_terminal(clean_child, "echo: a[201~b[Acd")
  -- The agent took one paste and one Enter, with no escape sequence left over. The fake
  -- reports an unfinished one when its 50 ms escape timer fires, so give it time to.
  local leftover = h.wait(function()
    return #vim.tbl_filter(function(event)
      return event == "escape dropped"
    end, e.events(clean_child)) > 0
  end, 300)
  eq(leftover, false)
end

-- Criterion 4 ------------------------------------------------------------------------

local large, large_child = e.new_set()
T["large text"] = large

large["a text of many chunks arrives whole and in order"] = function()
  open(large_child)
  -- About 100 KB of numbered lines, with a two-byte character in each, so chunks end at
  -- different places in the lines.
  local lines = {}
  for i = 1, 2000 do
    lines[i] = ("%05d é the quick brown fox jumps over the lazy dog"):format(i)
  end
  local text = table.concat(lines, "\n")
  eq(#text > 100 * 1024, true)
  -- Pasted only: the fake draws its whole input on the prompt line, which this text takes
  -- far past the bottom of the screen, so the fake would look not ready when Enter is due
  -- (Claude Code shows such a paste as a one-line summary). Enter is covered above.
  eq(api_send(large_child, text, { submit = false }).ok, true)
  eq(wait_for_done(large_child, 1, 20000), { false })
  local want = pasted(text)
  -- on_done comes once the text is written; the agent reads it a little later.
  h.wait(function()
    return #e.record(large_child) >= #want
  end, 20000)
  local record = e.record(large_child)
  eq(#record, #want)
  -- On a mismatch, show where it starts rather than two 100 KB strings.
  local at = 1
  while at <= #want and record:byte(at) == want:byte(at) do
    at = at + 1
  end
  eq({ at = at, got = record:sub(at, at + 40) }, { at = #want + 1, got = "" })
end

-- Criterion 5 ------------------------------------------------------------------------

local queue, queue_child = e.new_set()
T["queue"] = queue

queue["sends made back to back arrive as prompts in order"] = function()
  open(queue_child)
  -- One request: the three are queued before duet writes the first.
  queue_child.lua("vim.cmd('Duet send one'); vim.cmd('Duet send two'); vim.cmd('Duet send three')")
  e.wait_for_event(queue_child, "submit", 3)
  eq(e.record(queue_child), sent("one") .. sent("two") .. sent("three"))
  e.wait_for_terminal(queue_child, "echo: three")
  local echoes = vim.tbl_filter(function(line)
    return vim.startswith(line, "echo: ")
  end, e.terminal_lines(queue_child))
  eq(echoes, { "echo: one", "echo: two", "echo: three" })
  eq(e.notes(queue_child), {})
end

-- Criterion 6 ------------------------------------------------------------------------

local start, start_child = e.new_set()
T["no agent running"] = start

---Make two code windows (a.lua above b.lua), with the cursor in b.lua on line 3, column 4.
---@param c table child
---@return table<string, string> wins the file each window shows, by window id as a string
local function code_windows(c)
  e.write_file(c, "a.lua", e.numbered(10))
  e.write_file(c, "b.lua", e.numbered(10))
  e.cmd(c, "edit a.lua")
  e.cmd(c, "belowright split b.lua")
  e.type(c, "3G4|")
  return c.lua([[
    local wins = {}
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      wins[tostring(win)] = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(win)), ":t")
    end
    return wins
  ]])
end

---The windows of the current tab that show no duet terminal, as `code_windows` gives them,
---and the duet terminal windows.
---@param c table child
---@return table<string, string> code, integer[] terminals
local function windows(c)
  local wins = c.lua([[
    local code, terminals = vim.empty_dict(), {}
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      local buf = vim.api.nvim_win_get_buf(win)
      if vim.b[buf].duet_session ~= nil then
        terminals[#terminals + 1] = win
      else
        code[tostring(win)] = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(buf), ":t")
      end
    end
    return { code = code, terminals = terminals }
  ]])
  return wins.code, wins.terminals
end

start["a send starts the agent and shows its terminal; the cursor stays"] = function()
  local before = code_windows(start_child)
  local where = e.where(start_child)
  eq({ vim.fs.basename(where.name), where.line, where.col }, { "b.lua", 3, 4 })

  e.cmd(start_child, "Duet send hi")
  e.wait_for_terminal(start_child, "echo: hi")
  eq(e.record(start_child), sent("hi"))
  local session = assert(e.session(start_child))
  eq(session.visible, true)
  -- The user's windows are all there, with their files; the agent's window is the one added.
  local code, terminals = windows(start_child)
  eq(code, before)
  eq(terminals, { session.window })
  eq(e.where(start_child), where)
  eq(e.mode(start_child), "n")
  eq(e.notes(start_child), {})
end

start["with focus, the terminal is shown and entered"] = function()
  local before = code_windows(start_child)
  eq(api_send(start_child, "hi", { focus = true }).ok, true)
  local session = assert(e.session(start_child))
  eq(e.where(start_child).win, session.window)
  e.wait_for_mode(start_child, "t")
  e.wait_for_terminal(start_child, "echo: hi")
  eq(e.record(start_child), sent("hi"))
  local code, terminals = windows(start_child)
  eq(code, before)
  eq(terminals, { session.window })
  eq(e.notes(start_child), {})
end

-- Criterion 7 ------------------------------------------------------------------------

local READY_DELAY_MS = 1000

local starting, starting_child = e.new_set({ agent_env = { FAKE_AGENT_READY_DELAY_MS = tostring(READY_DELAY_MS) } })
T["agent starting"] = starting

starting["a send waits until the agent is ready, then is delivered"] = function()
  e.cmd(starting_child, "Duet send hi")
  -- Until the agent is ready, it has read nothing. The record is read before the events,
  -- so a byte read before `ready` is never taken for one read after it.
  local early
  local ready = h.wait(function()
    local record = e.record(starting_child)
    local events = e.events(starting_child)
    if vim.tbl_contains(events, "ready") then
      return true
    elseif record ~= "" then
      early = record
      return true
    end
    return false
  end, e.TIMEOUT)
  eq({ ready, early }, { true, nil })
  e.wait_for_terminal(starting_child, "echo: hi")
  eq(e.record(starting_child), sent("hi"))
  eq(e.notes(starting_child), {})
end

-- Criterions 8 and 11 (failure) -------------------------------------------------------

local READY_TIMEOUT_MS = 500
local NOT_READY = ("terminal: fake is not ready for input after %d ms (answer its prompt in the terminal, then try again)"):format(
  READY_TIMEOUT_MS
)

local never, never_child = e.new_set({
  agent_env = { FAKE_AGENT_NEVER_READY = "1" },
  config = { send = { ready_timeout_ms = READY_TIMEOUT_MS } },
})
T["agent never ready"] = never

never["the send fails after ready_timeout_ms; the queued sends are dropped with one message"] = function()
  -- Taken before the sends: the child measures the timeout from its loop time, which can
  -- lag behind while the command starts the agent.
  local t0 = vim.uv.hrtime()
  never_child.lua("vim.cmd('Duet send one'); vim.cmd('Duet send two'); vim.cmd('Duet send three')")
  eq(
    h.wait(function()
      return #e.notes(never_child) > 0
    end, e.TIMEOUT),
    true
  )
  eq(since(t0) >= READY_TIMEOUT_MS, true)
  -- A send made after them fails the same way, later: by then a message of each dropped
  -- send would be there.
  eq(api_send(never_child, "four").ok, true)
  eq(wait_for_done(never_child, 1), { NOT_READY })
  eq(e.notes(never_child), { { msg = "[duet] " .. NOT_READY, level = ERROR } })
  eq(e.record(never_child), "")
end

never["on_done gets the error, once"] = function()
  local t0 = vim.uv.hrtime()
  eq(api_send(never_child, "one"), { ok = true, err = vim.NIL, done = 0 })
  eq(wait_for_done(never_child, 1), { NOT_READY })
  eq(since(t0) >= READY_TIMEOUT_MS, true)
  -- A second on_done call of the first send would come before this one's.
  api_send(never_child, "two")
  eq(wait_for_done(never_child, 2), { NOT_READY, NOT_READY })
  eq(more_done(never_child, 2), false)
  -- With an on_done, the error is not shown as well.
  eq(e.notes(never_child), {})
  eq(e.record(never_child), "")
end

-- Criterion 9 ------------------------------------------------------------------------

local SUBMIT_DELAY_MS = 600

local delay, delay_child = e.new_set({ config = { send = { submit_delay_ms = SUBMIT_DELAY_MS } } })
T["submit_delay_ms"] = delay

delay["Enter comes no earlier than submit_delay_ms after the send"] = function()
  open(delay_child)
  -- Taken before the send (see the never-ready case).
  local t0 = vim.uv.hrtime()
  e.cmd(delay_child, "Duet send hi")
  local paste_only = false
  eq(
    h.wait(function()
      local record = e.record(delay_child)
      paste_only = paste_only or record == pasted("hi")
      return record == sent("hi")
    end, e.TIMEOUT),
    true
  )
  -- The paste first, Enter on its own later.
  eq(paste_only, true)
  eq(since(t0) >= SUBMIT_DELAY_MS, true)
  e.wait_for_terminal(delay_child, "echo: hi")
end

-- Criterion 10 -----------------------------------------------------------------------

local exited, exited_child = e.new_set()
T["exit not seen"] = exited

exited["a send shows the exited terminal and does not restart the agent"] = function()
  open(exited_child)
  local pid = e.wait_for_info(exited_child).pid
  -- Hide the terminal, then make the agent exit while it is hidden.
  e.cmd(exited_child, "Duet")
  eq(e.session(exited_child).visible, false)
  e.cmd(exited_child, "Duet send /exit 3")
  e.wait_for_agent_exit(exited_child)
  local old = assert(e.session(exited_child))
  eq({ old.visible, old.exit_code }, { false, 3 })
  local notes = #e.notes(exited_child)

  e.cmd(exited_child, "Duet send again")
  local now = assert(e.session(exited_child))
  eq({ now.id, now.visible, now.job, now.exit_code }, { old.id, true, nil, 3 })
  e.wait_for_terminal(exited_child, "echo: /exit 3")
  local new_notes = vim.list_slice(e.notes(exited_child), notes + 1)
  eq(new_notes, { { msg = "[duet] terminal: fake exited: see its terminal, then try again", level = ERROR } })
  -- No new agent, not even one started a little later: the info stays the old agent's,
  -- which got nothing more.
  local restarted = h.wait(function()
    local info = e.agent_info(exited_child)
    return info == nil or info.pid ~= pid or e.session(exited_child).job ~= nil
  end, 500)
  eq(restarted, false)
  eq(e.agent_info(exited_child).pid, pid)
  eq(exited_child.lua_get("#require('duet.terminal').list()"), 1)
  eq(e.record(exited_child), sent("/exit 3"))
  eq(#vim.tbl_filter(function(event)
    return event == "ready"
  end, e.events(exited_child)), 1)
end

-- Criterion 11 (success) --------------------------------------------------------------

local callback, callback_child = e.new_set()
T["on_done"] = callback

callback["is called once, after send() returns, without an error"] = function()
  open(callback_child)
  eq(api_send(callback_child, "one"), { ok = true, err = vim.NIL, done = 0 })
  eq(wait_for_done(callback_child, 1), { false })
  e.wait_for_terminal(callback_child, "echo: one")
  -- A second on_done call of the first send would come before this one's.
  api_send(callback_child, "two")
  eq(wait_for_done(callback_child, 2), { false, false })
  e.wait_for_terminal(callback_child, "echo: two")
  -- Nor later, from a timer: send waits at most its settle time after Enter.
  eq(more_done(callback_child, 2), false)
  eq(e.record(callback_child), sent("one") .. sent("two"))
  eq(e.notes(callback_child), {})
end

return T
