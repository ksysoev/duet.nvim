-- Unit tests of duet.review.args (issue #18): the arguments of `:Duet diff` as a review spec.

local MiniTest = require("mini.test")
local eq = MiniTest.expect.equality

local args = require("duet.review.args")

local T = MiniTest.new_set()

T["parse"] = MiniTest.new_set({
  parametrize = {
    { "nothing: uncommitted changes", {}, {} },
    { "a base", { "main" }, { base = "main" } },
    { "two refs", { "HEAD~2", "HEAD" }, { base = "HEAD~2", against = "HEAD" } },
    { "a symmetric range", { "main...HEAD" }, { base = "main...HEAD" } },
    { "--staged", { "--staged" }, { staged = true } },
    { "--untracked with a base", { "HEAD", "--untracked" }, { base = "HEAD", untracked = true } },
    { "--only=P and --only P", { "--only=a.lua", "--only", "b.lua" }, { files = { "a.lua", "b.lua" } } },
    { "--include and -I", { "--include=lua", "-I", "doc" }, { include = { "lua", "doc" } } },
    { "--exclude and -X", { "-X=tests", "--exclude", "doc" }, { exclude = { "tests", "doc" } } },
    { "a path that starts with - after =", { "--only=-x.lua" }, { files = { "-x.lua" } } },
    {
      "flags around refs",
      { "--staged", "main", "-X", "vendor" },
      { base = "main", staged = true, exclude = { "vendor" } },
    },
  },
})

T["parse"]["%s"] = function(_, words, want)
  eq({ args.parse(words) }, { want })
end

T["parse errors"] = MiniTest.new_set({
  parametrize = {
    { "an unknown flag", { "--foo" }, "diff: unknown flag '--foo'" },
    { "an unknown short flag", { "-z" }, "diff: unknown flag '-z'" },
    { "a flag missing its path", { "--only" }, "diff: --only needs a path" },
    { "a flag followed by a flag", { "--only", "--staged" }, "diff: --only needs a path" },
    { "a short flag followed by a flag", { "-X", "-I", "doc" }, "diff: -X needs a path" },
    { "an empty path", { "--exclude=" }, "diff: --exclude needs a path" },
    { "a value on a switch", { "--staged=yes" }, "diff: --staged takes no value" },
    { "three refs", { "a", "b", "c" }, "diff: at most two refs, got 3: a b c" },
  },
})

T["parse errors"]["%s"] = function(_, words, want)
  eq({ args.parse(words) }, { nil, want })
end

T["complete"] = MiniTest.new_set({
  parametrize = {
    { "every flag", "", { "--staged", "--untracked", "--only=", "--include=", "--exclude=" } },
    { "by prefix", "--s", { "--staged" } },
    { "a ref is not completed", "ma", {} },
  },
})

T["complete"]["%s"] = function(_, arglead, want)
  eq(args.complete(arglead), want)
end

return T
