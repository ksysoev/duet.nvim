-- Acceptance tests of the agent's question (issue #454): the agent calls the MCP tool
-- `ask_user` through the real bridge (`nvim -l bridge/mcp.lua`), the case being the agent; duet's
-- question popup opens over the agent's terminal and the call waits until the user answers with
-- the popup's keys. The agent's terminal runs the Claude-like fake.
--
-- That Claude Code calls `ask_user` only without a question tool of its own (it has
-- AskUserQuestion) needs the real CLI: see "Manual E2E" in the PR.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local DISMISSED = "The user dismissed the question."

-- The child of the case running: each set's hook sets it.
local child
-- The bridge of the case running: connect() starts it; nil between cases.
---@type duet.e2e.Bridge
local bridge

---Make a set whose cases start with `config` given to setup().
---@param config? table
---@return table set
local function new_set(config)
  local set, own
  set, own = e.new_set({
    claude = true,
    config = config,
    hooks = {
      pre_case = function()
        child = own
      end,
      post_case = function()
        if bridge then
          local b = bridge
          ---@diagnostic disable-next-line: cast-local-type -- nil only between cases: connect() sets it before a case uses it
          bridge = nil
          b:assert_clean()
        end
      end,
    },
  })
  return set
end

local T = MiniTest.new_set()

---Run `:Duet`, wait for the agent's input box, then start the bridge for its session. With
---`normal`, leave Terminal mode first, so the popup opens with no key guard.
---@param normal? boolean
local function connect(normal)
  e.open_claude(child)
  e.wait_for_mode(child, "t")
  if normal then
    e.normal_mode(child)
  end
  bridge = e.start_bridge(child, { session = e.session(child).id })
  bridge:initialize()
end

---A question with `fields` over "Which database?" with three options.
---@param fields? table
---@return table
local function question(fields)
  return vim.tbl_extend("force", {
    question = "Which database?",
    header = "Database",
    options = {
      { label = "Postgres", description = "the server one" },
      { label = "SQLite" },
      { label = "MySQL" },
    },
  }, fields or {})
end

---Call ask_user with `questions` (no wait for the answer).
---@param id integer
---@param questions any
local function request(id, questions)
  bridge:request(id, "tools/call", { name = "ask_user", arguments = { questions = questions } })
end

---The answer of call `id`: `{ text, is_error }`.
---@param id integer
---@return table
local function answer(id)
  local response = bridge:wait_response(id)
  assert(response.result, "not a result: " .. vim.inspect(response))
  return { response.result.content[1].text, response.result.isError == true }
end

---The question popup of the current tab: its lines, its window config, whether it has the
---focus, and the session's terminal window; nil without one.
---@return table|nil
local function popup()
  local got = child.lua([[
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      local buf = vim.api.nvim_win_get_buf(win)
      if vim.bo[buf].filetype == "duet_ask" then
        local config = vim.api.nvim_win_get_config(win)
        local title = type(config.title) == "table" and config.title[1][1] or config.title
        local footer = type(config.footer) == "table" and config.footer[1][1] or vim.NIL
        local session = require("duet.terminal").list()[1]
        local term = session and session:window()
        return {
          lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false),
          relative = config.relative,
          anchored = config.relative == "win" and config.win == term,
          row = config.row,
          col = config.col,
          height = config.height,
          width = config.width,
          title = title,
          footer = footer,
          current = vim.api.nvim_get_current_win() == win,
          term_height = term and vim.api.nvim_win_get_height(term) or vim.NIL,
          columns = vim.o.columns,
          lines_total = vim.o.lines,
        }
      end
    end
    return vim.NIL
  ]])
  return got ~= vim.NIL and got or nil
end

---Wait until the popup is open and focused (its title `title` when given); returns it.
---@param title? string
---@return table
local function wait_popup(title)
  local got
  if
    not h.wait(function()
      got = popup()
      return got ~= nil and got.current and (title == nil or got.title == title)
    end, e.TIMEOUT)
  then
    error(("no question popup %s: %s"):format(title or "", vim.inspect(got)), 2)
  end
  return got
end

---Wait until the popup is gone.
local function wait_gone()
  if not h.wait(function()
    return popup() == nil
  end, e.TIMEOUT) then
    error("the question popup is still open", 2)
  end
end

---The status of the session.
---@return string
local function status()
  return child.lua([[
    return require("duet.status").get(require("duet.terminal").list()[1])
  ]])
end

---Wait until a notification has `msg`.
---@param msg string
local function wait_note(msg)
  if
    not h.wait(function()
      for _, note in ipairs(e.notes(child)) do
        if note.msg:find(msg, 1, true) then
          return true
        end
      end
      return false
    end, e.TIMEOUT)
  then
    error(("no notification has %q: %s"):format(msg, vim.inspect(e.notes(child))), 2)
  end
end

local main = new_set()
T["ask_user"] = main

-- Criterion 1 --------------------------------------------------------------------------------

main["one question with three options shows them; picking the second returns its label"] = function()
  connect(true)
  request(1, { question() })
  local p = wait_popup(" Database ")
  local text = table.concat(p.lines, "\n")
  for _, label in ipairs({ "1. Postgres", "the server one", "2. SQLite", "3. MySQL", "4. Type your own answer…" }) do
    eq({ label, text:find(label, 1, true) ~= nil }, { label, true })
  end
  eq(text:find("<Esc> dismiss", 1, true) ~= nil, true)
  -- No hand-back key for the tool: only a question of the agent's own tool has a dialog.
  eq(text:gsub("%s+", " "):find("agent's dialog", 1, true), nil)
  e.type(child, "j<CR>")
  eq(answer(1), { "Which database? → SQLite", false })
  wait_gone()
end

-- Criterion 2 --------------------------------------------------------------------------------

main["typing an answer returns the typed text"] = function()
  connect(true)
  request(1, { question() })
  wait_popup()
  e.type(child, "i")
  e.wait_for_mode(child, "i")
  e.type(child, "DuckDB, embedded", "<CR>")
  eq(answer(1), { "Which database? → DuckDB, embedded", false })
  wait_gone()
end

-- Criterion 3 --------------------------------------------------------------------------------

main["a multi-select question returns every picked label"] = function()
  connect(true)
  request(1, { question({ multi_select = true }) })
  local p = wait_popup()
  eq(table.concat(p.lines, "\n"):find("1. [ ] Postgres", 1, true) ~= nil, true)
  e.type(child, "<Space>", "jj", "<Space>")
  h.wait(function()
    return table.concat(popup().lines, "\n"):find("3. [x] MySQL", 1, true) ~= nil
  end)
  eq(table.concat(popup().lines, "\n"):find("1. [x] Postgres", 1, true) ~= nil, true)
  e.type(child, "<CR>")
  eq(answer(1), { "Which database? → Postgres, MySQL", false })
end

main["two questions step through both and return both answers"] = function()
  connect(true)
  request(1, {
    question(),
    question({ question = "Which cache?", header = "Cache", options = { { label = "Redis" }, { label = "None" } } }),
  })
  wait_popup(" Database  1/2 ")
  e.type(child, "3")
  wait_popup(" Cache  2/2 ")
  -- Back to the first, its answer forgotten; then both again.
  e.type(child, "<BS>")
  wait_popup(" Database  1/2 ")
  e.type(child, "1")
  wait_popup(" Cache  2/2 ")
  e.type(child, "j<CR>")
  eq(answer(1), { "Which database? → Postgres\nWhich cache? → None", false })
end

-- Criterion 4 --------------------------------------------------------------------------------

main["Esc returns the dismissed answer, not an error"] = function()
  connect(true)
  request(1, { question() })
  wait_popup()
  e.type(child, "<Esc>")
  eq(answer(1), { DISMISSED, false })
  wait_gone()
end

-- Criterion 5 --------------------------------------------------------------------------------

main["over the terminal's bottom rows while it is shown, centred once hidden; a layout change moves it"] = function()
  connect(true)
  request(1, { question() })
  local p = wait_popup()
  eq({ p.relative, p.anchored, p.col }, { "win", true, 0 })
  eq(p.row + p.height + 2, p.term_height)
  -- Hidden: centred in the editor.
  e.cmd(child, "Duet close")
  h.wait(function()
    local now = popup()
    return now ~= nil and now.relative == "editor"
  end)
  p = assert(popup(), "no popup")
  eq(p.relative, "editor")
  eq(p.col, math.floor((p.columns - p.width - 2) / 2))
  -- Shown again: over the terminal again; a resize keeps it on the bottom rows.
  e.cmd(child, "Duet open")
  h.wait(function()
    local now = popup()
    return now ~= nil and now.anchored
  end)
  e.cmd(child, "set lines=30")
  h.wait(function()
    local now = popup()
    return now ~= nil and now.anchored and now.lines_total == 30 and now.row + now.height + 2 == now.term_height
  end)
  p = assert(popup(), "no popup")
  eq({ p.anchored, p.row + p.height + 2 }, { true, p.term_height })
  -- Still waiting for the answer.
  eq(bridge:response(1), nil)
end

main["entering another tab moves the popup into it; it still answers"] = function()
  connect(true)
  request(1, { question() })
  wait_popup()
  e.cmd(child, "tabnew")
  -- In the new tab (no terminal there: centred), focused, and gone from the first tab.
  local p = wait_popup()
  eq(p.relative, "editor")
  eq(
    child.lua([[
      local wins = 0
      for _, win in ipairs(vim.api.nvim_list_wins()) do
        if vim.bo[vim.api.nvim_win_get_buf(win)].filetype == "duet_ask" then
          wins = wins + 1
        end
      end
      return wins
    ]]),
    1
  )
  eq(bridge:response(1), nil)
  e.type(child, "j<CR>")
  eq(answer(1), { "Which database? → SQLite", false })
  wait_gone()
end

main["the popup's tab closed from another window: the question still waits, reopened here"] = function()
  connect(true)
  request(1, { question() })
  wait_popup()
  e.cmd(child, "tabnew")
  wait_popup()
  -- Out of the popup, into the new tab's window, then close that tab (as a review does).
  e.cmd(child, "wincmd p")
  eq(child.lua_get("vim.bo.filetype"), "")
  e.cmd(child, "tabclose")
  local p = wait_popup()
  eq({ p.anchored, child.lua_get("#vim.api.nvim_list_tabpages()") }, { true, 1 })
  eq(bridge:response(1), nil)
  e.type(child, "j<CR>")
  eq(answer(1), { "Which database? → SQLite", false })
  wait_gone()
end

main["`:only` in another window: the question still waits, reopened; `:q` in it dismisses"] = function()
  connect(true)
  request(1, { question() })
  wait_popup()
  e.cmd(child, "wincmd p")
  e.cmd(child, "only")
  wait_popup()
  eq(bridge:response(1), nil)
  e.cmd(child, "q")
  eq(answer(1), { DISMISSED, false })
  wait_gone()
end

main[":Duet question focuses the popup after :Duet open took the focus; its footer says how"] = function()
  connect(true)
  request(1, { question() })
  wait_popup()
  e.type(child, "j")
  local term = child.lua_get("require('duet.terminal').list()[1]:window()")
  -- :Duet open focuses the terminal, in Terminal mode: the popup stays, its footer says how back.
  e.cmd(child, "Duet open")
  e.wait_for_mode(child, "t")
  h.wait(function()
    local now = popup()
    return now ~= nil and now.footer == " :Duet question to answer "
  end, e.TIMEOUT)
  local p = assert(popup(), "no popup")
  eq({ p.current, p.footer, child.api.nvim_get_current_win() == term }, { false, " :Duet question to answer ", true })
  -- A key of the user's, from the agent's terminal.
  child.lua([[vim.keymap.set("t", "<F4>", "<Plug>(duet-question)")]])
  e.type(child, "<F4>")
  p = wait_popup()
  e.wait_for_mode(child, "n")
  h.wait(function()
    local now = popup()
    return now ~= nil and now.footer == vim.NIL
  end, e.TIMEOUT)
  eq(assert(popup(), "no popup").footer, vim.NIL)
  -- On the choice it was on; closing it puts the focus back in the terminal.
  e.type(child, "<CR>")
  eq(answer(1), { "Which database? → SQLite", false })
  wait_gone()
  eq(child.api.nvim_get_current_win(), term)
end

-- Criterion 7 --------------------------------------------------------------------------------

main["a second call while one waits is refused; cancelling the call closes the popup"] = function()
  connect(true)
  request(1, { question() })
  wait_popup()
  request(2, { question() })
  local second = answer(2)
  eq(second[2], true)
  eq(second[1]:find("a question already waits for the user in this session", 1, true) ~= nil, true)
  bridge:notify("notifications/cancelled", { requestId = 1, reason = "user interrupted" })
  wait_gone()
  -- A cancelled call gets no response; the agent may ask again. The focus is back in the
  -- terminal, in Terminal mode (`terminal.auto_insert`): leave it, so no key guard.
  eq(bridge:response(1), nil)
  e.wait_for_mode(child, "t")
  e.normal_mode(child)
  request(3, { question() })
  wait_popup()
  e.type(child, "1")
  eq(answer(3), { "Which database? → Postgres", false })
end

-- Criterion 8 --------------------------------------------------------------------------------

main["while the question waits the status is needs you; after the answer it no longer is"] = function()
  connect(true)
  -- The session's own status once it is ready: "starting" until the first ready read.
  h.wait(function()
    return status() ~= "starting"
  end)
  local before = status()
  eq(before ~= "needs_you", true)
  request(1, { question() })
  wait_popup()
  eq(status(), "needs_you")
  e.type(child, "2")
  eq(answer(1), { "Which database? → SQLite", false })
  h.wait(function()
    return status() ~= "needs_you"
  end)
  eq(status(), before)
end

-- Criterion 10 -------------------------------------------------------------------------------

main["bad input returns an isError result naming the problem"] = function()
  connect(true)
  request(1, {})
  eq(answer(1), { "ask_user: questions must be a list of 1 to 4 questions (got 0)", true })
  request(2, {
    question(),
    question({ question = "2" }),
    question({ question = "3" }),
    question({ question = "4" }),
    question({ question = "5" }),
  })
  eq(answer(2), { "ask_user: questions must be a list of 1 to 4 questions (got 5)", true })
  request(3, { question({ options = { { label = "only" } } }) })
  eq(answer(3), { "ask_user: questions[1].options must be a list of 2 to 4 options (got 1)", true })
  eq(popup(), nil)
end

-- Criterion 6 --------------------------------------------------------------------------------

local guarded = new_set({ review = { key_guard_ms = 60000 } })
T["ask_user while typing"] = guarded

guarded["waits while the user types, opens once they stop; keys right after it opens do not answer"] = function()
  connect()
  -- Typing in a code window, in Insert mode.
  e.type(child, [[<C-\><C-n>]])
  e.cmd(child, "wincmd p")
  e.type(child, "i")
  e.wait_for_mode(child, "i")
  -- A key every 100 ms for 1.5 s, typed in the child: no popup while they come.
  child.lua([[
    _G.typing = { left = 15, popup = false }
    local timer = vim.uv.new_timer()
    timer:start(100, 100, vim.schedule_wrap(function()
      for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
        if vim.bo[vim.api.nvim_win_get_buf(win)].filetype == "duet_ask" then
          _G.typing.popup = true
        end
      end
      if _G.typing.left == 0 then
        timer:stop()
        timer:close()
        return
      end
      _G.typing.left = _G.typing.left - 1
      vim.api.nvim_input("x")
    end))
  ]])
  request(1, { question() })
  h.wait(function()
    return child.lua_get("_G.typing.left") == 0
  end, 10000)
  eq(child.lua_get("_G.typing.popup"), false)
  -- They stopped: the popup opens, in Normal mode.
  wait_popup()
  e.wait_for_mode(child, "n")
  -- Keys typed now are ignored (the guard), with one notice.
  e.type(child, "<Esc>")
  wait_note("ask: keys ignored for a moment: the question opened while you were typing")
  h.settle(200)
  eq(popup() ~= nil, true)
  eq(bridge:response(1), nil)
  bridge:notify("notifications/cancelled", { requestId = 1 })
  wait_gone()
end

-- Criterion 9 --------------------------------------------------------------------------------

local off = new_set({ ask = { enabled = false } })
T["ask_user off"] = off

off["with ask.enabled = false the call is refused with a message"] = function()
  connect(true)
  request(1, { question() })
  eq(answer(1), {
    "ask_user: questions are off in this editor (ask.enabled is false); ask the user in your reply",
    true,
  })
  eq(popup(), nil)
end

return T
