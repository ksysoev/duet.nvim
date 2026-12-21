-- Unit tests of duet.context.typed (#798): the placeholders typed in the agent's prompt.

local MiniTest = require("mini.test")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local KNOWN = { "this", "selection", "file", "my_name2" }

T["names_in()"] = MiniTest.new_set({
  parametrize = {
    { "none", "what does this do?", {} },
    { "one", "what does {this} do?", { "this" } },
    { "in the prompt's order", "{selection} then {this}", { "selection", "this" } },
    { "each once", "{this} and {selection} and {this}", { "this", "selection" } },
    { "an unknown name left out", "{foo} {this}", { "this" } },
    { "digits and _", "{my_name2}", { "my_name2" } },
    { "not a name", "{ this } {th-is} {} {{this}}", { "this" } },
    { "on several lines", "a\n{file}\nb {this}", { "file", "this" } },
    { "an empty prompt", "", {} },
  },
})

T["names_in()"]["%s"] = function(_, text, want)
  eq(require("duet.context.typed").names_in(text, KNOWN), want)
end

return T
