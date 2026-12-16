-- Acceptance cases for the Claude adapter (lua/duet/agents/claude.lua): duet driven from
-- :Duet through the real adapter, which reads the screens of the fake agent's Claude-like
-- mode (tests/e2e/fixtures/claude_screen.lua). Each case covers a rule of the adapter's
-- `read_screen`, or of the waits in duet.send around it.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local NBSP = "\194\160"
local PASTE_START, PASTE_END = "\27[200~", "\27[201~"

---The bytes duet writes to submit `text`: one bracketed paste, then Enter.
---@param text string
---@return string
local function sent(text)
  return PASTE_START .. text .. PASTE_END .. "\r"
end

---How many times the fake agent has had `name`.
---@param child table
---@param name string
---@return integer
local function count(child, name)
  return #vim.tbl_filter(function(event)
    return event == name
  end, e.events(child))
end

---Notifications at ERROR level or above.
---@param child table
---@return { msg: string, level: integer }[]
local function errors(child)
  return vim.tbl_filter(function(note)
    return note.level >= vim.log.levels.ERROR
  end, e.notes(child))
end

---Whether the fake agent had event `a` before event `b` (each the first time).
---@param child table
---@param a string
---@param b string
---@return boolean
local function before(child, a, b)
  local events = e.events(child)
  local ia, ib = vim.fn.index(events, a), vim.fn.index(events, b)
  return ia >= 0 and ib >= 0 and ia < ib
end

---Wait until the adapter reads `want` in the input box (see `e.input_box`).
---@param child table
---@param want string
local function wait_for_box(child, want)
  local seen = h.wait(function()
    return e.input_box(child) == want
  end, e.TIMEOUT)
  if not seen then
    eq(e.input_box(child), want)
  end
end

---Move into the agent's terminal, in terminal mode (`auto_insert`), to type there as the
---user does.
---@param child table
local function focus_terminal(child)
  e.cmd(child, "Duet open")
end

local T = MiniTest.new_set()

-- a. ---------------------------------------------------------------------------------------
local starting, starting_child = e.new_set({ claude = true, agent_env = { FAKE_AGENT_READY_DELAY_MS = "1500" } })
T["text sent while the agent starts"] = starting

starting["is delivered once the input box appears"] = function()
  local child = starting_child
  e.cmd(child, "Duet send hello")
  eq(e.wait_for_prompts(child, 1), { "hello" })
  eq(count(child, "input before ready"), 0)
  eq(e.record(child), sent("hello"))
  eq(e.notes(child), {})
end

-- b. ---------------------------------------------------------------------------------------
-- Without and with a status line below the box: a `❯` in it is not a dialog's choice.
for _, variant in ipairs({ { "no status line", false }, { "a status line", "~/dev ❯ main" } }) do
  local status_line = variant[2]
  local set, child = e.new_set({
    claude = true,
    agent_env = status_line and { FAKE_AGENT_STATUS_LINE = status_line } or nil,
  })
  T["a prompt, " .. variant[1]] = set

  set["is pasted and submitted, and the box is empty afterwards"] = function()
    e.open_claude(child)
    if status_line then
      e.wait_for_terminal(child, "  " .. status_line)
    end
    e.cmd(child, "Duet send hello world")
    eq(e.wait_for_prompts(child, 1), { "hello world" })
    wait_for_box(child, "")
    eq(e.record(child), sent("hello world"))
    eq(e.notes(child), {})
  end
end

-- c, d. ------------------------------------------------------------------------------------
-- #50: an agent that takes a slash command in late (Claude Code did, more so while it
-- starts): a paste before then would join it.
local late, late_child = e.new_set({ claude = true, agent_env = { FAKE_AGENT_COMMAND_DELAY_MS = "300" } })
T["slash commands taken in late"] = late

late["two sent back to back arrive as two prompts"] = function()
  local child = late_child
  e.open_claude(child)
  child.lua([[require("duet").send("/copy"); require("duet").send("/copy")]])
  eq(e.wait_for_prompts(child, 2), { "/copy", "/copy" })
  eq(e.record(child), sent("/copy") .. sent("/copy"))
  eq(count(child, "enter dropped"), 0)
  eq(e.notes(child), {})
end

-- #43: the menu's selected row (`  ❯ /copy …`) is not a dialog's choice. Only the `below`
-- variant (Claude Code 2.1.330's layout) covers that rule of the adapter (in the check of
-- the rows below the box, lua/duet/agents/claude/screen.lua); the `above` variant checks
-- the layout of Claude Code 2.1.332, which draws the menu above the box. The menu is on
-- screen when duet presses Enter: it shows in the frame that shows the paste duet waits for.
for _, where in ipairs({ "above", "below" }) do
  local set, child = e.new_set({ claude = true, agent_env = { FAKE_AGENT_MENU = where } })
  T["a slash command, the menu " .. where .. " the box"] = set

  set["is submitted while the menu is open"] = function()
    e.open_claude(child)
    e.cmd(child, "Duet send /copy")
    eq(e.wait_for_prompts(child, 1), { "/copy" })
    -- The menu's selected row was drawn, on its side of the box, before the command went in.
    e.wait_for_event(child, "submit")
    eq(before(child, "menu " .. where, "submit"), true)
    eq(e.record(child), sent("/copy"))
    eq(e.notes(child), {})
  end
end

-- e. ---------------------------------------------------------------------------------------
local trust, trust_child = e.new_set({ claude = true, agent_env = { FAKE_AGENT_DIALOG = "trust" } })
T["while the trust dialog is up"] = trust

trust["a send waits until the user answers it"] = function()
  local child = trust_child
  e.cmd(child, "Duet")
  e.wait_for_event(child, "dialog")
  e.wait_for_terminal(child, "Yes, I trust this folder")
  e.cmd(child, "Duet send hello")
  focus_terminal(child)
  e.type(child, "<Down>")
  e.wait_for_terminal(child, " ❯ Yes, I trust this folder")
  e.type(child, "<CR>")
  eq(e.wait_for_prompts(child, 1), { "hello" })
  -- Nothing but the user's keys came before the answer: the paste waited for the box.
  eq(e.record(child), "\27[B\r" .. sent("hello"))
  eq(e.notes(child), {})
end

local asking, asking_child = e.new_set({ claude = true, agent_env = { FAKE_AGENT_DIALOG = "permission" } })
T["while a permission question is up"] = asking

---Whether the duet session's terminal is shown in a window.
---@param child table
---@return boolean
local function terminal_shown(child)
  return child.lua_get(
    "require('duet.terminal').current() ~= nil and require('duet.terminal').current():window() ~= nil"
  )
end

asking["a hidden agent is shown"] = function()
  local child = asking_child
  e.cmd(child, "Duet")
  e.wait_for_event(child, "dialog")
  e.wait_for_terminal(child, " ❯ 1. Yes")
  e.cmd(child, "Duet toggle")
  eq(terminal_shown(child), false)
  e.cmd(child, "Duet send hi")
  eq(
    child.lua([[return wait(function()
      local s = require("duet.terminal").current()
      return s ~= nil and s:window() ~= nil
    end)]]),
    true
  )
  -- The user answers what they now see; only then does the text go in.
  focus_terminal(child)
  e.type(child, "1")
  eq(e.wait_for_prompts(child, 1), { "hi" })
  eq(e.record(child), "1" .. sent("hi"))
  eq(errors(child), {})
end

local timeout, timeout_child = e.new_set({
  claude = true,
  agent_env = { FAKE_AGENT_DIALOG = "permission" },
  config = { send = { ready_timeout_ms = 500 } },
})
T["while a question is never answered"] = timeout

timeout["a send times out with an error that says why"] = function()
  local child = timeout_child
  e.cmd(child, "Duet")
  e.wait_for_event(child, "dialog")
  e.cmd(child, "Duet send hello")
  eq(
    child.lua([[return wait(function()
      return vim.iter(_G.notes):any(function(note)
        return note.level == vim.log.levels.ERROR and note.msg:find("not ready for input after 500 ms", 1, true) ~= nil
      end)
    end)]]),
    true
  )
  -- The adapter's reason, before the hint (#319).
  local shown = errors(child)
  eq(#shown, 1)
  local prefix = "[duet] terminal: claude is not ready for input after 500 ms: no input box on screen: "
  local hint = " (answer its prompt in the terminal, then try again)"
  eq(vim.startswith(shown[1].msg, prefix), true)
  eq(vim.endswith(shown[1].msg, hint), true)
  eq(#shown[1].msg > #prefix + #hint, true)
  eq(e.prompts(child), {})
  eq(e.record(child), "")
end

local ask, ask_child = e.new_set({ claude = true, agent_env = { FAKE_AGENT_ASK = "run it" } })
T["a question asked after a prompt"] = ask

ask["holds the next send until it is answered"] = function()
  local child = ask_child
  e.open_claude(child)
  child.lua([[
    _G.done = {}
    local duet = require("duet")
    duet.send("run it", { on_done = function(err) _G.done.first = err or "ok" end })
    duet.send("next", { on_done = function(err) _G.done.next = err or "ok" end })
  ]])
  eq(e.wait_for_prompts(child, 1), { "run it" })
  e.wait_for_event(child, "dialog")
  e.wait_for_terminal(child, " ❯ 1. Yes")
  -- duet is done with the first send (it waited for the box to come back after Enter, which
  -- it doesn't while the question is up), so the next one has had its chance to go in: it
  -- is held.
  eq(
    h.wait(function()
      return child.lua_get("_G.done.first") ~= vim.NIL
    end, e.TIMEOUT),
    true
  )
  eq(child.lua_get("_G.done"), { first = "ok" })
  eq(e.record(child), sent("run it"))
  focus_terminal(child)
  e.type(child, "1")
  eq(e.wait_for_prompts(child, 2), { "run it", "next" })
  eq(e.record(child), sent("run it") .. "1" .. sent("next"))
  eq(
    h.wait(function()
      return child.lua_get("_G.done.next") == "ok"
    end, e.TIMEOUT),
    true
  )
  eq(errors(child), {})
end

-- #334: after a turn in auto mode, Claude Code 2.1.332 draws "Teach auto mode about your
-- environment?" above a live input box (FAKE_AGENT_TEACH). An Enter then picks "1. Yes".
local teach, teach_child = e.new_set({ claude = true, agent_env = { FAKE_AGENT_TEACH = "first" } })
T["the teach auto mode dialog after a turn"] = teach

teach["holds the next send until it is answered"] = function()
  local child = teach_child
  e.open_claude(child)
  child.lua([[
    _G.done = {}
    local duet = require("duet")
    duet.send("first", { on_done = function(err) _G.done.first = err or "ok" end })
    duet.send("second", { on_done = function(err) _G.done.second = err or "ok" end })
  ]])
  eq(e.wait_for_prompts(child, 1), { "first" })
  e.wait_for_event(child, "dialog")
  e.wait_for_terminal(child, "  ❯ 1. Yes")
  eq(
    h.wait(function()
      return child.lua_get("_G.done.first") ~= vim.NIL
    end, e.TIMEOUT),
    true
  )
  -- The next send has had its chance to go in: nothing is pasted, no Enter.
  h.settle(300)
  eq(child.lua_get("_G.done"), { first = "ok" })
  eq(e.record(child), sent("first"))
  eq(e.prompts(child), { "first" })
  focus_terminal(child)
  e.type(child, "2")
  eq(e.wait_for_prompts(child, 2), { "first", "second" })
  eq(e.record(child), sent("first") .. "2" .. sent("second"))
  eq(
    h.wait(function()
      return child.lua_get("_G.done.second") == "ok"
    end, e.TIMEOUT),
    true
  )
  eq(count(child, "dialog closed"), 1)
  eq(errors(child), {})
end

local teach_timeout, teach_timeout_child = e.new_set({
  claude = true,
  agent_env = { FAKE_AGENT_TEACH = "first" },
  config = { log_level = "debug", send = { ready_timeout_ms = 500 } },
})
T["the teach auto mode dialog never answered"] = teach_timeout

teach_timeout["a send times out naming the dialog"] = function()
  local child = teach_timeout_child
  e.open_claude(child)
  e.cmd(child, "Duet send first")
  eq(e.wait_for_prompts(child, 1), { "first" })
  e.wait_for_event(child, "dialog")
  e.cmd(child, "Duet send second")
  eq(
    h.wait(function()
      return #errors(child) > 0
    end, e.TIMEOUT),
    true
  )
  eq(errors(child)[1].msg:find("claude is not ready for input after 500 ms", 1, true) ~= nil, true)
  eq(
    child.lua([[return wait(function()
      local file = io.open(vim.fs.joinpath(vim.fn.stdpath("log"), "duet.log"), "rb")
      local text = file and file:read("*a") or ""
      if file then
        file:close()
      end
      return text:find("not ready for input after 500 ms: a dialog above the input box: choice row", 1, true) ~= nil
    end)]]),
    true
  )
  eq(e.record(child), sent("first"))
  eq(count(child, "dialog closed"), 0)
end

-- f. ---------------------------------------------------------------------------------------
-- The summary shows late (FAKE_AGENT_PASTE_DELAY_MS), and an Enter before it would be lost.
local paste, paste_child = e.new_set({ claude = true, agent_env = { FAKE_AGENT_PASTE_DELAY_MS = "300" } })
T["a multi-line paste"] = paste

paste["is submitted once its summary shows"] = function()
  local child = paste_child
  e.open_claude(child)
  child.lua([[require("duet").send("a\nb\nc\nd")]])
  eq(e.wait_for_prompts(child, 1), { "a\nb\nc\nd" })
  -- The summary was drawn before the prompt went in, and duet's Enter came after it: none
  -- was lost.
  e.wait_for_event(child, "submit")
  eq(before(child, "summary", "submit"), true)
  eq(count(child, "enter dropped"), 0)
  eq(e.record(child), sent("a\nb\nc\nd"))
  eq(e.notes(child), {})
end

-- A paste of three lines is shown as it is, over three rows of the box.
paste["of three lines is submitted once it shows"] = function()
  local child = paste_child
  e.open_claude(child)
  child.lua([[require("duet").send("a\nb\nc")]])
  eq(e.wait_for_prompts(child, 1), { "a\nb\nc" })
  eq(count(child, "enter dropped"), 0)
  eq(e.record(child), sent("a\nb\nc"))
  eq(e.notes(child), {})
end

-- g. ---------------------------------------------------------------------------------------
local LAYOUTS = { { "right" }, { "bottom" }, { "float" } }
for _, layout in ipairs(LAYOUTS) do
  local set, set_child = e.new_set({ claude = true, config = { terminal = { layout = layout[1] } } })
  T["after a resize, layout " .. layout[1]] = set
  set["the agent stays ready"] = function()
    local child = set_child
    e.open_claude(child)
    e.cmd(child, "Duet send one")
    eq(e.wait_for_prompts(child, 1), { "one" })
    -- Resize the terminal's window as a user does: a split along its free side (the right
    -- one narrower, the bottom one taller), a float narrower and lower.
    local size = child.lua(
      [[
      local layout = ...
      local win = require("duet.terminal").current():window()
      if layout == "float" then
        vim.api.nvim_win_set_config(win, {
          width = vim.api.nvim_win_get_width(win) - 20,
          height = vim.api.nvim_win_get_height(win) - 5,
        })
      else
        vim.api.nvim_win_call(win, function()
          vim.cmd(layout == "right" and "vertical resize -20" or "resize +5")
        end)
      end
      return { vim.api.nvim_win_get_width(win), vim.api.nvim_win_get_height(win) }
    ]],
      { layout[1] }
    )
    -- The agent has read its new size and drawn the screen again, for that size: the box
    -- on its last rows, with rules as wide as it. Without a redraw the terminal would only
    -- have reflowed the old rows (rules cut in two) or added blank rows below the footer.
    e.wait_for_event(child, ("resized %dx%d"):format(size[1], size[2]))
    local function screen()
      return child.lua(
        [[local rows = ...
        local s = require("duet.terminal").current()
        return vim.tbl_map(function(line)
          return (line:gsub(" +$", ""))
        end, vim.api.nvim_buf_get_lines(s.buf, -rows - 1, -1, false))]],
        { size[2] }
      )
    end
    local rule = string.rep("─", size[1])
    local function drawn(rows)
      local n = #rows
      return n == size[2]
        and rows[n - 3] == rule
        and rows[n - 2] == "❯" .. NBSP
        and rows[n - 1] == rule
        and rows[n] == "  ⏵⏵ auto mode on (shift+tab to cycle)"
    end
    if not h.wait(function()
      return drawn(screen())
    end, e.TIMEOUT) then
      error("the screen was not drawn again for " .. vim.inspect(size) .. ":\n" .. table.concat(screen(), "\n"))
    end
    e.cmd(child, "Duet send two")
    eq(e.wait_for_prompts(child, 2), { "one", "two" })
    eq(e.notes(child), {})
  end
end

-- h. ---------------------------------------------------------------------------------------
local ref, ref_child = e.new_set({ claude = true })
T["{this} with a range"] = ref

ref["reaches the agent as a file reference with its lines"] = function()
  local child = ref_child
  vim.fn.writefile({ "1", "2", "3", "4", "5", "6" }, child.project .. "/a.lua")
  e.cmd(child, "edit a.lua")
  e.cmd(child, "2,4Duet send explain {this}")
  eq(e.wait_for_prompts(child, 1), { "explain @a.lua (lines 2-4)" })
  eq(e.notes(child), {})
end

-- An input taller than its box. ---------------------------------------------------------
local tall, tall_child = e.new_set({ claude = true })
T["an input taller than the box"] = tall

tall["takes a send at its end"] = function()
  local child = tall_child
  e.open_claude(child)
  focus_terminal(child)
  for i = 1, 30 do
    e.type(child, ("line %d\\<CR>"):format(i))
  end
  e.wait_for_terminal(child, "  line 30")
  e.wait_for_terminal(child, " more ─")
  e.type(child, "<C-\\><C-N>")
  -- Without submit: a submitting send waits for an empty box. The user submits it.
  e.cmd(child, "Duet! send end")
  e.wait_for_terminal(child, "  end")
  focus_terminal(child)
  e.type(child, "<CR>")
  local prompts = e.wait_for_prompts(child, 1)
  eq(#prompts, 1)
  local lines = vim.split(prompts[1], "\n")
  eq({ #lines, lines[1], lines[#lines] }, { 31, "line 1", "end" })
  eq(e.notes(child), {})
end

-- #184: with `--name`, Claude Code writes the name into the box's top rule (`…─── x ─`), and
-- above a tall input after the scroll label (`─── ↑ N more ───…─── x ─`).
local named, named_child = e.new_set({
  claude = true,
  config = { agents = { claude = { args = { "--name", "x" } } } },
})
T["a session started with --name"] = named

named["takes a send"] = function()
  local child = named_child
  e.open_claude(child)
  e.wait_for_terminal(child, "─ x ─")
  e.cmd(child, "Duet send hello")
  eq(e.wait_for_prompts(child, 1), { "hello" })
  eq(e.record(child), sent("hello"))
  eq(e.notes(child), {})
end

named["takes a send at the end of an input taller than the box"] = function()
  local child = named_child
  e.open_claude(child)
  focus_terminal(child)
  for i = 1, 30 do
    e.type(child, ("line %d\\<CR>"):format(i))
  end
  e.wait_for_terminal(child, "  line 30")
  e.wait_for_terminal(child, " more ─")
  e.wait_for_terminal(child, "─ x ─")
  e.type(child, "<C-\\><C-N>")
  -- Without submit: a submitting send waits for an empty box. The user submits it.
  e.cmd(child, "Duet! send end")
  e.wait_for_terminal(child, "  end")
  focus_terminal(child)
  e.type(child, "<CR>")
  local prompts = e.wait_for_prompts(child, 1)
  eq(#prompts, 1)
  local lines = vim.split(prompts[1], "\n")
  eq({ #lines, lines[1], lines[#lines] }, { 31, "line 1", "end" })
  eq(e.notes(child), {})
end

-- A name longer than the terminal is wide: Claude Code cuts it with `…` and draws no "─"
-- before it, so the top rule starts with a space (` a-…… ─`).
local LONG_NAME = string.rep("long-name-", 20)
local long, long_child = e.new_set({
  claude = true,
  config = { agents = { claude = { args = { "--name", LONG_NAME } } } },
})
T["a session started with a --name longer than the terminal"] = long

long["takes a send"] = function()
  local child = long_child
  e.open_claude(child)
  e.wait_for_terminal(child, "… ─")
  e.cmd(child, "Duet send hello")
  eq(e.wait_for_prompts(child, 1), { "hello" })
  eq(e.record(child), sent("hello"))
  eq(e.notes(child), {})
end

-- #114: the adapter sees exactly the terminal's screen, read once per check. On a short
-- split the box is on the last rows, with older output above them: two sends back to back,
-- taken in late, still arrive as two prompts.
local short, short_child = e.new_set({
  claude = true,
  agent_env = { FAKE_AGENT_COMMAND_DELAY_MS = "300" },
  config = { terminal = { layout = "bottom" } },
})
T["on a short split"] = short

short["two sends back to back arrive as two prompts"] = function()
  local child = short_child
  e.open_claude(child)
  e.cmd(child, "Duet send one")
  eq(e.wait_for_prompts(child, 1), { "one" })
  local size = child.lua([[
    local win = require("duet.terminal").current():window()
    vim.api.nvim_win_set_height(win, 10)
    return { vim.api.nvim_win_get_width(win), vim.api.nvim_win_get_height(win) }
  ]])
  e.wait_for_event(child, ("resized %dx%d"):format(size[1], size[2]))
  child.lua([[require("duet").send("/copy"); require("duet").send("/copy")]])
  eq(e.wait_for_prompts(child, 3), { "one", "/copy", "/copy" })
  eq(count(child, "enter dropped"), 0)
  eq(e.notes(child), {})
end

-- #127: Claude Code takes Enter after a trailing `\` as "insert a newline", pasted text
-- included: the adapter adds a space after it, so the text is submitted with its `\` kept.
local backslash, backslash_child = e.new_set({ claude = true })
T["a text that ends with a backslash"] = backslash

backslash["is submitted, and the next send is a prompt of its own"] = function()
  local child = backslash_child
  e.open_claude(child)
  e.cmd(child, [[Duet send look at C:\tmp\]])
  e.cmd(child, "Duet send next")
  eq(e.wait_for_prompts(child, 2), { [[look at C:\tmp\ ]], "next" })
  eq(e.record(child), sent([[look at C:\tmp\ ]]) .. sent("next"))
  eq(e.notes(child), {})
end

backslash["is pasted as it is without submit"] = function()
  local child = backslash_child
  e.open_claude(child)
  e.cmd(child, [[Duet! send look at C:\tmp\]])
  wait_for_box(child, [[look at C:\tmp\]])
  eq(e.record(child), PASTE_START .. [[look at C:\tmp\]] .. PASTE_END)
  eq(e.prompts(child), {})
end

-- #114: a send that times out waiting for the agent leaves the adapter's reason in duet.log.
local reason, reason_child = e.new_set({
  claude = true,
  agent_env = { FAKE_AGENT_DIALOG = "permission" },
  config = { log_level = "debug", send = { ready_timeout_ms = 500 } },
})
T["a send that times out"] = reason

reason["logs why the agent was not ready"] = function()
  local child = reason_child
  e.cmd(child, "Duet")
  e.wait_for_event(child, "dialog")
  e.cmd(child, "Duet send hello")
  eq(
    child.lua([[return wait(function()
      local file = io.open(vim.fs.joinpath(vim.fn.stdpath("log"), "duet.log"), "rb")
      local text = file and file:read("*a") or ""
      if file then
        file:close()
      end
      return text:find("not ready for input after 500 ms: no input box on screen", 1, true) ~= nil
    end)]]),
    true
  )
  eq(e.record(child), "")
end

-- #186: an adapter that can no longer read the agent's screen (an update of the agent can
-- break it, as #184 did). With send.on_ready_timeout = "send", sends still go through.
local BLIND_TIMEOUT_MS = h.timeout(1000)

---Register the Claude adapter again, as |duet-send-troubleshooting| shows, with a
---`read_screen` that never finds the agent ready, whatever it shows.
---@param child table
---@param why? string the reason it gives, default "cannot read the screen"
local function break_screen_reading(child, why)
  child.lua(
    [[
    local claude, reason = require("duet.agents.claude"), ...
    require("duet.agents").register(vim.tbl_extend("force", claude, {
      read_screen = function()
        return { ready = false, reason = reason }
      end,
    }))
  ]],
    { why or "cannot read the screen" }
  )
end

local blind, blind_child = e.new_set({
  claude = true,
  config = { send = { on_ready_timeout = "send", ready_timeout_ms = BLIND_TIMEOUT_MS } },
})
T["send.on_ready_timeout send"] = blind

blind["delivers the sends to an agent whose screen never reads ready"] = function()
  local child = blind_child
  -- A long reason is cut in the warning (#319).
  local long_reason = "cannot read the screen: " .. ("x"):rep(100)
  break_screen_reading(child, long_reason)
  e.open_claude(child)
  local t0 = vim.uv.hrtime()
  e.cmd(child, "Duet send one")
  e.cmd(child, "Duet send two")
  eq(e.wait_for_prompts(child, 2, e.TIMEOUT + 2 * BLIND_TIMEOUT_MS), { "one", "two" })
  -- Each one waited for the agent to read as ready first.
  eq((vim.uv.hrtime() - t0) / 1e6 >= 2 * BLIND_TIMEOUT_MS, true)
  eq(e.record(child), sent("one") .. sent("two"))
  eq(e.notes(child), {
    {
      msg = ("[duet] send: claude never read as ready (%s…): sending without waiting (send.on_ready_timeout)"):format(
        long_reason:sub(1, 99)
      ),
      level = vim.log.levels.WARN,
    },
  })
end

-- Long enough for the fake to show its box, which takes it well under a second.
local START_TIMEOUT_MS = h.timeout(4000)
local starts_blind, starts_blind_child = e.new_set({
  claude = true,
  config = { send = { on_ready_timeout = "send", ready_timeout_ms = START_TIMEOUT_MS } },
})
T["send.on_ready_timeout send, agent not running"] = starts_blind

starts_blind["a send that starts the agent waits ready_timeout_ms, then is delivered"] = function()
  local child = starts_blind_child
  break_screen_reading(child)
  e.cmd(child, "Duet send hello")
  e.wait_for_event(child, "ready")
  eq(e.wait_for_prompts(child, 1, e.TIMEOUT + START_TIMEOUT_MS), { "hello" })
  eq(count(child, "input before ready"), 0)
  eq(e.record(child), sent("hello"))
  eq(e.notes(child), {
    {
      msg = "[duet] send: claude never read as ready (cannot read the screen): sending without waiting (send.on_ready_timeout)",
      level = vim.log.levels.WARN,
    },
  })
end

local asks_blind, asks_blind_child = e.new_set({
  claude = true,
  agent_env = { FAKE_AGENT_ASK = "run it" },
  config = { send = { on_ready_timeout = "send", ready_timeout_ms = BLIND_TIMEOUT_MS } },
})
T["send.on_ready_timeout send, a question"] = asks_blind

asks_blind["once the agent has read as ready, a send held by a dialog fails"] = function()
  local child = asks_blind_child
  e.open_claude(child)
  e.cmd(child, "Duet send run it")
  eq(e.wait_for_prompts(child, 1), { "run it" })
  e.wait_for_terminal(child, " ❯ 1. Yes")
  e.cmd(child, "Duet send next")
  eq(
    h.wait(function()
      return #errors(child) > 0
    end, e.TIMEOUT + BLIND_TIMEOUT_MS),
    true
  )
  eq(errors(child)[1].msg:find("claude is not ready for input", 1, true) ~= nil, true)
  -- The dialog got nothing: Enter would have answered it.
  eq(e.record(child), sent("run it"))
  eq(count(child, "dialog closed"), 0)
end

local strict, strict_child = e.new_set({ claude = true, config = { send = { ready_timeout_ms = BLIND_TIMEOUT_MS } } })
T["send.on_ready_timeout fail"] = strict

strict["the send to an agent whose screen never reads ready fails"] = function()
  local child = strict_child
  break_screen_reading(child)
  e.open_claude(child)
  e.cmd(child, "Duet send one")
  eq(
    h.wait(function()
      return #errors(child) > 0
    end, e.TIMEOUT + BLIND_TIMEOUT_MS),
    true
  )
  eq(errors(child)[1].msg:find("claude is not ready for input", 1, true) ~= nil, true)
  eq(e.record(child), "")
end

-- #185: a Neovim run from a Claude Code session has the session's variables in its env.
local nested, nested_child = e.new_set({
  claude = true,
  env = {
    CLAUDECODE = "1",
    CLAUDE_CODE_SESSION_ID = "outer",
    CLAUDE_PID = "1",
    CLAUDE_CONFIG_DIR = "/claude-config",
    TERM = "tmux-256color",
  },
  agent_env = { CLAUDE_PID = "42" },
})
T["an editor started from a Claude Code session"] = nested

nested["starts claude without the session's variables, with the user's and the config's"] = function()
  local child = nested_child
  eq(child.lua_get("vim.env.CLAUDECODE"), "1")
  child.o.termguicolors = true
  e.open_claude(child)
  local env = e.wait_for_info(child).env
  eq({ env.CLAUDECODE, env.CLAUDE_CODE_SESSION_ID }, { nil, nil })
  eq({ env.CLAUDE_PID, env.CLAUDE_CONFIG_DIR }, { "42", "/claude-config" })
  -- The rest of the editor's env is still there.
  eq({ env.HOME, env.NVIM }, { child.lua_get("vim.env.HOME"), child.v.servername })
  -- Neovim's terminal sets TERM and COLORTERM (for 'termguicolors'), not the editor's.
  eq({ env.TERM, env.COLORTERM }, { "xterm-256color", "truecolor" })
  eq(e.notes(child), {})
end

-- #207: while `:tabclose` runs, Neovim lays the remaining tab out with the tabline for a
-- moment, which leaves an alt-screen agent (Claude Code) drawing one row off. duet makes the
-- agent redraw: the pty a row smaller, then its size again; a send waits for that.
local tabs, tabs_child = e.new_set({ claude = true })
T["after a tab closes"] = tabs

---The size Neovim gives the agent's terminal: its window's, `{ columns, rows }`.
---@param child table
---@return integer[]
local function terminal_size(child)
  return child.lua([[
    local win = require("duet.terminal").current():window()
    local info = vim.fn.getwininfo(win)[1]
    return { info.width - info.textoff, info.height }
  ]])
end

---The index of the last event `name` of the fake agent, 0 if none.
---@param events string[]
---@param name string
---@return integer
local function last_index(events, name)
  for i = #events, 1, -1 do
    if events[i] == name then
      return i
    end
  end
  return 0
end

---The `resized` events of the fake agent.
---@param child table
---@return string[]
local function resizes(child)
  return vim.tbl_filter(function(event)
    return vim.startswith(event, "resized ")
  end, e.events(child))
end

tabs["the agent redraws: its terminal a row smaller, then its size again"] = function()
  local child = tabs_child
  e.open_claude(child)
  e.cmd(child, "Duet send one")
  eq(e.wait_for_prompts(child, 1), { "one" })
  local seen = #resizes(child)
  e.cmd(child, "tabnew")
  e.cmd(child, "tabclose")
  local size = terminal_size(child)
  local smaller = ("resized %dx%d"):format(size[1], size[2] - 1)
  local same = ("resized %dx%d"):format(size[1], size[2])
  -- After the close: the smaller size, then the same again (Neovim's own resize during
  -- :tabclose may add one, on some systems, but never the smaller size).
  local function redrawn()
    local events = resizes(child)
    local at = vim.fn.index(events, smaller, seen)
    return at >= 0 and vim.fn.index(events, same, at + 1) > at
  end
  h.wait(redrawn, e.TIMEOUT)
  if not redrawn() then
    eq(vim.list_slice(resizes(child), seen + 1), { smaller, same })
  end
  -- The repaint ends a moment after that, once the agent has had time to redraw.
  eq(child.lua("return _G.wait(function() return not require('duet.terminal').current():repainting() end)"), true)
  eq(e.notes(child), {})
end

tabs["a multi-line send in the turn the tab closes is submitted after the redraw"] = function()
  local child = tabs_child
  e.open_claude(child)
  e.cmd(child, "Duet send one")
  eq(e.wait_for_prompts(child, 1), { "one" })
  child.lua([[
    vim.cmd("tabnew | tabclose")
    require("duet").send("line one\nline two\nline three")
  ]])
  eq(e.wait_for_prompts(child, 2), { "one", "line one\nline two\nline three" })
  -- The fake saves a prompt before it writes its `submit` event (once the screen is drawn):
  -- wait for that event too, or the events may end before the second submit (#328). Without
  -- this wait the case failed on macOS with the resizes after the only submit read (#332),
  -- though duet had sent only once the repaint was done.
  e.wait_for_event(child, "submit", 2)
  local size = terminal_size(child)
  local events = e.events(child)
  local back = last_index(events, ("resized %dx%d"):format(size[1], size[2]))
  local smaller = last_index(events, ("resized %dx%d"):format(size[1], size[2] - 1))
  if not (smaller > 0 and back > smaller and back < last_index(events, "submit")) then
    -- Show the events: the agent's size back after the smaller one, both before the submit.
    eq(events, "resized to the smaller size, then back, then submit")
  end
  eq(errors(child), {})
end

---With the tabs `setup` (Ex commands, run before the agent opens, so its terminal starts at
---its size), open the agent, go to the last tab, close it and send in the same turn: a close
---that leaves the tabline shown neither marks the agent for a redraw nor resizes it.
---@param child table
---@param setup string
local function close_keeps_tabline(child, setup)
  e.cmd(child, setup)
  e.cmd(child, "tabfirst")
  e.open_claude(child)
  e.cmd(child, "Duet send one")
  eq(e.wait_for_prompts(child, 1), { "one" })
  e.cmd(child, "tablast")
  local earlier = resizes(child)
  local marked = child.lua([[
    vim.cmd("tabclose")
    local marked = require("duet.terminal").current():repainting()
    require("duet").send("line one\nline two")
    return marked
  ]])
  eq(marked, false)
  eq(e.wait_for_prompts(child, 2), { "one", "line one\nline two" })
  eq(resizes(child), earlier)
  eq(errors(child), {})
end

tabs["closing one of three tabs does not resize the agent"] = function()
  close_keeps_tabline(tabs_child, "tabnew | tabnew")
end

tabs["closing a tab with showtabline=2 does not resize the agent"] = function()
  close_keeps_tabline(tabs_child, "set showtabline=2 | tabnew")
end

tabs["a send without a tab change does not resize the agent"] = function()
  local child = tabs_child
  e.open_claude(child)
  e.cmd(child, "Duet send one")
  eq(e.wait_for_prompts(child, 1), { "one" })
  local earlier = resizes(child)
  child.lua([[require("duet").send("line one\nline two")]])
  eq(e.wait_for_prompts(child, 2), { "one", "line one\nline two" })
  eq(resizes(child), earlier)
end

-- A submitting send waits for an empty input box: the user's draft (FAKE_AGENT_DRAFT) is never
-- submitted with duet's text, nor cleared by duet.
local DRAFT = "draft text"

local cleared, cleared_child = e.new_set({
  claude = true,
  agent_env = { FAKE_AGENT_DRAFT = DRAFT, FAKE_AGENT_DRAFT_MS = tostring(h.timeout(2000)) },
  config = { send = { ready_timeout_ms = h.timeout(10000) } },
})
T["a draft in the input box that the user clears"] = cleared

cleared["holds a send, shown, until the box is empty"] = function()
  local child = cleared_child
  e.open_claude(child)
  wait_for_box(child, DRAFT)
  e.cmd(child, "Duet toggle")
  eq(terminal_shown(child), false)
  e.cmd(child, "Duet send hello")
  -- The terminal shows, so the user sees what holds the send.
  eq(
    child.lua([[return wait(function()
      local s = require("duet.terminal").current()
      return s ~= nil and s:window() ~= nil
    end)]]),
    true
  )
  -- Nothing reaches the agent before the user clears the box. The record is read before the
  -- events, so a byte read before `draft cleared` is never taken for one read after it.
  local early
  local done = h.wait(function()
    local record = e.record(child)
    if vim.tbl_contains(e.events(child), "draft cleared") then
      return true
    elseif record ~= "" then
      early = record
      return true
    end
    return false
  end, h.timeout(10000))
  eq({ done, early }, { true, nil })
  -- Then the text goes in alone.
  eq(e.wait_for_prompts(child, 1), { "hello" })
  eq(e.record(child), sent("hello"))
  eq(errors(child), {})
end

local kept, kept_child = e.new_set({
  claude = true,
  agent_env = { FAKE_AGENT_DRAFT = DRAFT },
  config = { send = { ready_timeout_ms = 500 } },
})
T["a draft in the input box that stays"] = kept

kept["fails a send after ready_timeout_ms, drops the queued ones, and leaves the draft"] = function()
  local child = kept_child
  e.open_claude(child)
  wait_for_box(child, DRAFT)
  child.lua("vim.cmd('Duet send one'); vim.cmd('Duet send two'); vim.cmd('Duet send three')")
  eq(
    h.wait(function()
      return #errors(child) > 0
    end, e.TIMEOUT),
    true
  )
  -- One message for the three: the reason names the box and quotes its text, and the hint
  -- fits it.
  h.settle(300)
  eq(errors(child), {
    {
      msg = "[duet] terminal: claude is not ready for input after 500 ms: its input box holds text: "
        .. '"draft text" (clear or submit it in the terminal, then try again)',
      level = vim.log.levels.ERROR,
    },
  })
  eq(e.record(child), "")
  eq(e.prompts(child), {})
  eq(e.input_box(child), DRAFT)
  e.wait_for_terminal(child, "❯" .. NBSP .. DRAFT)
end

kept["a send without submit pastes after the draft"] = function()
  local child = kept_child
  e.open_claude(child)
  wait_for_box(child, DRAFT)
  e.cmd(child, "Duet! send more")
  wait_for_box(child, DRAFT .. "more")
  eq(e.record(child), PASTE_START .. "more" .. PASTE_END)
  eq(e.prompts(child), {})
  eq(errors(child), {})
end

-- Sends during a turn are queued, and the box shows `Press up to edit queued messages`: a
-- placeholder, not text in the way, so the next submitting send goes in at once.
local queue, queue_child = e.new_set({
  claude = true,
  agent_env = { FAKE_AGENT_WORK = "work" },
  config = { send = { ready_timeout_ms = 1000 } },
})
T["sends while the agent works"] = queue

queue["are queued, each one sent"] = function()
  local child = queue_child
  e.open_claude(child)
  e.cmd(child, "Duet send work")
  e.wait_for_event(child, "working")
  e.cmd(child, "Duet send one")
  e.wait_for_event(child, "queued")
  e.wait_for_terminal(child, "❯" .. NBSP .. "Press up to edit queued messages")
  eq(e.input_box(child), "")
  e.cmd(child, "Duet send two")
  eq(e.wait_for_prompts(child, 3), { "work", "one", "two" })
  eq(e.record(child), sent("work") .. sent("one") .. sent("two"))
  eq(errors(child), {})
end

return T
