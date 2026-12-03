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
    { "--worktree", { "--worktree" }, { worktree = true } },
    {
      "--worktree with --untracked and a path",
      { "--untracked", "--worktree", "-X", "doc" },
      { worktree = true, untracked = true, exclude = { "doc" } },
    },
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
    { "--worktree with a ref", { "main", "--worktree" }, "diff: --worktree takes no refs or --staged" },
    { "--worktree with two refs", { "--worktree", "a", "b" }, "diff: --worktree takes no refs or --staged" },
    { "--worktree with --staged", { "--worktree", "--staged" }, "diff: --worktree takes no refs or --staged" },
    { "a value on --worktree", { "--worktree=1" }, "diff: --worktree takes no value" },
  },
})

T["parse errors"]["%s"] = function(_, words, want)
  eq({ args.parse(words) }, { nil, want })
end

T["parse errors"]["name :Duet review's errors"] = function()
  eq({ args.parse({ "--foo" }, "review") }, { nil, "review: unknown flag '--foo'" })
end

T["parse --annotations"] = MiniTest.new_set({
  parametrize = {
    { "after =", { "--annotations=notes.md" }, { annotations = "notes.md" } },
    { "as the next word", { "--annotations", "notes.md", "main" }, { annotations = "notes.md", base = "main" } },
    {
      "with a scope and paths",
      { "main...HEAD", "-X", "doc", "--annotations=a b.md" },
      { base = "main...HEAD", exclude = { "doc" }, annotations = "a b.md" },
    },
    { "a file that starts with - after =", { "--annotations=-x.md" }, { annotations = "-x.md" } },
  },
})

T["parse --annotations"]["%s"] = function(_, words, want)
  eq({ args.parse(words, "review") }, { want })
end

T["parse --annotations errors"] = MiniTest.new_set({
  parametrize = {
    { "no file", { "--annotations" }, "review", "review: --annotations needs a file" },
    { "followed by a flag", { "--annotations", "--staged" }, "review", "review: --annotations needs a file" },
    { "an empty file", { "--annotations=" }, "review", "review: --annotations needs a file" },
    { "given twice", { "--annotations=a", "--annotations=b" }, "review", "review: --annotations is given twice" },
    { ":Duet diff does not take it", { "--annotations=a.md" }, "diff", "diff: unknown flag '--annotations=a.md'" },
  },
})

T["parse --annotations errors"]["%s"] = function(_, words, name, want)
  eq({ args.parse(words, name) }, { nil, want })
end

local BRANCH = { base = "main...HEAD" }
local ASK = {
  ask = {
    { label = "Uncommitted changes", fields = {} },
    { label = "Branch vs main", fields = BRANCH },
  },
}

T["smart_default"] = MiniTest.new_set({
  parametrize = {
    { "main, dirty: the uncommitted changes", { branch = "main", default = "main", dirty = true }, { fields = {} } },
    {
      "main, clean: the last commit",
      { branch = "main", default = "main", dirty = false, has_parent = true },
      { fields = { base = "HEAD~1", against = "HEAD" } },
    },
    {
      "master without a default branch, clean",
      { branch = "master", dirty = false, has_parent = true },
      { fields = { base = "HEAD~1", against = "HEAD" } },
    },
    {
      "origin/HEAD's branch is the default one",
      { branch = "trunk", default = "origin/trunk", dirty = true },
      { fields = {} },
    },
    {
      "origin/HEAD's branch, clean: the last commit",
      { branch = "trunk", default = "origin/trunk", dirty = false, has_parent = true },
      { fields = { base = "HEAD~1", against = "HEAD" } },
    },
    {
      "another branch vs origin/HEAD's",
      { branch = "feature", default = "origin/trunk", dirty = false },
      { fields = { base = "origin/trunk...HEAD" } },
    },
    { "feature, clean: the branch", { branch = "feature", default = "main", dirty = false }, { fields = BRANCH } },
    {
      "detached at the default branch's commit: as on it",
      { default = "main", dirty = false, has_parent = true, at_default = true },
      { fields = { base = "HEAD~1", against = "HEAD" } },
    },
    { "detached, clean: the branch", { default = "main", dirty = false }, { fields = BRANCH } },
    { "feature, dirty: ask", { branch = "feature", default = "main", dirty = true }, ASK },
    {
      "feature without a default branch: resolve() says why",
      { branch = "feature", dirty = false },
      { fields = { base = "default...HEAD" } },
    },
    {
      "feature, dirty, without a default branch: the uncommitted changes, no question",
      { branch = "feature", dirty = true },
      { fields = {} },
    },
  },
})

T["smart_default"]["%s"] = function(_, state, want)
  eq({ args.smart_default(state) }, { want })
end

T["smart_default error"] = MiniTest.new_set()

T["smart_default error"]["main, clean, a root commit"] = function()
  eq(
    ---@diagnostic disable-next-line: missing-fields -- only the fields this case reads
    { args.smart_default({ branch = "main", default = "main", dirty = false, has_parent = false }) },
    { nil, "review: HEAD has no parent commit: give a base" }
  )
end

T["command"] = MiniTest.new_set({
  parametrize = {
    { "no refs: --worktree", {}, "Duet review --worktree" },
    { "--staged: no --worktree", { staged = true }, "Duet review --staged" },
    { "untracked, no refs", { untracked = true }, "Duet review --untracked --worktree" },
    { "two refs", { base = "HEAD~1", against = "HEAD" }, "Duet review HEAD~1 HEAD" },
    {
      "a range and switches",
      { base = "main...HEAD", staged = true, untracked = true },
      "Duet review main...HEAD --staged --untracked",
    },
    {
      "paths, a space escaped",
      { files = { "a b.lua" }, include = { "lua" }, exclude = { "x\\y" } },
      "Duet review --worktree --only=a\\ b.lua --include=lua --exclude=x\\\\y",
    },
  },
})

T["command"]["%s"] = function(_, spec, want)
  eq(args.command("Duet review", spec), want)
end

T["command"]["parse() of its words gives the spec back"] = function()
  local spec = { base = "main", against = "HEAD", untracked = true, files = { "a.lua" }, exclude = { "doc" } }
  local words = vim.split(args.command("x", spec), " ", { plain = true })
  table.remove(words, 1)
  eq(args.parse(words), spec)
end

T["command"]["leaves --annotations out"] = function()
  eq(args.command("Duet review", { base = "main", annotations = "notes.md" }), "Duet review main")
end

T["command"]["parse() of a spec without refs gives it back with worktree"] = function()
  local spec = { untracked = true, files = { "a.lua" } }
  local words = vim.split(args.command("x", spec), " ", { plain = true })
  table.remove(words, 1)
  eq(args.parse(words), { untracked = true, worktree = true, files = { "a.lua" } })
end

T["complete"] = MiniTest.new_set({
  parametrize = {
    { "every flag", "", { "--staged", "--worktree", "--untracked", "--only=", "--include=", "--exclude=" } },
    { "by prefix", "--s", { "--staged" } },
    { "a ref is not completed", "ma", {} },
    { ":Duet diff has no --annotations", "--a", {} },
  },
})

T["complete"]["%s"] = function(_, arglead, want)
  eq(args.complete(arglead), want)
end

T["complete"][":Duet review has --annotations="] = function()
  eq(args.complete("--a", "review"), { "--annotations=" })
  eq(#args.complete("", "review"), 7)
end

return T
