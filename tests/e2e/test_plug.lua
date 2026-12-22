-- Acceptance tests of the <Plug>(duet-…) mappings (issue #442): defined by plugin/duet.lua
-- without loading a duet module, each runs its :Duet command, and the Visual-mode ones keep
-- the exact selection. Toggle and close are Terminal-mode ones too (#470): from the agent's
-- terminal they hide it, and the key never reaches the agent. The user's keys are mapped to
-- them as a user does, with vim.keymap.set() and its default (a noremap mapping, which Vim
-- still remaps through a <Plug> rhs).

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local PASTE_START, PASTE_END = "\27[200~", "\27[201~"

-- Every mapping: its name, a mode it is defined in, and the :Duet arguments it runs.
local PLUGS = {
  { "toggle", "n", "toggle" },
  { "toggle", "t", "toggle" },
  { "open", "n", "open" },
  { "close", "n", "close" },
  { "close", "t", "close" },
  { "restart", "n", "restart" },
  { "send", "n", "send" },
  { "send", "x", "send" },
  { "send-selection", "x", "send -i {selection}" },
  { "ask", "n", "ask" },
  { "ask", "x", "ask" },
  { "review", "n", "review" },
  { "annotate", "n", "annotate" },
  { "explain", "n", "explain" },
  { "history", "n", "history" },
  { "question", "n", "question" },
  { "question", "t", "question" },
  { "note-add", "n", "note add" },
  { "note-add", "x", "note add" },
  { "note-file", "n", "note file" },
  { "note-edit", "n", "note edit" },
  { "note-delete", "n", "note delete" },
  { "note-next", "n", "note next" },
  { "note-prev", "n", "note prev" },
  { "note-toggle", "n", "note toggle" },
}

-- The operators (g@, not a :Duet command): name and mode. Their cases are in
-- tests/e2e/test_context_code.lua.
local OPERATORS = {
  { "send-op", "n" },
}

---Names of the duet modules loaded in the child, sorted.
---@param child table
---@return string[]
local function loaded_modules(child)
  local names = child.lua_get([[vim.tbl_filter(function(name)
    return name == "duet" or vim.startswith(name, "duet.")
  end, vim.tbl_keys(package.loaded))]])
  table.sort(names)
  return names
end

---The <Plug>(duet-…) mappings of the child, as "<mode> <lhs>", sorted.
---@param child table
---@return string[]
local function plug_maps(child)
  local out = child.lua_get([[(function()
    local out = {}
    for _, mode in ipairs({ "n", "x", "o", "i", "c", "t" }) do
      for _, map in ipairs(vim.api.nvim_get_keymap(mode)) do
        if vim.startswith(map.lhs, "<Plug>(duet-") then
          out[#out + 1] = mode .. " " .. map.lhs
        end
      end
    end
    return out
  end)()]])
  table.sort(out)
  return out
end

local T = MiniTest.new_set()

-- Criterion 1 ------------------------------------------------------------------------

local bare, bare_child = e.new_set({ bare = true })
T["without setup()"] = bare

bare[":map <Plug>(duet- lists the mappings and no duet module is loaded"] = function()
  -- Let the callbacks scheduled at startup run first, so a deferred require would show.
  bare_child.lua("vim.schedule(function() _G.ticked = true end)")
  h.wait(function()
    return bare_child.lua_get("_G.ticked") == true
  end)
  local all = vim.list_extend(vim.deepcopy(PLUGS), OPERATORS)
  local want = vim.tbl_map(function(plug)
    return plug[2] .. " <Plug>(duet-" .. plug[1] .. ")"
  end, all)
  table.sort(want)
  eq(plug_maps(bare_child), want)
  local listed = bare_child.cmd_capture("map <Plug>(duet-")
  for _, plug in ipairs(all) do
    eq(listed:find("<Plug>(duet-" .. plug[1] .. ")", 1, true) ~= nil, true)
  end
  -- The walkthrough's mapping is gone: <Plug>(duet-explain) replaces it.
  eq(listed:find("<Plug>(duet-walkthrough)", 1, true), nil)
  eq(loaded_modules(bare_child), {})
  -- Used, a mapping loads duet.
  bare_child.lua([[vim.keymap.set("n", "<F3>", "<Plug>(duet-history)")]])
  e.type(bare_child, "<F3>")
  h.wait(function()
    return vim.tbl_contains(loaded_modules(bare_child), "duet.commands")
  end, e.TIMEOUT)
end

-- Criterion 2 ------------------------------------------------------------------------

local selection, selection_child = e.new_set()
T["<Plug>(duet-send-selection)"] = selection

selection["prefills the input with {selection} and sends the exact selected text"] = function()
  local child = selection_child
  e.write_file(child, "a.lua", { "alpha beta", "gamma delta", "epsilon zeta" })
  e.cmd(child, "edit a.lua")
  local ft = child.lua_get("vim.bo.filetype")
  child.lua([[vim.keymap.set("x", "<leader>x", "<Plug>(duet-send-selection)")]])
  -- From `b` of beta (column 7) to column 9 of the line below, then <leader>x (the default
  -- leader, typed: the keys are input, where <leader> is not a key).
  e.type(child, "1G7|vj9|\\x")
  e.wait_for_screen(child, "duet> {selection}")
  e.type(child, " why?<CR>")
  e.wait_for_event(child, "submit")
  local text = table.concat({ "a.lua:L1-L2", "```" .. ft, "beta", "gamma del", "```", "why?" }, "\n")
  eq(e.record(child), PASTE_START .. text .. PASTE_END .. "\r")
  eq(e.notes(child), {})
end

-- Terminal mode (#470) -----------------------------------------------------------------

---The bytes the agent has read, once it has read all sent so far: a sentinel line is sent,
---and its echo waited for.
---@param child table
---@return string
local function record_now(child)
  e.cmd(child, "Duet send sentinel")
  e.wait_for_terminal(child, "echo: sentinel")
  return e.record(child)
end

---Wait until the current session's terminal is hidden (false) or shown (true) in the tab.
---@param child table
---@param visible boolean
local function wait_visible(child, visible)
  eq(
    h.wait(function()
      return e.session(child).visible == visible
    end, e.TIMEOUT),
    true
  )
end

local term, term_child = e.new_set()
T["from the agent's terminal"] = term

term["<Plug>(duet-toggle) hides the agent, and the key's Normal-mode mapping shows it again"] = function()
  local child = term_child
  e.write_file(child, "a.lua", e.numbered(3))
  e.cmd(child, "edit a.lua")
  -- One key for both modes, as the manual shows.
  child.lua([[vim.keymap.set({ "n", "t" }, "<C-x>", "<Plug>(duet-toggle)")]])
  e.open_agent(child, "hello")
  local session = assert(e.session(child))
  e.type(child, "<C-x>")
  wait_visible(child, false)
  eq(e.job_running(child, session.job), true)
  e.wait_for_mode(child, "n")
  eq(e.where(child).name:match("a%.lua$") ~= nil, true)
  eq(record_now(child):find("\24", 1, true), nil)
  -- The same key in the code window shows it again.
  e.type(child, "<C-x>")
  wait_visible(child, true)
  eq(e.session(child).id, session.id)
  eq(e.notes(child), {})
end

term["<Plug>(duet-close) hides the agent and the key is not sent to it"] = function()
  local child = term_child
  child.lua([[vim.keymap.set("t", "<C-x>", "<Plug>(duet-close)")]])
  e.open_agent(child, "hello")
  local session = assert(e.session(child))
  e.type(child, "<C-x>")
  wait_visible(child, false)
  eq(e.job_running(child, session.job), true)
  e.wait_for_mode(child, "n")
  eq(record_now(child):find("\24", 1, true), nil)
  eq(e.notes(child), {})
end

-- Criterion 3 ------------------------------------------------------------------------

local each, each_child = e.new_set({ parametrize = PLUGS })
T["each mapping"] = each

each["runs its command"] = function(name, mode, args)
  local child = each_child
  e.write_file(child, "a.lua", e.numbered(5))
  e.cmd(child, "edit a.lua")
  -- Record what :Duet is run with, and the mode then, instead of running it.
  child.lua([[
    _G.runs = {}
    require("duet.commands").run = function(opts)
      _G.runs[#_G.runs + 1] = { args = opts.args, mode = vim.fn.mode() }
    end
  ]])
  child.lua([[vim.keymap.set(..., "<F3>", "<Plug>(duet-" .. select(2, ...) .. ")")]], { mode, name })
  if mode == "t" then
    -- A terminal that is not the agent's (a shell, here cat), in Terminal mode.
    e.cmd(child, "terminal cat")
    e.type(child, "i")
    e.wait_for_mode(child, "t")
  end
  e.type(child, mode == "x" and "2Gvj<F3>" or "<F3>")
  h.wait(function()
    return #child.lua_get("_G.runs") > 0
  end, e.TIMEOUT)
  -- In Visual and Terminal mode the command runs with that mode still on (a <Cmd> mapping).
  eq(child.lua_get("_G.runs"), { { args = args, mode = mode == "x" and "v" or mode } })
  -- And the command is a built-in subcommand, so the recorder stands in for a real one.
  local sub = args:match("^%S+")
  eq({ sub, vim.tbl_contains(child.lua_get([[require("duet.commands").names()]]), sub) }, { sub, true })
end

return T
