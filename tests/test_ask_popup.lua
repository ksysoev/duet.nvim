-- Unit tests of duet.ask.popup in a child Neovim: what the popup shows, its keys (move, pick,
-- toggle, type, back, dismiss), its key guard, its footer, focus() and close(). The popup
-- through the MCP tool: tests/e2e/test_ask_user.lua.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local child = h.new_child()

local T = MiniTest.new_set({ hooks = { pre_case = child.setup, post_case = child.stop } })

local QUESTIONS = {
  {
    question = "Which database?",
    header = "Database",
    options = { { label = "Postgres", description = "the server one" }, { label = "SQLite" } },
    multi_select = false,
  },
  {
    question = "Which caches?",
    header = "Cache",
    options = { { label = "Redis" }, { label = "Memcached" }, { label = "None" } },
    multi_select = true,
  },
}

---Open a popup in the child over the editor with `questions` (default QUESTIONS) and `guard_ms`;
---its answers go to `_G.done` (`{ answers }`, `answers` vim.NIL when dismissed). With
---`hand_back`, it has on_hand_back, which counts its calls in `_G.handed`.
---@param questions? table
---@param guard_ms? integer
---@param hand_back? boolean
local function open(questions, guard_ms, hand_back)
  child.lua(
    [[
    local questions, guard_ms, hand_back = ...
    _G.done = nil
    _G.handed = 0
    _G.popup = assert(require("duet.ask.popup").Popup.new({
      questions = questions,
      guard_ms = guard_ms,
      anchor = function()
        return { columns = vim.o.columns, lines = vim.o.lines - 1 }
      end,
      on_done = function(answers)
        _G.done = { answers or vim.NIL }
      end,
      on_hand_back = hand_back and function()
        _G.handed = _G.handed + 1
      end or nil,
    }))
  ]],
    { questions or QUESTIONS, guard_ms or 0, hand_back == true }
  )
end

---The popup's lines and title, and whether it has the focus.
---@return table
local function shown()
  return child.lua([[
    local p = _G.popup
    if not vim.api.nvim_win_is_valid(p.win) then
      return vim.NIL
    end
    local title = vim.api.nvim_win_get_config(p.win).title
    return {
      lines = vim.api.nvim_buf_get_lines(p.buf, 0, -1, false),
      title = type(title) == "table" and title[1][1] or title,
      current = vim.api.nvim_get_current_win() == p.win,
      cursor = p.cursor,
      filetype = vim.bo[p.buf].filetype,
      name = vim.api.nvim_buf_get_name(p.buf),
    }
  ]])
end

---Wait until the popup has answered; its answers (vim.NIL when dismissed).
---@return any
local function wait_done()
  assert(
    h.wait(function()
      return child.lua_get("_G.done") ~= vim.NIL
    end),
    "the popup has not answered"
  )
  return child.lua_get("_G.done")[1]
end

T["shows the question, its options and keys; the title has the header and the progress"] = function()
  open()
  local got = shown()
  eq(got.title, " Database  1/2 ")
  eq({ got.current, got.filetype, got.name }, { true, "duet_ask", "duet://ask/1" })
  eq(got.lines, {
    " Which database?",
    "",
    "  1. Postgres",
    "     the server one",
    "  2. SQLite",
    "  3. Type your own answer…",
    "",
    " j/k move · <CR> pick · 1-3 pick · i type · <Esc> dismiss",
  })
end

T["j, k and numbers pick; a multi-select toggles, then <CR> confirms; <BS> goes back"] = function()
  open()
  -- k from the first choice wraps to the last; j back to the first, then the second.
  child.type_keys("k")
  eq(shown().cursor, 3)
  child.type_keys("jj")
  eq(shown().cursor, 2)
  child.type_keys("<CR>")
  local got = shown()
  eq(got.title, " Cache  2/2 ")
  eq(vim.list_slice(got.lines, 3, 5), { "  1. [ ] Redis", "  2. [ ] Memcached", "  3. [ ] None" })
  -- The keys, wrapped to the popup's width.
  local keys = table.concat(vim.list_slice(got.lines, 8), "")
  eq(
    keys:gsub(" +", " "),
    " j/k move · <Space> toggle · <CR> confirm · 1-3 toggle · i type · <BS> back · <Esc> dismiss"
  )
  -- Back to the first: its answer forgotten.
  child.type_keys("<BS>")
  eq(shown().title, " Database  1/2 ")
  child.type_keys("1")
  child.type_keys("3", "kk", "<Space>")
  eq(vim.list_slice(shown().lines, 3, 5), { "  1. [x] Redis", "  2. [ ] Memcached", "  3. [x] None" })
  child.type_keys("<CR>")
  eq(wait_done(), { { labels = { "Postgres" } }, { labels = { "Redis", "None" } } })
  eq(child.lua_get("vim.api.nvim_win_is_valid(_G.popup.win)"), false)
end

T["<CR> on a multi-select with none toggled picks the one under the cursor"] = function()
  open({ QUESTIONS[2] })
  child.type_keys("j", "<CR>")
  eq(wait_done(), { { labels = { "Memcached" } } })
end

T["i types an answer: <CR> answers with it, an empty one or <Esc> goes back"] = function()
  open({ QUESTIONS[1] })
  child.type_keys("i")
  eq(child.api.nvim_get_mode().mode, "i")
  eq(child.lua_get("vim.bo.filetype"), "duet_ask_input")
  child.type_keys("<CR>")
  eq({ shown().current, shown().cursor, child.lua_get("_G.done") }, { true, 3, vim.NIL })
  child.type_keys("a", "nope", "<Esc>")
  eq({ shown().current, child.api.nvim_get_mode().mode, child.lua_get("_G.done") }, { true, "n", vim.NIL })
  child.type_keys("3", "  my own  ", "<CR>")
  eq(wait_done(), { { text = "my own" } })
  eq(child.api.nvim_get_mode().mode, "n")
end

T["<Esc>, q and :q dismiss"] = function()
  for _, keys in ipairs({ { "<Esc>" }, { "q" }, { ":q<CR>" } }) do
    open({ QUESTIONS[1] })
    child.type_keys(unpack(keys))
    eq({ keys[1], wait_done() }, { keys[1], vim.NIL })
  end
end

T["with on_hand_back, t hands the question back: shown in the key help, closes, no answer"] = function()
  open({ QUESTIONS[1] }, 0, true)
  eq(shown().lines[#shown().lines], " j/k move · <CR> pick · 1-3 pick · i type · t agent's dialog · <Esc> dismiss")
  child.type_keys("t")
  h.settle(50)
  eq({ child.lua_get("_G.handed"), child.lua_get("_G.done") }, { 1, vim.NIL })
  eq(child.lua_get("vim.api.nvim_win_is_valid(_G.popup.win)"), false)
  -- At most once, and not after close().
  child.lua("_G.popup:hand_back()")
  eq(child.lua_get("_G.handed"), 1)
end

T["without on_hand_back, t is not bound and not in the key help"] = function()
  open({ QUESTIONS[1] })
  eq(shown().lines[#shown().lines], " j/k move · <CR> pick · 1-3 pick · i type · <Esc> dismiss")
  local mapped = [[
    return #vim.tbl_filter(function(map)
      return map.lhs == "t"
    end, vim.api.nvim_buf_get_keymap(_G.popup.buf, "n"))
  ]]
  eq(child.lua(mapped), 0)
  child.lua("_G.popup:hand_back()")
  eq({ shown() ~= vim.NIL, child.lua_get("_G.done"), child.lua_get("_G.handed") }, { true, vim.NIL, 0 })
end

T["the key guard ignores t too"] = function()
  open({ QUESTIONS[1] }, 60000, true)
  child.type_keys("t")
  h.settle(50)
  eq({ shown() ~= vim.NIL, child.lua_get("_G.handed") }, { true, 0 })
end

T["close() closes without an answer, and goes back to the window it came from"] = function()
  local before = child.api.nvim_get_current_win()
  open()
  child.lua("_G.popup:close(); _G.popup:close()")
  h.settle(50)
  eq({ child.lua_get("_G.done"), child.api.nvim_get_current_win() }, { vim.NIL, before })
  eq(child.lua_get("vim.api.nvim_win_is_valid(_G.popup.win)"), false)
end

T["no other buffer goes into the popup; close() closes its window whatever it shows"] = function()
  open({ QUESTIONS[1] })
  local buf = child.lua_get("_G.popup.buf")
  child.lua("pcall(vim.cmd.enew)")
  eq(child.lua_get("vim.api.nvim_win_get_buf(_G.popup.win)"), buf)
  -- Forced past winfixbuf (as a plugin could): close() still closes the window.
  child.lua([[
    vim.wo[_G.popup.win].winfixbuf = false
    vim.api.nvim_win_set_buf(_G.popup.win, vim.api.nvim_create_buf(false, true))
    _G.popup:close()
  ]])
  eq(child.lua_get("vim.api.nvim_win_is_valid(_G.popup.win)"), false)
end

T["a resize places the popup again, its text wrapped to the new width"] = function()
  open({ QUESTIONS[1] })
  local before = #shown().lines
  child.o.columns = 40
  assert(
    h.wait(function()
      return child.lua_get("vim.api.nvim_win_get_width(_G.popup.win)") == 36
    end),
    "the popup is not placed again"
  )
  local lines = shown().lines
  eq(#lines > before, true)
  for _, line in ipairs(lines) do
    eq({ line, vim.fn.strdisplaywidth(line) <= 36 }, { line, true })
  end
end

T["the key guard ignores typed keys for a while, with one notice"] = function()
  open({ QUESTIONS[1] }, 60000)
  child.type_keys("1")
  child.type_keys("<Esc>")
  h.settle(50)
  eq(child.lua_get("_G.done"), vim.NIL)
  local notes = child.lua_get("vim.tbl_map(function(n) return n.msg end, _G.notes)")
  eq(notes, { "[duet] ask: keys ignored for a moment: the question opened while you were typing" })
  -- Keys that are not typed pass.
  child.lua([[vim.api.nvim_feedkeys("2", "x", false)]])
  eq(wait_done(), { { labels = { "SQLite" } } })
end

---The popup's footer text (vim.NIL without one).
---@return any
local function footer()
  return child.lua([[
    local footer = vim.api.nvim_win_get_config(_G.popup.win).footer
    if type(footer) == "table" then
      return footer[1][1]
    end
    return footer or vim.NIL
  ]])
end

---Wait until the popup's footer is `want` (vim.NIL: none).
---@param want any
local function wait_footer(want)
  if not h.wait(function()
    return footer() == want
  end) then
    error(("footer %s, not %s"):format(vim.inspect(footer()), vim.inspect(want)), 2)
  end
end

T["unfocused, the footer says how to get back; focused again, it goes"] = function()
  open({ QUESTIONS[1] })
  eq(footer(), vim.NIL)
  child.cmd("wincmd p")
  wait_footer(" :Duet question to answer ")
  -- Into the input: still focused, no footer.
  child.lua("vim.api.nvim_set_current_win(_G.popup.win)")
  wait_footer(vim.NIL)
  child.type_keys("i")
  eq(child.lua_get("vim.bo.filetype"), "duet_ask_input")
  h.settle(50)
  eq(footer(), vim.NIL)
end

T["focus() from a terminal in Terminal mode: the popup in Normal mode, on its choice; close() goes back"] = function()
  local before = child.api.nvim_get_current_win()
  child.cmd("botright split | terminal cat")
  local term = child.api.nvim_get_current_win()
  child.lua("vim.api.nvim_set_current_win(...)", { before })
  open({ QUESTIONS[1] })
  child.type_keys("j")
  -- Out of the popup into the terminal (not the window it opened from), in Terminal mode.
  child.lua("vim.api.nvim_set_current_win(...)", { term })
  child.cmd("startinsert")
  h.wait(function()
    return child.api.nvim_get_mode().mode == "t"
  end)
  eq(child.api.nvim_get_mode().mode, "t")
  wait_footer(" :Duet question to answer ")
  eq(child.lua("return _G.popup:focus()"), true)
  h.wait(function()
    return child.api.nvim_get_mode().mode == "n"
  end)
  local got = shown()
  eq({ got.current, got.cursor, child.api.nvim_get_mode().mode }, { true, 2, "n" })
  wait_footer(vim.NIL)
  -- Focused already: nothing changes.
  eq(child.lua("return _G.popup:focus()"), true)
  child.type_keys("<CR>")
  eq(wait_done(), { { labels = { "SQLite" } } })
  -- Back in the window it was focused from, not the one it opened from.
  eq({ child.api.nvim_get_current_win() == term, before ~= term }, { true, true })
  -- Closed: false.
  eq(child.lua("return _G.popup:focus()"), false)
end

T["focus() from <C-o> in Insert mode: the popup in Normal mode, not Insert mode"] = function()
  local before = child.api.nvim_get_current_win()
  child.cmd("enew")
  open({ QUESTIONS[1] })
  child.lua("vim.api.nvim_set_current_win(...)", { before })
  child.lua("vim.keymap.set('i', '<F2>', '<C-o><Cmd>lua _G.popup:focus()<CR>')")
  child.type_keys("i", "<F2>")
  h.wait(function()
    return shown().current and child.api.nvim_get_mode().mode == "n"
  end)
  eq({ shown().current, child.api.nvim_get_mode().mode }, { true, "n" })
  child.type_keys("<CR>")
  eq(wait_done(), { { labels = { "Postgres" } } })
end

T["focus() from <C-o> in Insert mode, the popup in another tab: moved here, in Normal mode"] = function()
  child.cmd("enew")
  open({ QUESTIONS[1] })
  child.cmd("wincmd p")
  -- :tabnew and focus() in one command: focus() runs before TabEnter's scheduled follow_tab().
  child.lua("vim.keymap.set('i', '<F2>', '<C-o><Cmd>tabnew | lua _G.popup:focus()<CR>')")
  child.type_keys("i", "<F2>")
  h.wait(function()
    return shown() ~= vim.NIL and shown().current and child.api.nvim_get_mode().mode == "n"
  end)
  eq({ shown().current, child.api.nvim_get_mode().mode, #child.api.nvim_list_tabpages() }, { true, "n", 2 })
  child.type_keys("<CR>")
  eq(wait_done(), { { labels = { "Postgres" } } })
end

return T
