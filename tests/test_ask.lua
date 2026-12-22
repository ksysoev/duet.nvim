-- Unit tests of duet.ask: when the popup may open (can_open()), the idle wait in a child Neovim
-- (not in the command-line window, not over another session's popup, focused or not), and
-- focus() (`:Duet question`). The question through the MCP tool: tests/e2e/test_ask_user.lua.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

-- can_open() ---------------------------------------------------------------------------------

local cases = {
  { name = "Normal mode", mode = "n", want = true },
  { name = "Normal mode from a terminal", mode = "nt", want = true },
  { name = "Terminal mode", mode = "t", want = true },
  { name = "Insert mode", mode = "i", want = true },
  { name = "Insert completion", mode = "ic", want = false },
  { name = "Insert <C-x> completion", mode = "ix", want = false },
  { name = "Replace completion", mode = "Rc", want = false },
  { name = "Virtual Replace <C-x> completion", mode = "Rvx", want = false },
  { name = "the completion menu shown", mode = "i", pum = true, want = false },
  { name = "Replace mode", mode = "R", want = true },
  { name = "Virtual Replace mode", mode = "Rv", want = true },
  { name = "the command line", mode = "c", want = false },
  { name = "Ex mode", mode = "cv", want = false },
  { name = "an operator pending", mode = "no", want = false },
  { name = "a linewise operator pending", mode = "noV", want = false },
  { name = "<C-o> from Insert mode", mode = "niI", want = false },
  { name = "<C-o> from Replace mode", mode = "niR", want = false },
  { name = "<C-\\><C-o> from Terminal mode", mode = "ntT", want = false },
  { name = "Visual mode", mode = "v", want = false },
  { name = "Visual line mode", mode = "V", want = false },
  { name = "Select mode", mode = "s", want = false },
  { name = "the hit-enter prompt", mode = "r", want = false },
  { name = "the more prompt", mode = "rm", want = false },
  { name = "a confirm() prompt", mode = "r?", want = false },
  { name = "a shell command", mode = "!", want = false },
  { name = "a blocking getchar()", mode = "n", blocking = true, want = false },
  { name = "the command-line window", mode = "n", cmdwin = true, want = false },
  { name = "another question popup", mode = "n", filetype = "duet_ask", want = false },
  { name = "another question's input", mode = "i", filetype = "duet_ask_input", want = false },
  { name = "another question popup open, not focused", mode = "n", popup_open = true, want = false },
}

T["can_open()"] = MiniTest.new_set()

for _, case in ipairs(cases) do
  T["can_open()"][case.name] = function()
    local got = require("duet.ask").can_open({
      mode = case.mode,
      blocking = case.blocking == true,
      cmdwin = case.cmdwin == true,
      filetype = case.filetype or "lua",
      popup_open = case.popup_open == true,
      pum = case.pum == true,
    })
    eq(got, case.want)
  end
end

-- The idle wait ------------------------------------------------------------------------------

local child = h.new_child()

T["the idle wait"] = MiniTest.new_set({ hooks = { pre_case = child.setup, post_case = child.stop } })

---Ask in the child for session `id` (no terminal: the popup goes over the editor), with a short
---idle time and no key guard; the answers go to `_G.answers[id]`. With `hand_back`, a hand back
---counts in `_G.handed[id]`.
---@param id string
---@param hand_back? boolean
local function ask(id, hand_back)
  child.lua(
    [[
    local id, hand_back = ...
    local ask = require("duet.ask")
    ask.IDLE_MS = 50
    require("duet").setup({ review = { key_guard_ms = 0 } })
    _G.answers = _G.answers or {}
    assert(ask.ask({
      session_id = id,
      questions = {
        { question = "Which " .. id .. "?", header = id, options = { { label = "A" }, { label = "B" } } },
      },
      on_answer = function(answers, err)
        _G.answers[id] = { answers or vim.NIL, err or vim.NIL }
      end,
      on_hand_back = hand_back and function()
        _G.handed = _G.handed or {}
        _G.handed[id] = (_G.handed[id] or 0) + 1
      end or nil,
    }))
  ]],
    { id, hand_back == true }
  )
end

---The titles of the question popups open, in the order of their windows.
---@return string[]
local function popups()
  return child.lua([[
    local titles = {}
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      if vim.bo[vim.api.nvim_win_get_buf(win)].filetype == "duet_ask" then
        local title = vim.api.nvim_win_get_config(win).title
        titles[#titles + 1] = type(title) == "table" and title[1][1] or title
      end
    end
    return titles
  ]])
end

---Wait until the popups open are `want`.
---@param want string[]
local function wait_popups(want)
  if not h.wait(function()
    return vim.deep_equal(popups(), want)
  end) then
    error(("popups %s, not %s"):format(vim.inspect(popups()), vim.inspect(want)), 2)
  end
end

T["the idle wait"]["waits while the command-line window is open"] = function()
  child.type_keys("q:")
  eq(child.fn.getcmdwintype(), ":")
  ask("one")
  h.settle(300)
  eq(popups(), {})
  child.type_keys(":q<CR>")
  wait_popups({ " one " })
  child.type_keys("2")
  assert(h.wait(function()
    return child.lua_get("_G.answers.one") ~= vim.NIL
  end))
  eq(child.lua_get("_G.answers.one"), { { { labels = { "B" } } }, vim.NIL })
end

T["the idle wait"]["a second session's popup waits while another popup has the focus"] = function()
  ask("one")
  wait_popups({ " one " })
  ask("two")
  h.settle(300)
  eq(popups(), { " one " })
  -- Typing in the first one's input: still not opened over it.
  child.type_keys("i")
  eq(child.lua_get("vim.bo.filetype"), "duet_ask_input")
  h.settle(300)
  eq(popups(), { " one " })
  child.type_keys("mine", "<CR>")
  wait_popups({ " two " })
  eq(child.lua_get("_G.answers.one"), { { { text = "mine" } }, vim.NIL })
  child.type_keys("1")
  assert(h.wait(function()
    return child.lua_get("_G.answers.two") ~= vim.NIL
  end))
  eq(child.lua_get("_G.answers.two"), { { { labels = { "A" } } }, vim.NIL })
end

T["the idle wait"]["a second session's popup waits while another popup is open, not focused"] = function()
  ask("one")
  wait_popups({ " one " })
  child.cmd("wincmd p")
  eq(child.lua_get("vim.bo.filetype") ~= "duet_ask", true)
  ask("two")
  h.settle(300)
  eq(popups(), { " one " })
  child.lua([[
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      if vim.bo[vim.api.nvim_win_get_buf(win)].filetype == "duet_ask" then
        vim.api.nvim_set_current_win(win)
      end
    end
  ]])
  child.type_keys("2")
  wait_popups({ " two " })
  eq(child.lua_get("_G.answers.one"), { { { labels = { "B" } } }, vim.NIL })
end

T["the idle wait"]["a hand back releases the session's slot, without an answer"] = function()
  ask("one", true)
  wait_popups({ " one " })
  eq(child.lua_get("require('duet.ask').busy('one')"), true)
  child.type_keys("t")
  wait_popups({})
  eq(child.lua_get("_G.handed"), { one = 1 })
  eq(child.lua_get("_G.answers.one"), vim.NIL)
  eq(child.lua_get("require('duet.ask').busy('one')"), false)
end

T["the idle wait"]["focus() and :Duet question: none waits, one waits to open, one open but unfocused"] = function()
  local focus = "return { require('duet.ask').focus() }"
  local notes = "return vim.tbl_map(function(n) return n.msg end, _G.notes)"
  eq(child.lua(focus), { vim.NIL, "ask: no question waits for your answer" })
  child.cmd("Duet question")
  eq(child.lua(notes), { "[duet] ask: no question waits for your answer" })
  -- Waiting for the command-line window to close: not open yet.
  child.type_keys("q:")
  ask("one")
  h.settle(150)
  eq(popups(), {})
  eq(child.lua(focus), { vim.NIL, "ask: the question opens at the next idle moment" })
  child.type_keys(":q<CR>")
  wait_popups({ " one " })
  child.cmd("wincmd p")
  eq(child.lua_get("vim.bo.filetype") ~= "duet_ask", true)
  child.cmd("Duet question")
  eq(child.lua_get("vim.bo.filetype"), "duet_ask")
  eq(#child.lua(notes), 1)
  child.type_keys("2")
  assert(h.wait(function()
    return child.lua_get("_G.answers.one") ~= vim.NIL
  end))
  eq(child.lua_get("_G.answers.one"), { { { labels = { "B" } } }, vim.NIL })
end

return T
