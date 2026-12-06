-- Acceptance tests of context placeholders and prompt templates (issue #103): the built-in
-- `{name}` placeholders, `:Duet send` asking for its text, `:Duet ask` and the `prompts` option, ranges and
-- visual selections, a prompt run from the agent's terminal, empty and unknown
-- placeholders, providers that fail or are registered with duet.context.register(), and
-- the item cap of list placeholders. The built-in input and picker (input() and
-- inputlist()) are answered by typing into them. What reached the agent is read from the
-- fake agent's byte record.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local ERROR, WARN = vim.log.levels.ERROR, vim.log.levels.WARN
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

---Lines joined with "\n".
---@param list string[]
---@return string
local function lines(list)
  return table.concat(list, "\n")
end

---Write a.lua in the project (`content`, default 20 numbered lines) and edit it.
---@param child table
---@param content? string[]
---@return string filetype the filetype the child gives a.lua
local function edit(child, content)
  e.write_file(child, "a.lua", content or e.numbered(20))
  e.cmd(child, "edit a.lua")
  return child.lua_get("vim.bo.filetype")
end

---Type the Ex command `ex` (one that opens the prompt input), wait until the input shows
---`shown` (default "duet> "), then type `keys` into it.
---@param child table
---@param ex string e.g. "Duet send -i hello"
---@param keys string e.g. " world<CR>"
---@param shown? string
local function prompt(child, ex, keys, shown)
  e.type(child, ":" .. ex .. "<CR>")
  e.wait_for_screen(child, shown or "duet> ")
  e.type(child, keys)
end

---Wait until the agent has read `want`, then check that it read exactly that.
---@param child table
---@param want string
local function expect_record(child, want)
  h.wait(function()
    return #e.record(child) >= #want
  end, e.TIMEOUT)
  eq(e.record(child), want)
end

---Wait until the agent has taken `n` submits, then check its record is `want`.
---@param child table
---@param want string
---@param n? integer default 1
local function expect_sent(child, want, n)
  e.wait_for_event(child, "submit", n)
  eq(e.record(child), want)
end

---Check that nothing was sent: no agent was started and it read nothing.
---@param child table
local function expect_nothing_sent(child)
  e.wait_for_mode(child, "n")
  eq(e.session(child), nil)
  eq(e.record(child), "")
end

---Check that the agent read `text` as a paste with no Enter after it: one more paste is
---sent (`:Duet! send x`), and sends go in order, each once the one before is done, so an
---Enter of the first would come before the second paste.
---@param child table
---@param text string
local function expect_pasted_only(child, text)
  e.cmd(child, "Duet! send x")
  expect_record(child, pasted(text) .. pasted("x"))
  eq(vim.tbl_contains(e.events(child), "submit"), false)
end

---Set diagnostics on a file buffer of the project (loaded first), as an LSP would.
---@param child table
---@param rel string
---@param list { lnum: integer, severity: string, message: string }[] lnum 1-based
local function set_diagnostics(child, rel, list)
  child.lua(
    [[
    local rel, list = ...
    local buf = vim.fn.bufadd(rel)
    vim.fn.bufload(buf)
    local ns = vim.api.nvim_create_namespace("duet_e2e_" .. rel)
    local diagnostics = {}
    for i, d in ipairs(list) do
      diagnostics[i] = {
        lnum = d.lnum - 1,
        col = 0,
        severity = vim.diagnostic.severity[d.severity],
        message = d.message,
      }
    end
    vim.diagnostic.set(ns, buf, diagnostics)
  ]],
    { rel, list }
  )
end

-- Criterion 1 ------------------------------------------------------------------------

---Edit a.lua, with a WARN above an ERROR (so only a sort by severity puts the ERROR first),
---and an ERROR in b.lua, another buffer.
---@param child table
local function diagnostics_fixture(child)
  e.write_file(child, "b.lua", e.numbered(5))
  edit(child)
  set_diagnostics(child, "a.lua", {
    { lnum = 3, severity = "WARN", message = "careful" },
    { lnum = 5, severity = "ERROR", message = "boom" },
  })
  set_diagnostics(child, "b.lua", { { lnum = 2, severity = "ERROR", message = "elsewhere" } })
end

---Per placeholder: set the editor up, and return the command to type and what is sent.
---@type table<string, fun(child: table): string, string>
local PLACEHOLDERS = {
  file = function(child)
    edit(child)
    return "Duet send -i Look at {file}", "Look at a.lua"
  end,
  this = function(child)
    edit(child)
    e.type(child, "3G")
    return "Duet send -i Look at {this}", "Look at a.lua:L3"
  end,
  selection = function(child)
    local ft = edit(child)
    return "3,4Duet send -i Look at {selection}",
      lines({ "Look at", "a.lua:L3-L4", "```" .. ft, "line 3", "line 4", "```" })
  end,
  diagnostics = function(child)
    diagnostics_fixture(child)
    -- Only the current buffer's, errors first.
    return "Duet send -i Look at {diagnostics}",
      lines({ "Look at", "a.lua:5: [ERROR] boom", "a.lua:3: [WARN] careful" })
  end,
  diagnostics_all = function(child)
    diagnostics_fixture(child)
    -- Every buffer's, errors first, then by path.
    return "Duet send -i Look at {diagnostics_all}",
      lines({ "Look at", "a.lua:5: [ERROR] boom", "b.lua:2: [ERROR] elsewhere", "a.lua:3: [WARN] careful" })
  end,
  quickfix = function(child)
    e.write_file(child, "b.lua", e.numbered(5))
    edit(child)
    child.lua([[vim.fn.setqflist({
      { filename = "b.lua", lnum = 4, col = 3, text = "second" },
      { filename = "a.lua", lnum = 2, col = 1, text = "first" },
    })]])
    -- In list order.
    return "Duet send -i Look at {quickfix}", lines({ "Look at", "b.lua:4:3: second", "a.lua:2:1: first" })
  end,
  buffers = function(child)
    -- b.lua gets the lower buffer number, so the order is not alphabetical; a scratch
    -- buffer is listed but holds no file.
    e.write_file(child, "a.lua", e.numbered(5))
    e.write_file(child, "b.lua", e.numbered(5))
    e.cmd(child, "edit b.lua")
    e.cmd(child, "enew")
    e.cmd(child, "setlocal buftype=nofile")
    e.cmd(child, "file notes")
    e.cmd(child, "edit a.lua")
    return "Duet send -i Look at {buffers}", lines({ "Look at", "b.lua", "a.lua" })
  end,
}

local placeholders, placeholders_child = e.new_set({
  parametrize = {
    { "file" },
    { "this" },
    { "selection" },
    { "diagnostics" },
    { "diagnostics_all" },
    { "quickfix" },
    { "buffers" },
  },
})
T["placeholders"] = placeholders

placeholders["render in a sent prompt"] = function(name)
  local child = placeholders_child
  local ex, want = PLACEHOLDERS[name](child)
  prompt(child, ex, "<CR>", "duet> " .. ex:match("%-i (.*)$"))
  expect_sent(child, sent(want))
  eq(e.notes(child), {})
end

-- Criterion 2 ------------------------------------------------------------------------

local cmd_prompt, prompt_child = e.new_set()
T[":Duet send without text"] = cmd_prompt

cmd_prompt["sends the text typed into the input"] = function()
  prompt(prompt_child, "Duet send", "hello world<CR>")
  expect_sent(prompt_child, sent("hello world"))
  e.wait_for_terminal(prompt_child, "echo: hello world")
  eq(e.notes(prompt_child), {})
end

cmd_prompt["with text, prefills the input"] = function()
  prompt(prompt_child, "Duet send -i hello", " world<CR>", "duet> hello")
  expect_sent(prompt_child, sent("hello world"))
  eq(e.notes(prompt_child), {})
end

cmd_prompt["cancelled or empty sends nothing"] = MiniTest.new_set({
  parametrize = {
    { "Duet send", "<Esc>" },
    { "Duet send -i hello", "<Esc>" },
    { "Duet send", "<CR>" },
    { "Duet send", "   <CR>" },
  },
})

cmd_prompt["cancelled or empty sends nothing"]["and starts no agent"] = function(ex, keys)
  prompt(prompt_child, ex, keys)
  expect_nothing_sent(prompt_child)
  eq(e.notes(prompt_child), {})
end

cmd_prompt["with a bang, pastes the text without Enter"] = function()
  prompt(prompt_child, "Duet! send -i hello", "<CR>", "duet> hello")
  e.wait_for_terminal(prompt_child, "fake> hello")
  expect_pasted_only(prompt_child, "hello")
  eq(e.notes(prompt_child), {})
end

cmd_prompt["expands the placeholders of the text typed into the input"] = function()
  edit(prompt_child)
  e.type(prompt_child, "3G")
  prompt(prompt_child, "Duet send", "explain {this}<CR>")
  expect_sent(prompt_child, sent("explain a.lua:L3"))
  eq(e.notes(prompt_child), {})
end

cmd_prompt["-i {selection} from a visual <Cmd> mapping sends the exact selection and the question"] = function()
  local ft = edit(prompt_child, { "alpha beta", "gamma delta", "epsilon zeta" })
  prompt_child.lua([[vim.keymap.set("x", "<F2>", "<Cmd>Duet send -i {selection}<CR>")]])
  -- From `b` of beta (column 7) to column 9 of the line below.
  e.type(prompt_child, "1G7|vj9|<F2>")
  e.wait_for_screen(prompt_child, "duet> {selection}")
  e.type(prompt_child, " why?<CR>")
  expect_sent(prompt_child, sent(lines({ "a.lua:L1-L2", "```" .. ft, "beta", "gamma del", "```", "why?" })))
  eq(e.notes(prompt_child), {})
end

cmd_prompt["with a bang and -i, pastes the edited text without Enter"] = function()
  edit(prompt_child)
  e.type(prompt_child, "3G")
  prompt(prompt_child, "Duet! send -i fix {this}", " now<CR>", "duet> fix {this}")
  e.wait_for_terminal(prompt_child, "fake> fix a.lua:L3 now")
  expect_pasted_only(prompt_child, "fix a.lua:L3 now")
  eq(e.notes(prompt_child), {})
end

cmd_prompt[":Duet prompt is an unknown subcommand"] = function()
  e.cmd(prompt_child, "Duet prompt hello")
  local notes = e.notes(prompt_child)
  eq(#notes, 1)
  eq(notes[1].level, ERROR)
  eq(vim.startswith(notes[1].msg, "[duet] unknown subcommand 'prompt'. Available: "), true)
  expect_nothing_sent(prompt_child)
end

-- Criterion 3 ------------------------------------------------------------------------

local ask, ask_child = e.new_set()
T[":Duet ask"] = ask

---Type `:Duet ask`, wait for the picker, and return its rows: those of the screen that
---start with a number.
---@param child table
---@return string[]
local function open_picker(child)
  e.type(child, ":Duet ask<CR>")
  e.wait_for_screen(child, "Type number and <Enter>")
  local items = {}
  for _, row in ipairs(e.screen_lines(child)) do
    if row:match("^%d+: ") then
      items[#items + 1] = vim.trim(row)
    end
  end
  return items
end

ask["shows a picker with the templates and sends the chosen one"] = function()
  edit(ask_child)
  eq(open_picker(ask_child), {
    "1: critique: Review {file}",
    "2: explain: Explain {this}",
    "3: fix: Fix {diagnostics}",
  })
  e.type(ask_child, "1<CR>")
  expect_sent(ask_child, sent("Review a.lua"))
  eq(e.notes(ask_child), {})
end

ask["a cancelled picker sends nothing"] = function()
  edit(ask_child)
  open_picker(ask_child)
  e.type(ask_child, "<CR>")
  expect_nothing_sent(ask_child)
  eq(e.notes(ask_child), {})
end

ask["a name sends that default template"] = MiniTest.new_set({
  parametrize = {
    { "explain", "Explain a.lua:L3" },
    { "fix", "Fix\na.lua:3: [ERROR] boom" },
    { "critique", "Review a.lua" },
  },
})

ask["a name sends that default template"]["rendered"] = function(name, want)
  edit(ask_child)
  e.type(ask_child, "3G")
  set_diagnostics(ask_child, "a.lua", { { lnum = 3, severity = "ERROR", message = "boom" } })
  e.cmd(ask_child, "Duet ask " .. name)
  expect_sent(ask_child, sent(want))
  eq(e.notes(ask_child), {})
end

ask["an unknown name is an error, and sends nothing"] = function()
  edit(ask_child)
  e.cmd(ask_child, "Duet ask nope")
  eq(e.notes(ask_child), {
    { msg = "[duet] ask: unknown prompt 'nope' (available: critique, explain, fix)", level = ERROR },
  })
  expect_nothing_sent(ask_child)
end

ask["review is an unknown prompt unless the user defines it"] = function()
  edit(ask_child)
  e.cmd(ask_child, "Duet ask review")
  eq(e.notes(ask_child), {
    { msg = "[duet] ask: unknown prompt 'review' (available: critique, explain, fix)", level = ERROR },
  })
  expect_nothing_sent(ask_child)
  e.setup(ask_child, { prompts = { review = "Look over {file}" } })
  e.cmd(ask_child, "Duet ask review")
  expect_sent(ask_child, sent("Look over a.lua"))
  eq(#e.notes(ask_child), 1)
end

ask["with a bang, pastes the template without Enter"] = function()
  edit(ask_child)
  e.cmd(ask_child, "Duet! ask critique")
  e.wait_for_terminal(ask_child, "fake> Review a.lua")
  expect_pasted_only(ask_child, "Review a.lua")
  eq(e.notes(ask_child), {})
end

-- Criterion 4 ------------------------------------------------------------------------

local templates, templates_child = e.new_set()
T["prompts option"] = templates

---Prompt names that `:Duet ask <Tab>` completes.
---@param child table
---@return string[]
local function completion(child)
  return child.fn.getcompletion("Duet ask ", "cmdline")
end

templates["adds a template that :Duet ask <name> sends"] = function()
  e.setup(templates_child, { prompts = { mine = "Mine {file}" } })
  edit(templates_child)
  eq(completion(templates_child), { "critique", "explain", "fix", "mine" })
  e.cmd(templates_child, "Duet ask mine")
  expect_sent(templates_child, sent("Mine a.lua"))
  eq(e.notes(templates_child), {})
end

templates["false removes a default from the picker and the completion"] = function()
  e.setup(templates_child, { prompts = { fix = false } })
  edit(templates_child)
  eq(completion(templates_child), { "critique", "explain" })
  eq(open_picker(templates_child), {
    "1: critique: Review {file}",
    "2: explain: Explain {this}",
  })
  e.type(templates_child, "<CR>")
  expect_nothing_sent(templates_child)
  e.cmd(templates_child, "Duet ask fix")
  eq(e.notes(templates_child), {
    { msg = "[duet] ask: unknown prompt 'fix' (available: critique, explain)", level = ERROR },
  })
  eq(e.record(templates_child), "")
end

-- Criterion 5 ------------------------------------------------------------------------

local ranges, ranges_child = e.new_set({ config = { prompts = { sel = "{selection}" } } })
T["ranges"] = ranges

ranges[":{range}Duet ask gives whole lines"] = function()
  local ft = edit(ranges_child)
  e.cmd(ranges_child, "5,9Duet ask explain")
  expect_sent(ranges_child, sent("Explain a.lua:L5-L9"))
  -- A typed `:'<,'>` after a charwise selection is whole lines too.
  e.type(ranges_child, "5G3|vjjjj4|:")
  eq(ranges_child.fn.getcmdline(), "'<,'>")
  e.type(ranges_child, "Duet ask sel<CR>")
  local text = lines({ "a.lua:L5-L9", "```" .. ft, "line 5", "line 6", "line 7", "line 8", "line 9", "```" })
  expect_sent(ranges_child, sent("Explain a.lua:L5-L9") .. sent(text), 2)
  eq(e.notes(ranges_child), {})
end

ranges["a <Cmd> mapping calling ask() gives the exact selection"] = MiniTest.new_set({
  parametrize = {
    { "v", { "beta", "gamma del" } },
    { "V", { "alpha beta", "gamma delta" } },
    { "<C-v>", { "bet", "del" } },
  },
})

ranges["a <Cmd> mapping calling ask() gives the exact selection"]["and leaves visual mode"] = function(key, want)
  local ft = edit(ranges_child, { "alpha beta", "gamma delta", "epsilon zeta" })
  ranges_child.lua("vim.keymap.set('x', '<F2>', \"<Cmd>lua require('duet').ask('sel')<CR>\")")
  -- From `b` of beta (column 7) to column 9 of the line below.
  e.type(ranges_child, "1G7|" .. key .. "j9|<F2>")
  e.wait_for_mode(ranges_child, "n")
  local text = lines({ "a.lua:L1-L2", "```" .. ft, want[1], want[2], "```" })
  expect_sent(ranges_child, sent(text))
  eq(e.notes(ranges_child), {})
end

-- Criterion 6 ------------------------------------------------------------------------

local from_terminal, terminal_child = e.new_set()
T["from the agent terminal"] = from_terminal

from_terminal["a prompt uses the code window's file and no range"] = function()
  -- Two code windows: b.lua above, a.lua below. The agent is opened from a.lua, which is
  -- neither the first window nor the one used before it.
  e.write_file(terminal_child, "a.lua", e.numbered(20))
  e.write_file(terminal_child, "b.lua", e.numbered(20))
  e.cmd(terminal_child, "edit b.lua")
  e.cmd(terminal_child, "belowright split a.lua")
  e.cmd(terminal_child, "wincmd k")
  e.type(terminal_child, "2G")
  e.cmd(terminal_child, "wincmd j")
  e.type(terminal_child, "4G")
  e.cmd(terminal_child, "Duet")
  e.wait_for_event(terminal_child, "ready")
  e.wait_for_terminal(terminal_child, "fake>")
  e.wait_for_mode(terminal_child, "t")
  e.normal_mode(terminal_child)
  prompt(terminal_child, "Duet send -i Look at {this}", "<CR>", "duet> Look at {this}")
  expect_sent(terminal_child, sent("Look at a.lua:L4"))
  eq(e.where(terminal_child).terminal, true)

  -- A range typed in the terminal is about the terminal: {this} is still the cursor line,
  -- and {selection} has nothing, so its line goes.
  e.wait_for_mode(terminal_child, "nt")
  prompt(terminal_child, "1,2Duet send -i {this} {selection}", "<CR>", "duet> {this} {selection}")
  expect_sent(terminal_child, sent("Look at a.lua:L4") .. sent("a.lua:L4"), 2)
  eq(e.notes(terminal_child), {})
end

-- Criterion 7 ------------------------------------------------------------------------

local empty, empty_child = e.new_set({ config = { prompts = { multi = "Review {file}:\n{selection}\nThanks" } } })
T["empty and unknown placeholders"] = empty

empty["a placeholder with nothing drops its line"] = function()
  edit(empty_child)
  e.cmd(empty_child, "Duet ask multi")
  expect_sent(empty_child, sent("Review a.lua:\nThanks"))
  eq(e.notes(empty_child), {})
end

empty["a prompt whose placeholders are all empty sends nothing and says why"] = function()
  edit(empty_child)
  prompt(empty_child, "Duet send -i Refactor {selection}", "<CR>", "duet> Refactor {selection}")
  expect_nothing_sent(empty_child)
  eq(e.notes(empty_child), {
    {
      msg = "[duet] send: nothing to send: {selection} is empty"
        .. " (no range or selection given: use :'<,'> or a visual-mode mapping)",
      level = ERROR,
    },
  })
end

empty["an unknown placeholder stays as typed"] = function()
  edit(empty_child)
  prompt(empty_child, "Duet send -i Look at {foo} in {file}", "<CR>", "duet> Look at {foo} in {file}")
  expect_sent(empty_child, sent("Look at {foo} in a.lua"))
  eq(e.notes(empty_child), {})
end

-- Criterion 8 ------------------------------------------------------------------------

local failing, failing_child = e.new_set()
T["failing provider"] = failing

failing["gives a warning, and the rest of the prompt is sent"] = function()
  edit(failing_child)
  failing_child.lua([[require("duet.context").register("boom", function() error("kaput") end)]])
  prompt(failing_child, "Duet send -i {boom} {file}", "<CR>", "duet> {boom} {file}")
  expect_sent(failing_child, sent("a.lua"))
  local notes = e.notes(failing_child)
  eq(#notes, 1)
  eq(notes[1].level, WARN)
  eq(vim.startswith(notes[1].msg, "[duet] send: {boom} failed: "), true)
  eq(notes[1].msg:find("kaput", 1, true) ~= nil, true)
end

-- Criterion 9 ------------------------------------------------------------------------

local registered, registered_child = e.new_set()
T["registered provider"] = registered

registered["renders through :Duet send -i; once unregistered, stays as typed"] = function()
  edit(registered_child)
  registered_child.lua([[require("duet.context").register("branch", function()
    return { text = "main", data = { branch = "main" } }
  end)]])
  prompt(registered_child, "Duet send -i On {branch}", "<CR>", "duet> On {branch}")
  expect_sent(registered_child, sent("On main"))

  registered_child.lua([[require("duet.context").unregister("branch")]])
  e.wait_for_mode(registered_child, "n")
  -- Another text than the first prompt's, whose row may still be on the screen.
  prompt(registered_child, "Duet send -i Now on {branch}", "<CR>", "duet> Now on {branch}")
  expect_sent(registered_child, sent("On main") .. sent("Now on {branch}"), 2)
  eq(e.notes(registered_child), {})
end

-- Criterion 10 -----------------------------------------------------------------------

local COUNT = 205

---Per list placeholder: fill the list with COUNT items, and return the item lines.
---@type table<string, fun(child: table): string[]>
local LISTS = {
  diagnostics = function(child)
    local list, want = {}, {}
    for i = 1, COUNT do
      list[i] = { lnum = i, severity = "ERROR", message = "d" .. i }
      want[i] = ("a.lua:%d: [ERROR] d%d"):format(i, i)
    end
    set_diagnostics(child, "a.lua", list)
    return want
  end,
  quickfix = function(child)
    local want = {}
    child.lua(
      [[
      local items = {}
      for i = 1, ... do
        items[i] = { filename = "a.lua", lnum = i, col = 1, text = "q" .. i }
      end
      vim.fn.setqflist(items)
    ]],
      { COUNT }
    )
    for i = 1, COUNT do
      want[i] = ("a.lua:%d:1: q%d"):format(i, i)
    end
    return want
  end,
}

-- A big float on a big screen: the fake draws its whole input on its prompt row, and the
-- capped list (~4600 bytes) must not wrap the `fake>` row off the screen, or the next send
-- waits for a ready agent that never shows (#178).
local cap, cap_child = e.new_set({
  parametrize = { { "diagnostics" }, { "quickfix" } },
  config = { terminal = { layout = "float", float = { width = 0.95, height = 0.95 } } },
})
T["item cap"] = cap

---Make the child's screen big enough for the capped list (see above).
local function big_screen(child)
  child.o.columns = 240
  child.o.lines = 80
end

cap["a longer list is cut with '… and N more'"] = function(name)
  edit(cap_child, e.numbered(COUNT + 5))
  local max = cap_child.lua_get("require('duet.context').MAX_ITEMS")
  eq(max, 200)
  local items = LISTS[name](cap_child)
  big_screen(cap_child)
  -- Pasted only, so the case does not depend on how the fake shows a long submit.
  prompt(cap_child, "Duet! send -i {" .. name .. "}", "<CR>", "duet> {" .. name .. "}")
  local want = vim.list_slice(items, 1, max)
  want[#want + 1] = ("… and %d more"):format(COUNT - max)
  expect_record(cap_child, pasted(lines(want)))
  -- The fake keeps its `fake>` row on screen with the paste in its input, so the next send
  -- sees it ready (#178).
  h.wait(function()
    return cap_child.lua_get("require('duet.terminal').current():is_ready()")
  end, e.TIMEOUT)
  expect_pasted_only(cap_child, lines(want))
  eq(e.notes(cap_child), {})
end

return T
