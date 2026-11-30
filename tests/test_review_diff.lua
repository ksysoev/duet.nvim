-- Unit tests of duet.review.diff (issue #18): the hunks of two versions of a file, and the
-- side and line of the review each line of the old and new windows is.

local MiniTest = require("mini.test")
local eq = MiniTest.expect.equality

local diff = require("duet.review.diff")

local T = MiniTest.new_set()

-- The options of the default 'diffopt', so the cases do not depend on the runner's.
local OPTS = diff.options("internal,filler,closeoff,linematch:40")

T["hunks"] = MiniTest.new_set({
  parametrize = {
    { "no change", { "a", "b" }, { "a", "b" }, {} },
    { "both empty", {}, {}, {} },
    { "a line added at the end", { "a", "b" }, { "a", "b", "c" }, { { 2, 0, 3, 1 } } },
    { "a line added at the top", { "a" }, { "z", "a" }, { { 0, 0, 1, 1 } } },
    { "a line removed", { "a", "b", "c" }, { "a", "c" }, { { 2, 1, 1, 0 } } },
    { "a line changed", { "a", "b", "c" }, { "a", "B", "c" }, { { 2, 1, 2, 1 } } },
    { "an added file", {}, { "a", "b" }, { { 0, 0, 1, 2 } } },
    { "a deleted file", { "a", "b" }, {}, { { 1, 2, 0, 0 } } },
    {
      "two hunks",
      { "a", "b", "c", "d", "e" },
      { "a", "B", "c", "d", "e", "f" },
      { { 2, 1, 2, 1 }, { 5, 0, 6, 1 } },
    },
  },
})

T["hunks"]["%s"] = function(_, old, new, want)
  eq(diff.hunks(old, new, OPTS), want)
end

T["options"] = MiniTest.new_set({
  parametrize = {
    { "the default", "internal,filler,closeoff,linematch:40", {} },
    { "an algorithm", "internal,algorithm:patience", { algorithm = "patience" } },
    { "indent-heuristic", "indent-heuristic", { indent_heuristic = true } },
    { "iwhite", "iwhite", { ignore_whitespace_change = true } },
    { "iwhiteall", "iwhiteall", { ignore_whitespace = true } },
    { "iwhiteeol", "iwhiteeol", { ignore_whitespace_change_at_eol = true } },
    { "iblank", "iblank,filler", { ignore_blank_lines = true } },
    { "icase", "filler,icase", { icase = true } },
  },
})

T["options"]["%s"] = function(_, diffopt, want)
  eq(diff.options(diffopt), want)
end

T["ignore"] = MiniTest.new_set()

T["ignore"]["iwhite makes a whitespace change no hunk"] = function()
  eq(diff.hunks({ "a b" }, { "a  b" }, diff.options("iwhite")), {})
  eq(diff.hunks({ "a b" }, { "a  b" }, OPTS), { { 1, 1, 1, 1 } })
end

T["ignore"]["icase with a NUL in a line: the case is still ignored"] = function()
  eq(diff.hunks({ "a\0B", "c" }, { "A\0b", "c" }, diff.options("icase")), {})
  eq(diff.hunks({ "a\0B", "c" }, { "a\0c", "c" }, diff.options("icase")), { { 1, 1, 1, 1 } })
end

T["ignore"]["icase makes a change of case no hunk"] = function()
  eq(diff.hunks({ "a", "Bé" }, { "a", "bÉ" }, diff.options("icase")), {})
  eq(diff.hunks({ "a", "Bé" }, { "a", "bÉ" }, OPTS), { { 2, 1, 2, 1 } })
end

-- old: a b c d e g      new: a B c d e f g
-- line 2 changed (b -> B), f added after line 5 (new line 6); then g is old 6, new 7.
local OLD = { "a", "b", "c", "d", "e", "g" }
local NEW = { "a", "B", "c", "d", "e", "f", "g" }
-- old: a x y b          new: a b    (x and y removed: old 2-3)
local OLD_RM = { "a", "x", "y", "b" }
local NEW_RM = { "a", "b" }

T["locate"] = MiniTest.new_set({
  parametrize = {
    { "new window: context line", OLD, NEW, "new", 1, { side = " ", line = 1 } },
    { "new window: changed line", OLD, NEW, "new", 2, { side = "+", line = 2 } },
    { "new window: added line", OLD, NEW, "new", 6, { side = "+", line = 6 } },
    { "new window: context after an added line", OLD, NEW, "new", 7, { side = " ", line = 7 } },
    { "old window: changed line", OLD, NEW, "old", 2, { side = "-", line = 2 } },
    { "old window: context line, same number", OLD, NEW, "old", 3, { side = " ", line = 3 } },
    { "old window: context after an added line, new numbering", OLD, NEW, "old", 6, { side = " ", line = 7 } },
    { "old window: removed line", OLD_RM, NEW_RM, "old", 3, { side = "-", line = 3 } },
    { "old window: context after removed lines, new numbering", OLD_RM, NEW_RM, "old", 4, { side = " ", line = 2 } },
    { "new window: context after removed lines", OLD_RM, NEW_RM, "new", 2, { side = " ", line = 2 } },
    { "added file: every new line is +", {}, { "a", "b" }, "new", 2, { side = "+", line = 2 } },
    { "deleted file: every old line is -", { "a", "b" }, {}, "old", 1, { side = "-", line = 1 } },
    { "no change: context", { "a" }, { "a" }, "old", 1, { side = " ", line = 1 } },
    -- The window of a side with no lines shows one empty line: it is no place of the review.
    { "added file: the old window's empty line is nothing", {}, { "a", "b" }, "old", 1, vim.NIL },
    { "deleted file: the new window's empty line is nothing", { "a", "b" }, {}, "new", 1, vim.NIL },
    { "past the last line is nothing", OLD, NEW, "new", 8, vim.NIL },
  },
})

T["locate"]["%s"] = function(_, old, new, window, line, want)
  local count = window == "old" and #old or #new
  local got = diff.locate(diff.hunks(old, new, OPTS), window, line, count)
  eq(got == nil and vim.NIL or got, want)
end

T["position"] = MiniTest.new_set({
  parametrize = {
    { "- is in the old window", "-", 4, { "old", 4 } },
    { "+ is in the new window", "+", 5, { "new", 5 } },
    { "context is in the new window", " ", 6, { "new", 6 } },
  },
})

T["position"]["%s"] = function(_, side, line, want)
  eq({ diff.position(side, line) }, want)
end

return T
