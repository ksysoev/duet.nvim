local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set({ hooks = { pre_case = h.reset_modules } })

local source = function()
  return require("duet.review.source")
end

---@param root string
---@param path string
---@param content string
local function write(root, path, content)
  local full = vim.fs.joinpath(root, path)
  vim.fn.mkdir(vim.fs.dirname(full), "p")
  local f = assert(io.open(full, "wb"))
  f:write(content)
  f:close()
end

local function git(root, ...)
  return h.run({ "git", "-c", "commit.gpgsign=false", ... }, root)
end

local function commit(root, message)
  git(root, "add", "-A")
  git(root, "commit", "-q", "-m", message)
end

---A repository on `branch` (default main) with `files`, committed when `message` is given.
local function new_repo(files, message, branch)
  local root = h.tmp_git_repo()
  git(root, "symbolic-ref", "HEAD", "refs/heads/" .. (branch or "main"))
  git(root, "config", "core.autocrlf", "false")
  for path, content in pairs(files or {}) do
    write(root, path, content)
  end
  if message then
    commit(root, message)
  end
  return root
end

local RENAMED = "r1\nr2\nr3\nr4\nr5\nr6\nr7\nr8\nr9\nr10\n"

-- v1 (main): keep, mod, del, ren_old, bin. feature: two commits on v1 (change, then dirs).
-- main then moves on with main_only.txt; the checkout is on feature.
local function fixture()
  local root = new_repo({
    ["keep.txt"] = "keep\n",
    ["mod.txt"] = "a\nb\nc\n",
    ["del.txt"] = "gone\n",
    ["ren_old.txt"] = RENAMED,
    ["bin.dat"] = "x\0y",
  }, "initial")
  git(root, "tag", "v1")
  git(root, "checkout", "-q", "-b", "feature")
  write(root, "mod.txt", "a\nB\nc\nd\n")
  vim.fn.delete(root .. "/del.txt")
  vim.fn.delete(root .. "/ren_old.txt")
  write(root, "ren_new.txt", (RENAMED:gsub("r10", "R10")))
  write(root, "add.txt", "new\n")
  write(root, "bin.dat", "x\0z")
  commit(root, "feature change")
  write(root, "dir/a.txt", "dir a\n")
  write(root, "dirx/b.txt", "dirx b\n")
  commit(root, "add dirs")
  git(root, "checkout", "-q", "main")
  write(root, "main_only.txt", "main\n")
  commit(root, "main only")
  git(root, "checkout", "-q", "feature")
  return root
end

local function resolve(spec)
  return source().wait(function(cb)
    source().resolve(spec, cb)
  end)
end

local function must_resolve(spec)
  local src, err = resolve(spec)
  eq(err, nil)
  return src
end

local function files_of(src)
  local files, err = source().wait(function(cb)
    src:files(cb)
  end)
  eq(err, nil)
  return files
end

local function paths(files)
  return vim.tbl_map(function(file)
    return file.path
  end, files)
end

local function find(files, path)
  for _, file in ipairs(files) do
    if file.path == path then
      return file
    end
  end
  error("no file " .. path .. " in " .. vim.inspect(paths(files)))
end

local function contents(src, file)
  local old, old_err = source().wait(function(cb)
    src:old_lines(file, cb)
  end)
  local new, new_err = source().wait(function(cb)
    src:new_lines(file, cb)
  end)
  eq({ old_err, new_err }, { nil, nil })
  return { old = old, new = new }
end

local function describe(src)
  local d, err = source().wait(function(cb)
    src:describe(cb)
  end)
  eq(err, nil)
  return d
end

local RANGE_FILES = {
  { path = "add.txt", status = "A", added = 1, removed = 0 },
  { path = "bin.dat", status = "M", added = 0, removed = 0, binary = true },
  { path = "del.txt", status = "D", added = 0, removed = 1 },
  { path = "dir/a.txt", status = "A", added = 1, removed = 0 },
  { path = "dirx/b.txt", status = "A", added = 1, removed = 0 },
  { path = "mod.txt", status = "M", added = 2, removed = 1 },
  { path = "ren_new.txt", old_path = "ren_old.txt", status = "R", added = 1, removed = 1 },
}

T["modes"] = MiniTest.new_set()

T["modes"]["uncommitted: staged and unstaged changes, HEAD vs worktree"] = function()
  local root = fixture()
  write(root, "keep.txt", "keep\nstaged\n")
  git(root, "add", "keep.txt")
  write(root, "add.txt", "new\nmore\n")
  local src = must_resolve({ cwd = root .. "/dir" })
  eq({ src.root, src.mode, src.new.kind }, { root, "uncommitted", "worktree" })
  local files = files_of(src)
  eq(files, {
    { path = "add.txt", status = "M", added = 1, removed = 0 },
    { path = "keep.txt", status = "M", added = 1, removed = 0 },
  })
  eq(contents(src, files[1]), { old = { "new" }, new = { "new", "more" } })
  eq(contents(src, files[2]), { old = { "keep" }, new = { "keep", "staged" } })
end

T["modes"]["staged: HEAD vs index, new side read from the index"] = function()
  local root = fixture()
  write(root, "keep.txt", "keep\nstaged\n")
  git(root, "add", "keep.txt")
  write(root, "keep.txt", "keep\nstaged\nworktree\n")
  write(root, "add.txt", "new\nmore\n")
  local src = must_resolve({ cwd = root, staged = true })
  eq({ src.mode, src.new.kind }, { "staged", "index" })
  local files = files_of(src)
  eq(files, { { path = "keep.txt", status = "M", added = 1, removed = 0 } })
  eq(contents(src, files[1]), { old = { "keep" }, new = { "keep", "staged" } })
end

T["modes"]["base only: base vs worktree, commits and uncommitted edits"] = function()
  local root = fixture()
  write(root, "keep.txt", "keep\nedited\n")
  local src = must_resolve({ cwd = root, base = "main" })
  eq({ src.mode, src.new.kind, src.base }, { "base", "worktree", "main" })
  local files = files_of(src)
  eq(paths(files), {
    "add.txt",
    "bin.dat",
    "del.txt",
    "dir/a.txt",
    "dirx/b.txt",
    "keep.txt",
    "main_only.txt",
    "mod.txt",
    "ren_new.txt",
  })
  eq(find(files, "main_only.txt").status, "D")
  eq(contents(src, find(files, "keep.txt")), { old = { "keep" }, new = { "keep", "edited" } })
end

T["modes"]["base + against and A..B: the same files, renames, deletes, binaries"] = function()
  local root = fixture()
  for _, spec in ipairs({ { base = "v1", against = "feature" }, { base = "v1..feature" } }) do
    spec.cwd = root
    local src = must_resolve(spec)
    eq({ src.mode, src.new.kind, src.symmetric }, { "range", "rev", false })
    eq(files_of(src), RANGE_FILES)
  end
  -- An empty side is HEAD, as in git.
  eq(files_of(must_resolve({ cwd = root, base = "v1.." })), RANGE_FILES)
end

T["modes"]["A...B diffs from the merge base, A..B from A"] = function()
  local root = fixture()
  local symmetric = must_resolve({ cwd = root, base = "main...feature" })
  eq(symmetric.symmetric, true)
  eq(symmetric.old.rev, vim.trim(git(root, "rev-parse", "v1")))
  eq(files_of(symmetric), RANGE_FILES)
  local two_dot = files_of(must_resolve({ cwd = root, base = "main..feature" }))
  eq(find(two_dot, "main_only.txt").status, "D")
end

T["modes"]["unborn HEAD: diffs against the empty tree"] = function()
  local root = new_repo({ ["a.txt"] = "one\ntwo\n", ["b.txt"] = "b\n" })
  git(root, "add", "a.txt")
  local cases = {
    { spec = {}, want = { "a.txt" } },
    { spec = { staged = true }, want = { "a.txt" } },
    { spec = { untracked = true }, want = { "a.txt", "b.txt" } },
  }
  for _, case in ipairs(cases) do
    case.spec.cwd = root
    local src = must_resolve(case.spec)
    local files = files_of(src)
    eq({ case.spec, paths(files) }, { case.spec, case.want })
    eq(contents(src, files[1]), { old = {}, new = { "one", "two" } })
  end
end

T["untracked"] = MiniTest.new_set()

T["untracked"]["listed as added only when asked, the real index untouched"] = function()
  local root = fixture()
  write(root, "new_u.txt", "u1\nu2\n")
  write(root, "u/bin.dat", "u\0v")
  write(root, "ignored.txt", "ignored\n")
  write(root, ".git/info/exclude", "ignored.txt\n")
  local status = git(root, "status", "--porcelain")

  eq(files_of(must_resolve({ cwd = root })), {})

  local src = must_resolve({ cwd = root, untracked = true })
  local files = files_of(src)
  eq(files, {
    { path = "new_u.txt", status = "A", added = 2, removed = 0, untracked = true },
    { path = "u/bin.dat", status = "A", added = 0, removed = 0, binary = true, untracked = true },
  })
  eq(contents(src, files[1]), { old = {}, new = { "u1", "u2" } })
  eq(contents(src, files[2]), { old = {}, new = {} })
  eq(git(root, "status", "--porcelain"), status)
  eq(git(root, "diff", "--cached", "--name-only"), "")

  -- With base only, the new side is still the worktree.
  eq(find(files_of(must_resolve({ cwd = root, base = "main", untracked = true })), "new_u.txt").untracked, true)
  -- Two refs or the index: no worktree, so no untracked files.
  eq(files_of(must_resolve({ cwd = root, base = "v1", against = "feature", untracked = true })), RANGE_FILES)
  eq(files_of(must_resolve({ cwd = root, staged = true, untracked = true })), {})
end

T["filters"] = MiniTest.new_set({
  parametrize = {
    { "files: suffix after a slash", { files = { "a.txt" } }, { "dir/a.txt" } },
    { "files: exact, ./ stripped, no partial name", { files = { "./mod.txt", "ir/a.txt" } }, { "mod.txt" } },
    { "include: a directory, not a name prefix", { include = { "dir" } }, { "dir/a.txt" } },
    { "include: trailing slash", { include = { "dir/" } }, { "dir/a.txt" } },
    { "include: a file", { include = { "mod.txt" } }, { "mod.txt" } },
    {
      "exclude",
      { exclude = { "dir", "bin.dat" } },
      { "add.txt", "del.txt", "dirx/b.txt", "mod.txt", "ren_new.txt" },
    },
    { "exclude after include", { include = { "dir", "dirx" }, exclude = { "dirx" } }, { "dir/a.txt" } },
    { "files and exclude", { files = { "a.txt", "b.txt" }, exclude = { "dirx" } }, { "dir/a.txt" } },
  },
})

T["filters"]["select paths"] = function(_, spec, want)
  local root = fixture()
  spec.cwd, spec.base = root, "v1..feature"
  eq(paths(files_of(must_resolve(spec))), want)
end

T["contents"] = MiniTest.new_set()

T["contents"]["added, deleted, binary and renamed files"] = function()
  local root = fixture()
  local src = must_resolve({ cwd = root, base = "v1", against = "feature" })
  local files = files_of(src)
  local renamed = vim.split(RENAMED, "\n", { trimempty = true })
  local cases = {
    { "add.txt", { old = {}, new = { "new" } } },
    { "del.txt", { old = { "gone" }, new = {} } },
    { "bin.dat", { old = {}, new = {} } },
    { "mod.txt", { old = { "a", "b", "c" }, new = { "a", "B", "c", "d" } } },
    {
      "ren_new.txt",
      { old = renamed, new = vim.list_extend(vim.list_slice(renamed, 1, 9), { "R10" }) },
    },
  }
  for _, case in ipairs(cases) do
    eq({ case[1], contents(src, find(files, case[1])) }, case)
  end
end

T["contents"]["CRLF kept, no final newline, symlinks as their target"] = function()
  local root = new_repo({ ["crlf.txt"] = "a\r\nb\r\n", ["nonl.txt"] = "nonl" }, "initial")
  vim.uv.fs_symlink("a", root .. "/link")
  commit(root, "link")
  write(root, "crlf.txt", "a\r\nB\r\n")
  write(root, "nonl.txt", "x\ny")
  vim.fn.delete(root .. "/link")
  vim.uv.fs_symlink("b", root .. "/link")
  local src = must_resolve({ cwd = root })
  local files = files_of(src)
  eq(paths(files), { "crlf.txt", "link", "nonl.txt" })
  eq(contents(src, files[1]), { old = { "a\r", "b\r" }, new = { "a\r", "B\r" } })
  eq(contents(src, files[2]), { old = { "a" }, new = { "b" } })
  eq(contents(src, files[3]), { old = { "nonl" }, new = { "x", "y" } })
end

T["errors"] = MiniTest.new_set()

T["errors"]["return a readable error, never throw"] = function()
  local root = fixture()
  local outside = h.tmp_dir()
  local cases = {
    { { base = "nope" }, "source: invalid ref 'nope'" },
    { { base = "main", against = "nope" }, "source: invalid ref 'nope'" },
    { { base = "nope..main" }, "source: invalid ref 'nope'" },
    { { base = "main...nope" }, "source: invalid ref 'nope'" },
    { { base = "-x" }, "source: invalid ref '-x'" },
    { { base = "--output=/tmp/x", against = "main" }, "source: invalid ref '--output=/tmp/x'" },
    { { base = "main", against = "feature", staged = true }, "source: staged cannot be used with two refs" },
    { { base = "main..feature", staged = true }, "source: staged cannot be used with two refs" },
    { { base = "main..feature", against = "v1" }, "source: against cannot be used with a range 'main..feature'" },
    { { against = "main" }, "source: against needs base" },
    { { files = { "a" }, include = { "b" } }, "source: include cannot be used with files" },
    { { files = "a" }, "source: files must be a list of strings" },
    { { staged = "yes" }, "source: staged must be a boolean" },
    { { cwd = outside }, "source: not a git repository: " .. outside },
    { { cwd = outside .. "/missing" }, "source: not a git repository: " .. outside .. "/missing" },
  }
  for _, case in ipairs(cases) do
    local spec = vim.deepcopy(case[1])
    spec.cwd = spec.cwd or root
    eq({ case[1], resolve(spec) }, { case[1], nil, case[2] })
  end
end

T["default base"] = MiniTest.new_set()

T["default base"]["origin/HEAD, then main, then master; an error without them"] = function()
  local root = fixture()
  eq(must_resolve({ cwd = root, base = "default" }).base, "main")

  git(root, "update-ref", "refs/remotes/origin/trunk", "v1")
  git(root, "symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/trunk")
  local src = must_resolve({ cwd = root, base = "default" })
  eq({ src.base, src.old.rev }, { "origin/trunk", vim.trim(git(root, "rev-parse", "v1")) })
  eq(describe(src).label, "origin/trunk vs worktree (2 commits)")

  local master = new_repo({ ["a.txt"] = "a\n" }, "initial", "master")
  eq(must_resolve({ cwd = master, base = "default" }).base, "master")

  local neither = new_repo({ ["a.txt"] = "a\n" }, "initial", "dev")
  eq({ resolve({ cwd = neither, base = "default" }) }, { nil, "source: no default branch (origin/HEAD, main, master)" })
end

T["describe()"] = MiniTest.new_set()

T["describe()"]["labels each mode and lists the commits in range"] = function()
  local root = fixture()
  local short = function(rev)
    return vim.trim(git(root, "rev-parse", "--short", rev))
  end
  local two = {
    { hash = short("feature"), subject = "add dirs" },
    { hash = short("feature~1"), subject = "feature change" },
  }
  local cases = {
    { {}, { label = "uncommitted changes", commits = {} } },
    { { staged = true }, { label = "staged changes", commits = {} } },
    { { base = "main...feature" }, { label = "main...feature (2 commits)", commits = two } },
    { { base = "main", against = "feature" }, { label = "main..feature (2 commits)", commits = two } },
    { { base = "feature~1..feature" }, { label = "feature~1..feature (1 commit)", commits = { two[1] } } },
    { { base = "feature..feature" }, { label = "feature..feature (0 commits)", commits = {} } },
    { { base = "v1" }, { label = "v1 vs worktree (2 commits)", commits = two } },
    { { base = "v1", staged = true }, { label = "v1 vs index (2 commits)", commits = two } },
  }
  for _, case in ipairs(cases) do
    local spec = vim.deepcopy(case[1])
    spec.cwd = root
    eq({ case[1], describe(must_resolve(spec)) }, case)
  end
end

T["async"] = MiniTest.new_set()

T["async"]["callbacks run on a later turn, never inside the call"] = function()
  local root = fixture()
  local s = source()
  local calls = {}
  local function record(name)
    return function(...)
      calls[#calls + 1] = { name, select("#", ...) > 0 }
    end
  end
  eq(s.resolve({ cwd = root }, record("resolve")), nil)
  s.resolve({ files = "bad" }, record("invalid"))
  eq(calls, {})
  vim.wait(5000, function()
    return #calls == 2
  end)
  eq(#calls, 2)

  local src = must_resolve({ cwd = root, base = "v1..feature" })
  local file = RANGE_FILES[1]
  src:files(record("files"))
  src:old_lines(file, record("old"))
  src:new_lines(file, record("new"))
  src:describe(record("describe"))
  eq(#calls, 2)
  vim.wait(5000, function()
    return #calls == 6
  end)
  eq(#calls, 6)
end

T["async"]["wait() gives up after its timeout"] = function()
  eq({ source().wait(function() end, 50) }, { nil, "source: timed out after 50 ms" })
end

return T
