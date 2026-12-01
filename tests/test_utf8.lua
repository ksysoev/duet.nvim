local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set({
  hooks = {
    pre_case = h.reset_modules,
  },
})

local function utf8()
  return require("duet.utf8")
end

local FFFD = "\239\191\189"

T["repair()"] = MiniTest.new_set({
  parametrize = {
    { "ascii is unchanged", "plain text\n", "plain text\n" },
    { "empty is unchanged", "", "" },
    {
      "valid multi-byte text is unchanged",
      "é — ❯ 𝄞 \244\143\191\191 \239\191\189",
      "é — ❯ 𝄞 \244\143\191\191 \239\191\189",
    },
    { "\\xff", "a\255b", "a" .. FFFD .. "b" },
    { "\\xfe\\xff", "\254\255", FFFD .. FFFD },
    { "lone continuation", "a\128b", "a" .. FFFD .. "b" },
    { "two lone continuations", "\128\191", FFFD .. FFFD },
    { "truncated 2-byte at the end", "a\195", "a" .. FFFD },
    { "truncated 3-byte before ascii", "\226\130x", FFFD .. "x" },
    { "truncated 4-byte before a valid char", "\240\159\152é", FFFD .. "é" },
    { "lead after a lead", "\195\195\169", FFFD .. "é" },
    { "overlong 2-byte (C0 80)", "\192\128", FFFD .. FFFD },
    { "overlong 3-byte (E0 80 80)", "\224\128\128", FFFD .. FFFD .. FFFD },
    { "overlong 4-byte (F0 80 80 80)", "\240\128\128\128", FFFD .. FFFD .. FFFD .. FFFD },
    { "surrogate (ED A0 80)", "\237\160\128", FFFD .. FFFD .. FFFD },
    { "above U+10FFFF (F4 90 80 80)", "\244\144\128\128", FFFD .. FFFD .. FFFD .. FFFD },
    { "F5 is never a lead", "\245\128", FFFD .. FFFD },
    { "valid text around invalid bytes", "é\255ü\128❯", "é" .. FFFD .. "ü" .. FFFD .. "❯" },
  },
})

T["repair()"]["makes each invalid sequence U+FFFD"] = function(_, input, expected)
  local out = utf8().repair(input)
  eq(out, expected)
  eq(h.is_utf8(out), true)
  -- The test's own check agrees on the input, and so does is_valid().
  eq(h.is_utf8(input), input == expected)
  eq(utf8().is_valid(input), input == expected)
end

T["find_invalid()"] = MiniTest.new_set({
  parametrize = {
    { "a valid string", "é ❯", vim.NIL },
    { "an invalid string", "caf\233", "caf\233" },
    { "not a string", 42, vim.NIL },
    { "a valid table", { a = { "é", { b = true } }, ["ü"] = 1 }, vim.NIL },
    { "a nested value", { a = { "ok", { "x\255" } } }, "x\255" },
    { "a key", { a = { ["k\128"] = 1 } }, "k\128" },
  },
})

T["find_invalid()"]["finds a string that is not UTF-8"] = function(_, value, expected)
  local found = utf8().find_invalid(value)
  eq(found == nil and vim.NIL or found, expected)
end

T["encode()"] = MiniTest.new_set()

T["encode()"]["writes valid UTF-8 JSON and leaves the value alone"] = function()
  local empty = vim.empty_dict()
  local value = { ["k\255"] = { "v\128", "é" }, empty = empty, n = 1 }
  local text = utf8().encode(value)
  eq(h.is_utf8(text), true)
  eq(vim.json.decode(text), { ["k" .. FFFD] = { "v" .. FFFD, "é" }, empty = {}, n = 1 })
  eq(text:find('"empty":{}', 1, true) ~= nil, true)
  eq(value["k\255"], { "v\128", "é" })
end

return T
