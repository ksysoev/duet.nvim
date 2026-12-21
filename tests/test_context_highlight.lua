-- Unit tests of duet.context.highlight (#800): the placeholders found in a terminal line.

local MiniTest = require("mini.test")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local KNOWN = { "this", "file", "my_name2" }

T["find()"] = MiniTest.new_set({
  parametrize = {
    { "none", "fix this", {} },
    { "one", "fix {this}", { { name = "this", s = 5, e = 10 } } },
    {
      "each one, repeats too",
      "{this} {file} {this}",
      {
        { name = "this", s = 1, e = 6 },
        { name = "file", s = 8, e = 13 },
        { name = "this", s = 15, e = 20 },
      },
    },
    { "an unknown name left out", "{foo} {file}", { { name = "file", s = 7, e = 12 } } },
    { "digits and _", "{my_name2}", { { name = "my_name2", s = 1, e = 10 } } },
    { "not a name", "{ this } {th-is} {}", {} },
    { "inside braces", "{{this}}", { { name = "this", s = 2, e = 7 } } },
    { "after multibyte text", "→ {file}", { { name = "file", s = 5, e = 10 } } },
  },
})

T["find()"]["%s"] = function(_, line, want)
  eq(require("duet.context.highlight").find(line, KNOWN), want)
end

return T
