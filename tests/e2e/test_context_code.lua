-- Acceptance tests of the code placeholders and the send operator (issue #455): `{function}`
-- and `{class}` (Treesitter), `{diff}` (git), `{visible}` (the window's lines), and
-- <Plug>(duet-send-op), an operator that asks for a prompt prefilled with `{selection}` of
-- the motion's text, repeated with `.`. What reached the agent is read from the fake
-- agent's byte record.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local ERROR = vim.log.levels.ERROR
local PASTE_START, PASTE_END = "\27[200~", "\27[201~"

local T = MiniTest.new_set()

---`text` as one bracketed paste, then Enter.
---@param text string
---@return string
local function sent(text)
  return PASTE_START .. text .. PASTE_END .. "\r"
end

---Lines joined with "\n".
---@param list string[]
---@return string
local function lines(list)
  return table.concat(list, "\n")
end

---Wait until the agent has taken `n` submits, then check its record is `want`.
---@param child table
---@param want string
---@param n? integer default 1
local function expect_sent(child, want, n)
  e.wait_for_event(child, "submit", n)
  eq(e.record(child), want)
end

---Check that nothing was sent, and that duet said `msg` as an error.
---@param child table
---@param msg string
local function expect_refused(child, msg)
  h.wait(function()
    return #e.notes(child) > 0
  end, e.TIMEOUT)
  eq(e.notes(child), { { msg = "[duet] " .. msg, level = ERROR } })
  eq(e.session(child), nil)
  eq(e.record(child), "")
end

-- A Lua file: a function on lines 3-7, with a blank line in its body (5); lines 1, 2, 8
-- and 9 are outside it.
local LUA = {
  "local M = {}",
  "",
  "local function helper(x)",
  "  local y = x + 1",
  "",
  "  return y",
  "end",
  "",
  "return M",
}

-- Criterion 1: {function} ---------------------------------------------------------------

local fn, fn_child = e.new_set()
T["{function}"] = fn

fn["sends a reference to the lines of the function at the cursor"] = MiniTest.new_set({
  parametrize = { { "3G" }, { "4G$" }, { "5G" }, { "7G" } },
})

fn["sends a reference to the lines of the function at the cursor"]["with the cursor at %s"] = function(keys)
  e.edit(fn_child, "a.lua", LUA)
  e.type(fn_child, keys)
  e.cmd(fn_child, "Duet send Look at {function}")
  expect_sent(fn_child, sent("Look at a.lua:L3-L7"))
  eq(e.notes(fn_child), {})
end

fn["outside any function, is empty and duet says why"] = function()
  e.edit(fn_child, "a.lua", LUA)
  e.type(fn_child, "2G")
  e.cmd(fn_child, "Duet send {function}")
  expect_refused(fn_child, "send: nothing to send: {function} is empty (no function at the cursor)")
end

-- Criterion 5: {class} ------------------------------------------------------------------

local class, class_child = e.new_set()
T["{class}"] = class

class["sends a reference to the lines of the struct at the cursor"] = function()
  e.edit(class_child, "a.c", { "struct point {", "  int x;", "  int y;", "};", "", "int z;" })
  eq(class_child.lua_get("vim.bo.filetype"), "c")
  e.type(class_child, "3G")
  e.cmd(class_child, "Duet send Look at {class}")
  expect_sent(class_child, sent("Look at a.c:L1-L4"))
  eq(e.notes(class_child), {})
end

class["in Lua, which has no classes, is empty and duet says why"] = function()
  e.edit(class_child, "a.lua", LUA)
  e.type(class_child, "4G")
  e.cmd(class_child, "Duet send {class}")
  expect_refused(class_child, "send: nothing to send: {class} is empty (no class at the cursor)")
end

-- Criterion 2: {diff} -------------------------------------------------------------------

local diff, diff_child = e.new_set()
T["{diff}"] = diff

---Commit a.lua (LUA) and b.lua in the child's project, a git repository.
---@param child table
local function repo(child)
  h.git_repo({ { files = { ["a.lua"] = LUA, ["b.lua"] = { "b" } }, message = "initial" } }, { root = child.project })
end

diff["of a modified tracked file is its git diff hunk"] = function()
  repo(diff_child)
  local changed = vim.deepcopy(LUA)
  changed[4] = "  local y = x + 2"
  e.edit(diff_child, "a.lua", changed)
  local want = vim.trim(h.git(diff_child.project, "diff", "HEAD", "--no-color", "--", "a.lua"))
  eq(want:find("+  local y = x + 2", 1, true) ~= nil, true)
  e.cmd(diff_child, "Duet send Explain {diff}")
  expect_sent(diff_child, sent(lines({ "Explain", "```diff", want, "```" })))
  eq(e.notes(diff_child), {})
end

diff["of an unmodified file is empty and duet says why"] = function()
  repo(diff_child)
  e.cmd(diff_child, "edit a.lua")
  e.cmd(diff_child, "Duet send {diff}")
  expect_refused(diff_child, "send: nothing to send: {diff} is empty (no changes to a.lua since HEAD)")
end

-- Criterion 3: {visible} ----------------------------------------------------------------

local visible, visible_child = e.new_set()
T["{visible}"] = visible

visible["sends the window's visible lines as {selection} sends a range"] = function()
  local child = visible_child
  e.edit(child, "a.lua", e.numbered(100))
  local ft = child.lua_get("vim.bo.filetype")
  e.type(child, "40Gzt")
  local first, last = child.lua_get("vim.fn.line('w0')"), child.lua_get("vim.fn.line('w$')")
  eq({ first, last < 100 }, { 40, true })
  e.cmd(child, "Duet send Look at {visible}")
  local want = { "Look at", ("a.lua:L%d-L%d"):format(first, last), "```" .. ft }
  for i = first, last do
    want[#want + 1] = "line " .. i
  end
  want[#want + 1] = "```"
  expect_sent(child, sent(lines(want)))
  eq(e.notes(child), {})
end

-- Criterion 4: <Plug>(duet-send-op) -----------------------------------------------------

local op, op_child = e.new_set()
T["<Plug>(duet-send-op)"] = op

op["over ip asks with {selection} of the paragraph, and . repeats it on the next one"] = function()
  local child = op_child
  e.edit(child, "a.lua", { "alpha one", "alpha two", "", "beta one", "beta two", "beta three" })
  local ft = child.lua_get("vim.bo.filetype")
  child.lua([[vim.keymap.set("n", "<leader>s", "<Plug>(duet-send-op)")]])
  -- <leader>s typed: the default leader.
  e.type(child, "1G\\sip")
  e.wait_for_screen(child, "duet> {selection}")
  e.type(child, "<CR>")
  local first = sent(lines({ "a.lua:L1-L2", "```" .. ft, "alpha one", "alpha two", "```" }))
  expect_sent(child, first)
  -- The cursor stays in the code: `.` there repeats the operator over the next paragraph.
  e.wait_for_mode(child, "n")
  eq(e.where(child).name:match("a%.lua$") ~= nil, true)
  e.type(child, "5G.")
  e.wait_for_screen(child, "duet> {selection}")
  e.type(child, " why?<CR>")
  local second = sent(lines({ "a.lua:L4-L6", "```" .. ft, "beta one", "beta two", "beta three", "```", "why?" }))
  expect_sent(child, first .. second, 2)
  eq(e.notes(child), {})
end

op["over a character-wise motion sends the exact text"] = function()
  local child = op_child
  e.edit(child, "a.lua", { "alpha beta gamma" })
  local ft = child.lua_get("vim.bo.filetype")
  child.lua([[vim.keymap.set("n", "<leader>s", "<Plug>(duet-send-op)")]])
  e.type(child, "1G7|\\se")
  e.wait_for_screen(child, "duet> {selection}")
  e.type(child, "<CR>")
  expect_sent(child, sent(lines({ "a.lua:L1", "```" .. ft, "beta", "```" })))
  eq(e.notes(child), {})
end

return T
