local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local reason_cases = {
  { name = "generic error", code = 3, expected = "see the terminal output" },
  { name = "not executable", code = 126, expected = "command not executable" },
  { name = "command not found", code = 127, expected = "command not found" },
  { name = "exit 128", code = 128, expected = "see the terminal output" },
  { name = "SIGHUP", code = 129, expected = "hangup (SIGHUP)" },
  { name = "SIGINT", code = 130, expected = "interrupted (SIGINT)" },
  { name = "SIGKILL", code = 137, expected = "killed (SIGKILL)" },
  { name = "SIGTERM", code = 143, expected = "terminated (SIGTERM)" },
  { name = "unnamed signal", code = 138, expected = "signal 10" },
  { name = "highest signal", code = 192, expected = "signal 64" },
  { name = "above signals", code = 193, expected = "see the terminal output" },
  { name = "exit 255", code = 255, expected = "see the terminal output" },
}

T["exit_reason()"] = MiniTest.new_set()
for _, case in ipairs(reason_cases) do
  T["exit_reason()"][case.name] = function()
    h.reset_modules()
    eq(require("duet.terminal.exit").exit_reason(case.code), case.expected)
  end
end

local long = string.rep("x", 250)

local tail_cases = {
  { name = "empty", lines = {}, n = 5, expected = {} },
  { name = "drops blank lines and trims", lines = { "a  ", "", "   ", "b\t", "", "" }, n = 5, expected = { "a", "b" } },
  {
    name = "keeps the last n",
    lines = { "1", "2", "3", "4", "5", "6", "7" },
    n = 5,
    expected = { "3", "4", "5", "6", "7" },
  },
  { name = "drops the exit line", lines = { "boom", "", "[Process exited 3]", "" }, n = 5, expected = { "boom" } },
  { name = "cuts long lines", lines = { long }, n = 5, expected = { string.rep("x", 199) .. "…" } },
}

T["tail()"] = MiniTest.new_set()
for _, case in ipairs(tail_cases) do
  T["tail()"][case.name] = function()
    h.reset_modules()
    eq(require("duet.terminal.exit").tail(case.lines, case.n), case.expected)
  end
end

local message_cases = {
  {
    name = "no output",
    args = { "claude", 3, {} },
    expected = "claude exited with code 3: see the terminal output",
  },
  {
    name = "with output",
    args = { "claude", 137, { "a", "b" } },
    expected = "claude exited with code 137: killed (SIGKILL)\na\nb",
  },
  {
    name = "with a hint",
    args = { "claude", 1, { "boom" }, "Press i." },
    expected = "claude exited with code 1: see the terminal output\nboom\nPress i.",
  },
}

local hint_cases = {
  {
    name = "both keys, shown",
    keys = { restart = "i", close = "q" },
    hidden = false,
    expected = "In the terminal, press i to restart the agent or q to close it.",
  },
  {
    name = "both keys, hidden",
    keys = { restart = "i", close = "q" },
    hidden = true,
    expected = "Run :Duet open to see the output, then press i to restart the agent or q to close it.",
  },
  {
    name = "restart only",
    keys = { restart = "a" },
    hidden = false,
    expected = "In the terminal, press a to restart the agent.",
  },
  { name = "close only", keys = { close = "q" }, hidden = false, expected = "In the terminal, press q to close it." },
  { name = "no keys, shown", keys = {}, hidden = false, expected = nil },
  { name = "no keys, hidden", keys = {}, hidden = true, expected = "Run :Duet open to see the output." },
  {
    name = "a side session, shown",
    keys = { close = "q" },
    hidden = false,
    side = true,
    expected = "In the terminal, press q to close it.",
  },
  -- :Duet open shows the project's session.
  { name = "a side session, hidden", keys = { close = "q" }, hidden = true, side = true, expected = nil },
}

T["exit_hint()"] = MiniTest.new_set()
for _, case in ipairs(hint_cases) do
  T["exit_hint()"][case.name] = function()
    h.reset_modules()
    eq(require("duet.terminal.exit").exit_hint(case.keys, case.hidden, case.side), case.expected)
  end
end

T["exit_message()"] = MiniTest.new_set()
for _, case in ipairs(message_cases) do
  T["exit_message()"][case.name] = function()
    h.reset_modules()
    ---@diagnostic disable-next-line: param-type-mismatch -- each case's args, unpacked
    eq(require("duet.terminal.exit").exit_message(unpack(case.args)), case.expected)
  end
end

return T
