local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set({ hooks = { pre_case = h.reset_modules } })

local source = function()
  return require("duet.review.source")
end

---A repository on `branch` (default main) with `files`, committed when `message` is given.
local function new_repo(files, message, branch)
  return h.git_repo({ { files = files, message = message } }, { branch = branch })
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
  h.git(root, "tag", "v1")
  h.git(root, "checkout", "-q", "-b", "feature")
  h.write_file(root, "mod.txt", "a\nB\nc\nd\n")
  vim.fn.delete(root .. "/del.txt")
  vim.fn.delete(root .. "/ren_old.txt")
  h.write_file(root, "ren_new.txt", (RENAMED:gsub("r10", "R10")))
  h.write_file(root, "add.txt", "new\n")
  h.write_file(root, "bin.dat", "x\0z")
  h.commit(root, "feature change")
  h.write_file(root, "dir/a.txt", "dir a\n")
  h.write_file(root, "dirx/b.txt", "dirx b\n")
  h.commit(root, "add dirs")
  h.git(root, "checkout", "-q", "main")
  h.write_file(root, "main_only.txt", "main\n")
  h.commit(root, "main only")
  h.git(root, "checkout", "-q", "feature")
  return root
end

---`source.wait()` with a timeout that scales with `$DUET_TEST_TIMEOUT_SCALE`.
local function wait(start)
  return source().wait(start, h.timeout(10000))
end

local function resolve(spec)
  return wait(function(cb)
    source().resolve(spec, cb)
  end)
end

local function must_resolve(spec)
  local src, err = resolve(spec)
  eq(err, nil)
  return src
end

local function files_of(src)
  local files, err = wait(function(cb)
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
  local old, old_err = wait(function(cb)
    src:old_lines(file, cb)
  end)
  local new, new_err = wait(function(cb)
    src:new_lines(file, cb)
  end)
  eq({ old_err, new_err }, { nil, nil })
  return { old = old, new = new }
end

local function describe(src)
  local d, err = wait(function(cb)
    src:describe(cb)
  end)
  eq(err, nil)
  return d
end

---Run `fn` with `tbl[name]` replaced by `stub(real, ...)`; the real one is put back after.
local function with_stub(tbl, name, stub, fn)
  local real = tbl[name]
  tbl[name] = function(...)
    return stub(real, ...)
  end
  local ok, result = pcall(fn)
  tbl[name] = real
  if not ok then
    error(result, 0)
  end
  return result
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
  h.write_file(root, "keep.txt", "keep\nstaged\n")
  h.git(root, "add", "keep.txt")
  h.write_file(root, "add.txt", "new\nmore\n")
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
  h.write_file(root, "keep.txt", "keep\nstaged\n")
  h.git(root, "add", "keep.txt")
  h.write_file(root, "keep.txt", "keep\nstaged\nworktree\n")
  h.write_file(root, "add.txt", "new\nmore\n")
  local src = must_resolve({ cwd = root, staged = true })
  eq({ src.mode, src.new.kind }, { "staged", "index" })
  local files = files_of(src)
  eq(files, { { path = "keep.txt", status = "M", added = 1, removed = 0 } })
  eq(contents(src, files[1]), { old = { "keep" }, new = { "keep", "staged" } })
end

T["modes"]["base only: base vs worktree, commits and uncommitted edits"] = function()
  local root = fixture()
  h.write_file(root, "keep.txt", "keep\nedited\n")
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
  eq(symmetric.old.rev, vim.trim(h.git(root, "rev-parse", "v1")))
  eq(files_of(symmetric), RANGE_FILES)
  local two_dot = files_of(must_resolve({ cwd = root, base = "main..feature" }))
  eq(find(two_dot, "main_only.txt").status, "D")
end

T["modes"]["unborn HEAD: diffs against the empty tree"] = function()
  local root = new_repo({ ["a.txt"] = "one\ntwo\n", ["b.txt"] = "b\n" })
  h.git(root, "add", "a.txt")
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
  h.write_file(root, "new_u.txt", "u1\nu2\n")
  h.write_file(root, "u/bin.dat", "u\0v")
  h.write_file(root, "ignored.txt", "ignored\n")
  h.write_file(root, ".git/info/exclude", "ignored.txt\n")
  local status = h.git(root, "status", "--porcelain")

  eq(files_of(must_resolve({ cwd = root })), {})

  local src = must_resolve({ cwd = root, untracked = true })
  local files = files_of(src)
  eq(files, {
    { path = "new_u.txt", status = "A", added = 2, removed = 0, untracked = true },
    { path = "u/bin.dat", status = "A", added = 0, removed = 0, binary = true, untracked = true },
  })
  eq(contents(src, files[1]), { old = {}, new = { "u1", "u2" } })
  eq(contents(src, files[2]), { old = {}, new = {} })
  eq(h.git(root, "status", "--porcelain"), status)
  eq(h.git(root, "diff", "--cached", "--name-only"), "")

  -- With base only, the new side is still the worktree.
  eq(find(files_of(must_resolve({ cwd = root, base = "main", untracked = true })), "new_u.txt").untracked, true)
  -- Two refs or the index: no worktree, so no untracked files.
  eq(files_of(must_resolve({ cwd = root, base = "v1", against = "feature", untracked = true })), RANGE_FILES)
  eq(files_of(must_resolve({ cwd = root, staged = true, untracked = true })), {})
end

T["untracked"]["a change of the same size in the second of the index's last write is listed"] = function()
  -- The index, then the file, written in the same second, the file keeping its size: git
  -- sees the entry as racily clean and compares contents, which the copy of the index made
  -- for the untracked files must let it do too.
  -- Here that second is in the past, so the copy, made now, is written in a later one.
  local past = os.time() - 10
  local root = new_repo({ ["mod.txt"] = "a\nb\n" })
  local function at_past(rel)
    assert(vim.uv.fs_utime(vim.fs.joinpath(root, rel), past, past))
  end
  at_past("mod.txt")
  h.commit(root, "initial")
  at_past(".git/index")
  h.write_file(root, "mod.txt", "a\nB\n")
  at_past("mod.txt")
  h.write_file(root, "new_u.txt", "u\n")

  eq(paths(files_of(must_resolve({ cwd = root }))), { "mod.txt" })
  eq(paths(files_of(must_resolve({ cwd = root, untracked = true }))), { "mod.txt", "new_u.txt" })
end

---Make `rel` under `root` unreadable (mode 000), or skip the case where that does not stop a
---read (e.g. run as root).
local function unreadable(root, rel)
  local path = vim.fs.joinpath(root, rel)
  assert(vim.uv.fs_chmod(path, 0))
  if vim.uv.fs_access(path, "R") then
    MiniTest.skip("a mode 000 file is still readable here (root?)")
  end
end

T["untracked"]["a file the user cannot read is left out, the others listed (#369)"] = function()
  local root = new_repo({ ["a.txt"] = "a\n" }, "initial")
  h.write_file(root, "a.txt", "A\n")
  h.write_file(root, "new_u.txt", "u\n")
  h.write_file(root, "secret.txt", "s\n")
  unreadable(root, "secret.txt")
  -- A symbolic link stays, its target unread: git stores the target's name.
  assert(vim.uv.fs_symlink("missing", vim.fs.joinpath(root, "link")))

  eq(paths(files_of(must_resolve({ cwd = root, untracked = true }))), { "a.txt", "link", "new_u.txt" })
end

T["untracked"]["only files the user cannot read: none listed, no error (#369)"] = function()
  local root = new_repo({ ["a.txt"] = "a\n" }, "initial")
  h.write_file(root, "secret.txt", "s\n")
  unreadable(root, "secret.txt")

  eq(files_of(must_resolve({ cwd = root, untracked = true })), {})
end

---Make a Unix socket at `rel` under `root`: bound from the root, as a socket's path is short.
local function make_socket(root, rel)
  local cwd = assert(vim.uv.cwd())
  local pipe = assert(vim.uv.new_pipe(false))
  assert(vim.uv.chdir(root))
  local ok, err = pipe:bind(rel)
  vim.uv.chdir(cwd)
  pipe:close()
  assert(ok, err)
end

-- What a tracked file is replaced by in the worktree that git cannot hash (#622).
local UNHASHABLE = {
  {
    "a FIFO",
    function(root, rel)
      h.run({ "mkfifo", vim.fs.joinpath(root, rel) })
    end,
  },
  { "a socket", make_socket },
  {
    "a file the user cannot read",
    function(root, rel)
      h.write_file(root, rel, "s\nchanged\n")
      unreadable(root, rel)
    end,
  },
}

---Run `fn` with git's arguments recorded, one list per run.
local function with_git_runs(fn, edit)
  local runs = {}
  -- selene: allow(incorrect_standard_library_use)
  local result = with_stub(vim, "system", function(real, cmd, ...)
    if cmd[1] == "git" then
      runs[#runs + 1] = vim.list_slice(cmd, 4)
      cmd = edit and edit(cmd) or cmd
    end
    return real(cmd, ...)
  end, fn)
  return result, runs
end

---The runs of `git diff --numstat` among `runs`.
local function numstat_runs(runs)
  return vim.tbl_filter(function(args)
    return args[1] == "diff" and vim.tbl_contains(args, "--numstat")
  end, runs)
end

T["unhashable"] = MiniTest.new_set({ parametrize = UNHASHABLE })

T["unhashable"]["%s in place of a tracked file: listed at +0 -0, the others counted (#622)"] = function(_, make)
  local root = new_repo({ ["a.txt"] = "a\n", ["special.txt"] = "s\n", ["ren_old.txt"] = RENAMED }, "initial")
  h.write_file(root, "a.txt", "A\n")
  h.git(root, "mv", "ren_old.txt", "ren_new.txt")
  h.write_file(root, "ren_new.txt", (RENAMED:gsub("r10", "R10")))
  vim.fn.delete(root .. "/special.txt")
  make(root, "special.txt")
  local src = must_resolve({ cwd = root })

  local files, runs = with_git_runs(function()
    return files_of(src)
  end)
  eq(files, {
    { path = "a.txt", status = "M", added = 1, removed = 1 },
    { path = "ren_new.txt", old_path = "ren_old.txt", status = "R", added = 1, removed = 1 },
    { path = "special.txt", status = "M", added = 0, removed = 0 },
  })
  -- Once for all, then by name without the file git cannot hash.
  local numstat = numstat_runs(runs)
  eq(#numstat, 2)
  eq(vim.list_slice(numstat[2], #numstat[2] - 2), { "a.txt", "ren_new.txt", "ren_old.txt" })

  -- Selecting it reads nothing and fails at once, naming the path: no buffer of its own.
  local special = find(files, "special.txt")
  eq(src:real_path(special), nil)
  eq(src:real_path(files[1]), root .. "/a.txt")
  local lines, err = wait(function(cb)
    src:new_lines(special, cb)
  end)
  eq(lines, nil)
  eq(vim.startswith(err or "", "source: read special.txt: "), true)
  eq(contents(src, files[1]), { old = { "a" }, new = { "A" } })
end

T["unhashable"]["%s as the only change: listed, no error (#622)"] = function(_, make)
  local root = new_repo({ ["a.txt"] = "a\n", ["special.txt"] = "s\n" }, "initial")
  vim.fn.delete(root .. "/special.txt")
  make(root, "special.txt")

  local files, runs = with_git_runs(function()
    return files_of(must_resolve({ cwd = root }))
  end)
  eq(files, { { path = "special.txt", status = "M", added = 0, removed = 0 } })
  -- No second diff: with no path it would be the whole diff again.
  eq(#numstat_runs(runs), 1)
end

T["unhashable files"] = MiniTest.new_set()

T["unhashable files"]["many paths: by name in chunks, a rename's paths together, every count kept"] = function()
  -- 300 paths of 230 bytes: more than one chunk of 64 KiB.
  local files, want = { ["special.txt"] = "s\n", ["ren_old.txt"] = RENAMED }, {}
  for i = 1, 300 do
    local path = ("%s%03d.txt"):format(("d"):rep(223), i)
    files[path] = "a\n"
    want[#want + 1] = { path = path, status = "M", added = 1, removed = 1 }
  end
  local root = new_repo(files, "initial")
  for path in pairs(files) do
    if path:find("^d") then
      h.write_file(root, path, "A\n")
    end
  end
  h.git(root, "mv", "ren_old.txt", "ren_new.txt")
  h.write_file(root, "ren_new.txt", (RENAMED:gsub("r10", "R10")))
  vim.fn.delete(root .. "/special.txt")
  h.run({ "mkfifo", root .. "/special.txt" })
  want[#want + 1] = { path = "ren_new.txt", old_path = "ren_old.txt", status = "R", added = 1, removed = 1 }
  want[#want + 1] = { path = "special.txt", status = "M", added = 0, removed = 0 }

  local got, runs = with_git_runs(function()
    return files_of(must_resolve({ cwd = root }))
  end)
  eq(got, want)
  local numstat = numstat_runs(runs)
  eq(#numstat, 3)
  -- The rename's two paths in one run, one after the other.
  local together = 0
  for _, args in ipairs(numstat) do
    for i, arg in ipairs(args) do
      if arg == "ren_new.txt" and args[i + 1] == "ren_old.txt" then
        together = together + 1
      end
    end
  end
  eq(together, 1)
end

T["unhashable files"]["the new side of a FIFO and a socket: not a regular file (#622)"] = function()
  local root = new_repo({ ["a.txt"] = "a\n", ["pipe"] = "p\n", ["sock"] = "s\n" }, "initial")
  vim.fn.delete(root .. "/pipe")
  vim.fn.delete(root .. "/sock")
  UNHASHABLE[1][2](root, "pipe")
  make_socket(root, "sock")
  local src = must_resolve({ cwd = root })
  local files = files_of(src)
  eq(paths(files), { "pipe", "sock" })
  for _, file in ipairs(files) do
    local lines, err = wait(function(cb)
      src:new_lines(file, cb)
    end)
    eq({ lines, err }, { nil, ("source: read %s: not a regular file"):format(file.path) })
  end
end

T["unhashable files"]["without one, a single --numstat as before; its failure is passed through"] = function()
  local root = fixture()
  h.write_file(root, "mod.txt", "changed\n")
  local src = must_resolve({ cwd = root })
  local files, runs = with_git_runs(function()
    return files_of(src)
  end)
  eq(files, { { path = "mod.txt", status = "M", added = 1, removed = 4 } })
  eq(#numstat_runs(runs), 1)

  -- A --numstat that fails with every file hashable: its own error, no second run.
  local result
  result, runs = with_git_runs(function()
    return { wait(function(cb)
      src:files(cb)
    end) }
  end, function(cmd)
    return vim.tbl_map(function(arg)
      return arg == "--numstat" and "--no-such-option" or arg
    end, cmd)
  end)
  eq(result[1], nil)
  eq(vim.startswith(result[2], "source: git diff: "), true)
  eq(#numstat_runs(runs), 1)
end

T["unhashable files"]["a staged review does not hash the worktree: listed as before"] = function()
  local root = new_repo({ ["a.txt"] = "a\n", ["special.txt"] = "s\n" }, "initial")
  h.write_file(root, "a.txt", "A\n")
  h.git(root, "add", "a.txt")
  vim.fn.delete(root .. "/special.txt")
  h.run({ "mkfifo", root .. "/special.txt" })
  eq(files_of(must_resolve({ cwd = root, staged = true })), {
    { path = "a.txt", status = "M", added = 1, removed = 1 },
  })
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
    { "files: an empty list is no filter", { files = {} }, paths(RANGE_FILES) },
    { "include: an empty list is no filter", { include = {} }, paths(RANGE_FILES) },
    { "include: . is the whole repository", { include = { "." } }, paths(RANGE_FILES) },
    { "include: ./ is the whole repository", { include = { "./" } }, paths(RANGE_FILES) },
    { "include with an empty files list", { files = {}, include = { "dir" } }, { "dir/a.txt" } },
    { "files: a rename's old path", { files = { "ren_old.txt" } }, { "ren_new.txt" } },
    { "include: a rename's old path", { include = { "ren_old.txt" } }, { "ren_new.txt" } },
  },
})

T["filters"]["select paths"] = function(_, spec, want)
  local root = fixture()
  spec.cwd, spec.base = root, "v1..feature"
  eq(paths(files_of(must_resolve(spec))), want)
end

-- The scope keys a review's annotation store: these strings are the ones saved stores were
-- written under, so they must not change. `{v1}` and `{feature}` stand for those commits;
-- US separates the paths of a filter.
local US = string.char(31)
T["scope()"] = MiniTest.new_set({
  parametrize = {
    { "working tree", {}, "diff\nuncommitted\n\n\n..\n\n\n\n" },
    { "working tree with untracked files", { untracked = true }, "diff\nuncommitted\n\n\n..\nuntracked\n\n\n" },
    { "staged", { staged = true }, "diff\nstaged\n\n\n..\n\n\n\n" },
    { "staged, untracked asked for: not listed", { staged = true, untracked = true }, "diff\nstaged\n\n\n..\n\n\n\n" },
    { "base vs worktree", { base = "v1" }, "diff\nbase\nv1\n\n..\n\n\n\n" },
    { "base vs index", { base = "v1", staged = true }, "diff\nstaged\nv1\n\n..\n\n\n\n" },
    {
      "range of two refs: their commits",
      { base = "v1", against = "feature" },
      "diff\nrange\n{v1}\n{feature}\n..\n\n\n\n",
    },
    { "range A..B: their commits", { base = "v1..feature" }, "diff\nrange\n{v1}\n{feature}\n..\n\n\n\n" },
    { "range A...B: the refs as given", { base = "main...feature" }, "diff\nrange\nmain\nfeature\n...\n\n\n\n" },
    {
      "with files and exclude",
      { base = "v1", files = { "mod.txt", "add.txt" }, exclude = { "dir/a.txt" } },
      "diff\nbase\nv1\n\n..\n\nmod.txt" .. US .. "add.txt\n\ndir/a.txt",
    },
    {
      "with include and exclude, untracked",
      { untracked = true, include = { "dir", "dirx" }, exclude = { "dir/a.txt", "dirx/b.txt" } },
      "diff\nuncommitted\n\n\n..\nuntracked\n\ndir" .. US .. "dirx\ndir/a.txt" .. US .. "dirx/b.txt",
    },
    { "context files are not part of it", { base = "v1", context = { "keep.txt" } }, "diff\nbase\nv1\n\n..\n\n\n\n" },
  },
})

T["scope()"]["is unchanged for each mode"] = function(_, spec, want)
  local root = fixture()
  spec.cwd = root
  local src = must_resolve(spec)
  local commits = {
    v1 = vim.trim(h.git(root, "rev-parse", "v1^{commit}")),
    feature = vim.trim(h.git(root, "rev-parse", "feature")),
  }
  eq(src:scope(), (want:gsub("{(%w+)}", commits)))
end

T["labels()"] = MiniTest.new_set()

T["labels()"]["a short hash, index or worktree"] = function()
  local root = fixture()
  local v1 = vim.trim(h.git(root, "rev-parse", "v1^{commit}")):sub(1, 7)
  local feature = vim.trim(h.git(root, "rev-parse", "feature")):sub(1, 7)
  eq({ must_resolve({ cwd = root, base = "v1" }):labels() }, { v1, "worktree" })
  eq({ must_resolve({ cwd = root, base = "v1", staged = true }):labels() }, { v1, "index" })
  eq({ must_resolve({ cwd = root, base = "v1..feature" }):labels() }, { v1, feature })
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
  h.commit(root, "link")
  h.write_file(root, "crlf.txt", "a\r\nB\r\n")
  h.write_file(root, "nonl.txt", "x\ny")
  vim.fn.delete(root .. "/link")
  vim.uv.fs_symlink("b", root .. "/link")
  local src = must_resolve({ cwd = root })
  local files = files_of(src)
  eq(paths(files), { "crlf.txt", "link", "nonl.txt" })
  eq(contents(src, files[1]), { old = { "a\r", "b\r" }, new = { "a\r", "B\r" } })
  eq(contents(src, files[2]), { old = { "a" }, new = { "b" } })
  eq(contents(src, files[3]), { old = { "nonl" }, new = { "x", "y" } })
end

T["contents"]["against the worktree, the old side is in worktree form (eol attributes)"] = function()
  local root = new_repo({ [".gitattributes"] = "*.txt text eol=crlf\n", ["f.txt"] = "a\r\nb\r\n" }, "initial")
  h.write_file(root, "f.txt", "a\r\nB\r\n")
  local src = must_resolve({ cwd = root })
  local files = files_of(src)
  eq(files, { { path = "f.txt", status = "M", added = 1, removed = 1 } })
  eq(contents(src, files[1]), { old = { "a\r", "b\r" }, new = { "a\r", "B\r" } })
  -- Between two commits both sides are the stored blobs.
  h.commit(root, "edit")
  local range = must_resolve({ cwd = root, base = "HEAD~1..HEAD" })
  eq(contents(range, files_of(range)[1]), { old = { "a", "b" }, new = { "a", "B" } })
end

---A git repository at `dir` with one commit of `file.txt`.
local function nested_repo(dir, content)
  vim.fn.mkdir(dir, "p")
  h.git_repo({ { files = { ["file.txt"] = content }, message = "nested" } }, { root = dir })
end

T["contents"]["submodules have no contents; an untracked nested repository is left out"] = function()
  local root = new_repo({ ["a.txt"] = "a\n" }, "initial")
  nested_repo(root .. "/sub", "one\n")
  h.git(root, "add", "sub")
  h.commit(root, "add sub")
  h.write_file(root .. "/sub", "file.txt", "two\n")
  h.commit(root .. "/sub", "bump")
  nested_repo(root .. "/other", "x\n")
  h.write_file(root, "u.txt", "u\n")

  local src = must_resolve({ cwd = root, untracked = true })
  local files = files_of(src)
  eq(paths(files), { "sub", "u.txt" })
  eq({ files[1].status, files[1].submodule }, { "M", true })
  eq(files[2].untracked, true)
  eq(contents(src, files[1]), { old = {}, new = {} })

  h.commit(root, "bump sub")
  local range = must_resolve({ cwd = root, base = "HEAD~1..HEAD" })
  local sub = find(files_of(range), "sub")
  eq(sub.submodule, true)
  eq(contents(range, sub), { old = {}, new = {} })
end

T["contents"]["an unmerged file in a staged review reads as empty on the index side"] = function()
  local root = new_repo({ ["x.txt"] = "a\n" }, "initial")
  h.git(root, "checkout", "-q", "-b", "other")
  h.write_file(root, "x.txt", "b\n")
  h.commit(root, "other")
  h.git(root, "checkout", "-q", "main")
  h.write_file(root, "x.txt", "c\n")
  h.commit(root, "main")
  local merge = vim.system({ "git", "merge", "-q", "other" }, { cwd = root }):wait()
  eq(merge.code ~= 0, true)

  local src = must_resolve({ cwd = root, staged = true })
  local file = find(files_of(src), "x.txt")
  eq({ file.status, file.unmerged }, { "M", true })
  eq(contents(src, file), { old = { "c" }, new = {} })
end

T["absolute filter paths"] = MiniTest.new_set()

T["absolute filter paths"]["relative to the root, also through a symlink; outside is an error"] = function()
  local root = fixture()
  local link = h.tmp_dir() .. "/link"
  vim.uv.fs_symlink(root, link)
  local cases = {
    { { files = { root .. "/mod.txt" } }, { "mod.txt" } },
    { { include = { root .. "/dir/" } }, { "dir/a.txt" } },
    { { include = { link .. "/dir" } }, { "dir/a.txt" } },
    { { include = { root } }, paths(RANGE_FILES) },
    { { files = { link .. "/del.txt" } }, { "del.txt" } },
    { { files = { root .. "/dir/../mod.txt" } }, { "mod.txt" } },
    { { include = { root .. "/./dir" } }, { "dir/a.txt" } },
    { { files = { root } }, paths(RANGE_FILES) },
    { { files = { "." } }, paths(RANGE_FILES) },
    {
      { exclude = { root .. "/dir", root .. "/dirx" } },
      { "add.txt", "bin.dat", "del.txt", "mod.txt", "ren_new.txt" },
    },
  }
  for _, case in ipairs(cases) do
    local spec = vim.tbl_extend("force", { cwd = root, base = "v1..feature" }, case[1])
    eq({ case[1], paths(files_of(must_resolve(spec))) }, case)
  end
  local outside = h.tmp_dir() .. "/x.txt"
  eq({ resolve({ cwd = root, files = { outside } }) }, { nil, "source: path outside the repository: " .. outside })
end

-- Expanded, "$DUET_T855" would be "bar": the other file, the other directory, or a path outside
-- the repository.
T["absolute filter paths"]["$NAME is literal while NAME is set (#855)"] = MiniTest.new_set({
  hooks = {
    pre_case = function()
      vim.env.DUET_T855 = "bar"
    end,
    post_case = function()
      vim.env.DUET_T855 = nil
    end,
  },
  parametrize = {
    { "a plain path", "repo", false },
    { "through a symlink", "repo", true },
    { "a repository under $NAME", "$DUET_T855/repo", false },
    { "a repository under $NAME, through a symlink", "$DUET_T855/repo", true },
  },
})

T["absolute filter paths"]["$NAME is literal while NAME is set (#855)"]["%s"] = function(_, dir, linked)
  local root = h.tmp_dir() .. "/" .. dir
  nested_repo(root, "one\n")
  local base = root
  if linked then
    base = h.tmp_dir() .. "/$DUET_T855"
    assert(vim.uv.fs_symlink(root, base))
  end
  local all = { "$DUET_T855.txt", "$DUET_T855/a.txt", "bar.txt", "bar/a.txt" }
  for _, path in ipairs(all) do
    h.write_file(root, path, "new\n")
  end
  local cases = {
    { { files = { base .. "/$DUET_T855.txt" } }, { "$DUET_T855.txt" } },
    { { include = { base .. "/$DUET_T855" } }, { "$DUET_T855/a.txt" } },
    { { exclude = { base .. "/$DUET_T855.txt" } }, { "$DUET_T855/a.txt", "bar.txt", "bar/a.txt" } },
    { { include = { base } }, all },
  }
  for _, case in ipairs(cases) do
    local spec = vim.tbl_extend("force", { cwd = root, untracked = true }, case[1])
    eq({ case[1], paths(files_of(must_resolve(spec))) }, case)
  end

  -- repo_state() too: with bar.txt gone, only the literal name is a change.
  vim.fn.delete(root .. "/bar.txt")
  local state, err = wait(function(cb)
    source().repo_state(root, { untracked = true, files = { base .. "/$DUET_T855.txt" } }, cb)
  end)
  eq(err, nil)
  eq(state.dirty, true)

  local outside = h.tmp_dir() .. "/$DUET_T855.txt"
  eq({ resolve({ cwd = root, files = { outside } }) }, { nil, "source: path outside the repository: " .. outside })
end

T["contents"]["an unmerged file deleted on the old side reads as empty there"] = function()
  local root = new_repo({ ["f.txt"] = "a\n" }, "initial")
  h.git(root, "checkout", "-q", "-b", "other")
  h.write_file(root, "f.txt", "b\n")
  h.commit(root, "other")
  h.git(root, "checkout", "-q", "main")
  vim.fn.delete(root .. "/f.txt")
  h.commit(root, "delete")
  eq(vim.system({ "git", "merge", "-q", "other" }, { cwd = root }):wait().code ~= 0, true)

  local src = must_resolve({ cwd = root, staged = true })
  local file = find(files_of(src), "f.txt")
  eq({ file.status, file.unmerged }, { "A", true })
  eq(contents(src, file), { old = {}, new = {} })
end

T["contents"]["a repository whose path ends in a space"] = function()
  local root = h.tmp_dir() .. "/repo "
  nested_repo(root, "one\n")
  h.write_file(root, "file.txt", "two\n")
  local src = must_resolve({ cwd = root })
  eq(src.root, root)
  local files = files_of(src)
  eq(paths(files), { "file.txt" })
  eq(contents(src, files[1]), { old = { "one" }, new = { "two" } })
end

T["contents"]["each read asks for the rest of the file"] = function()
  local root = new_repo({ ["big.txt"] = "a\n" }, "initial")
  h.write_file(root, "big.txt", string.rep("x", 99999) .. "\n")
  local src = must_resolve({ cwd = root })
  local file = find(files_of(src), "big.txt")
  local sizes = {}
  local lines = with_stub(vim.uv, "fs_read", function(real, fd, size, offset, cb)
    sizes[#sizes + 1] = size
    return real(fd, math.min(size, 60000), offset, cb)
  end, function()
    return wait(function(cb)
      src:new_lines(file, cb)
    end)
  end)
  eq(sizes, { 100000, 65536, 65536 })
  eq(lines, { string.rep("x", 99999) })
end

T["contents"]["an index path that looks like a stage number"] = function()
  local root = new_repo({ ["a.txt"] = "a\n" }, "initial")
  h.write_file(root, "2:x.txt", "colon\n")
  h.write_file(root, "x.txt", "plain\n")
  h.git(root, "add", "-A")
  local src = must_resolve({ cwd = root, staged = true })
  local files = files_of(src)
  eq(paths(files), { "2:x.txt", "x.txt" })
  eq(contents(src, files[1]), { old = {}, new = { "colon" } })
end

T["contents"]["each side is read on its own, in any order"] = function()
  local root = new_repo({ [".gitattributes"] = "*.txt diff\n", ["f.txt"] = "a\n" }, "initial")
  h.write_file(root, "f.txt", "a\0b\n")
  local src = must_resolve({ cwd = root })
  local file = find(files_of(src), "f.txt")
  eq(file.binary, nil)
  local new = wait(function(cb)
    src:new_lines(file, cb)
  end)
  local old = wait(function(cb)
    src:old_lines(file, cb)
  end)
  eq({ old = old, new = new }, { old = { "a" }, new = {} })
end

T["contents"]["a worktree file is read to its end, whatever the size of each read"] = function()
  local root = new_repo({ ["f.txt"] = "a\n" }, "initial")
  h.write_file(root, "f.txt", "hello\nworld\n")
  local src = must_resolve({ cwd = root })
  local file = find(files_of(src), "f.txt")
  local lines = with_stub(vim.uv, "fs_read", function(real, fd, size, offset, cb)
    return real(fd, math.min(size, 2), offset, cb)
  end, function()
    return { wait(function(cb)
      src:new_lines(file, cb)
    end) }
  end)
  eq(lines, { { "hello", "world" } })
end

T["context files"] = MiniTest.new_set()

T["context files"]["listed after the changes, in the order given, each once; no old side, no real path"] = function()
  local root = fixture()
  -- mod.txt is a change: not listed again.
  local src = must_resolve({ cwd = root, base = "v1", against = "feature", context = { "keep.txt", "mod.txt" } })
  local files = files_of(src)
  local want = vim.deepcopy(RANGE_FILES)
  want[#want + 1] = { path = "keep.txt", status = "M", added = 0, removed = 0, context = true }
  eq(files, want)
  eq(contents(src, files[#files]), { old = {}, new = { "keep" } })
  -- Not filtered, and set_context() replaces the list from now on.
  src = must_resolve({ cwd = root, base = "v1", against = "feature", files = { "mod.txt" } })
  eq(paths(files_of(src)), { "mod.txt" })
  src:set_context({ "dir/a.txt", "keep.txt", "keep.txt" })
  eq(paths(files_of(src)), { "mod.txt", "dir/a.txt", "keep.txt" })
end

T["context files"]["read at the reviewed version: worktree, index or ref; a missing one fails to read"] = function()
  local root = fixture()
  h.write_file(root, "add.txt", "new\nworktree\n")
  h.write_file(root, "keep.txt", "keep\nstaged\n")
  h.git(root, "add", "keep.txt")
  h.write_file(root, "keep.txt", "keep\nstaged\nworktree\n")
  local file = { path = "add.txt", status = "M", added = 0, removed = 0, context = true }
  -- add.txt is unstaged: the staged review does not have it as a change.
  local staged = must_resolve({ cwd = root, staged = true, context = { "add.txt" } })
  eq(paths(files_of(staged)), { "keep.txt", "add.txt" })
  eq(contents(staged, file), { old = {}, new = { "new" } })
  local worktree = must_resolve({ cwd = root })
  eq(contents(worktree, file), { old = {}, new = { "new", "worktree" } })
  local ref = must_resolve({ cwd = root, base = "v1", against = "main" })
  eq(contents(ref, { path = "keep.txt", status = "M", added = 0, removed = 0, context = true }), {
    old = {},
    new = { "keep" },
  })
  -- The file's own buffer is never shown for a context file; a file of the diff has one.
  eq(worktree:real_path(file), nil)
  eq(worktree:real_path({ path = "add.txt", status = "M", added = 1, removed = 0 }), root .. "/add.txt")
  for _, src in ipairs({ staged, worktree, ref }) do
    local lines, err = wait(function(cb)
      src:new_lines({ path = "nope.txt", status = "M", added = 0, removed = 0, context = true }, cb)
    end)
    eq({ lines, type(err) }, { nil, "string" })
  end
end

-- context_files(): the paths the new side has as a file, as context files, in the order given.
-- keep.txt and mod.txt are files everywhere; dir is a directory; untracked.txt is in the
-- worktree only; staged.txt in the index and the worktree; nope.txt nowhere; in the worktree
-- only, inner is a symlink to dir, out one to a directory outside the repository and meta one
-- to .git.
T["context files"]["context_files"] = MiniTest.new_set({
  parametrize = {
    { "worktree", {}, { "untracked.txt", "keep.txt", "staged.txt", "link.txt", "inner/a.txt" } },
    { "index", { staged = true }, { "keep.txt", "staged.txt" } },
    { "ref", { base = "v1", against = "feature" }, { "keep.txt" } },
  },
})

T["context files"]["context_files"]["%s: the new side's files, in the order given"] = function(_, spec, want)
  local root = fixture()
  h.write_file(root, "untracked.txt", "u\n")
  h.write_file(root, "staged.txt", "s\n")
  h.git(root, "add", "staged.txt")
  vim.uv.fs_symlink("keep.txt", root .. "/link.txt")
  vim.uv.fs_symlink("dir", root .. "/inner")
  local outside = h.tmp_dir()
  h.write_file(outside, "f.txt", "outside\n")
  vim.uv.fs_symlink(outside, root .. "/out")
  vim.uv.fs_symlink(".git", root .. "/meta")
  local src = must_resolve(vim.tbl_extend("force", { cwd = root }, spec))
  local asked = {
    "untracked.txt",
    "keep.txt",
    "nope.txt",
    "dir",
    "staged.txt",
    "keep.txt",
    "link.txt",
    "../keep.txt",
    "dir/../keep.txt",
    root .. "/keep.txt",
    ".git/HEAD",
    ".git",
    ".GIT/HEAD",
    "dir/.Git/config",
    "inner/a.txt",
    "out/f.txt",
    "meta/HEAD",
    "a\nb",
    "",
  }
  local files, err = wait(function(cb)
    src:context_files(asked, cb)
  end)
  eq(err, nil)
  eq(
    files,
    vim.tbl_map(function(path)
      return { path = path, status = "M", added = 0, removed = 0, context = true }
    end, want)
  )
end

T["context files"]["context_files in the worktree leaves out a file the user cannot read"] = function()
  local root = fixture()
  h.write_file(root, "secret.txt", "s\n")
  unreadable(root, "secret.txt")
  local src = must_resolve({ cwd = root })
  local files, err = wait(function(cb)
    src:context_files({ "secret.txt", "keep.txt" }, cb)
  end)
  eq(err, nil)
  eq(files, { { path = "keep.txt", status = "M", added = 0, removed = 0, context = true } })
end

T["context files"]["context_files with no path to look up calls back on a later turn, without git"] = function()
  local root = fixture()
  local src = must_resolve({ cwd = root, base = "v1", against = "feature" })
  local called = false
  -- selene: allow(incorrect_standard_library_use)
  local files = with_stub(vim, "system", function()
    called = true
    error("no git expected")
  end, function()
    return wait(function(cb)
      src:context_files({ "/abs", ".git/config" }, cb)
    end)
  end)
  eq({ files, called }, { {}, false })
end

T["errors"] = MiniTest.new_set()

T["errors"]["a libuv call that fails at once calls back with its error"] = function()
  local root = new_repo({ ["f.txt"] = "a\n" }, "initial")
  h.write_file(root, "f.txt", "b\n")
  local src = must_resolve({ cwd = root })
  local file = find(files_of(src), "f.txt")
  local result = with_stub(vim.uv, "fs_lstat", function()
    return nil, "EFAKE: stub"
  end, function()
    return { wait(function(cb)
      src:new_lines(file, cb)
    end) }
  end)
  eq(result, { nil, "source: read f.txt: EFAKE: stub" })
end

-- An open of a FIFO never returns, a read of a device never ends (#619): the new side of
-- anything but a regular file or a symlink fails at once, opening nothing.
T["errors"]["the new side of a worktree path that is not a regular file fails at once"] = MiniTest.new_set({
  parametrize = { { "a FIFO", "pipe" }, { "a character device", "devs/null" }, { "a directory", "dir" } },
})

T["errors"]["the new side of a worktree path that is not a regular file fails at once"]["%s"] = function(_, path)
  local root = new_repo({ ["f.txt"] = "a\n" }, "initial")
  h.run({ "mkfifo", root .. "/pipe" })
  -- No device can be made without root: a symlinked directory leads to one.
  assert(vim.uv.fs_symlink("/dev", root .. "/devs"))
  vim.fn.mkdir(root .. "/dir")
  local src = must_resolve({ cwd = root })
  local opened = 0
  local result = with_stub(vim.uv, "fs_open", function(real, ...)
    opened = opened + 1
    return real(...)
  end, function()
    return {
      wait(function(cb)
        src:new_lines({ path = path, status = "M", added = 0, removed = 0, context = true }, cb)
      end),
    }
  end)
  eq({ result, opened }, { { nil, ("source: read %s: not a regular file"):format(path) }, 0 })
end

T["errors"]["a worktree file swapped for a FIFO after its lstat fails at once, its descriptor closed"] = function()
  local root = new_repo({ ["f.txt"] = "a\n" }, "initial")
  h.run({ "mkfifo", root .. "/pipe" })
  local src = must_resolve({ cwd = root })
  local fds = {}
  local result = with_stub(vim.uv, "fs_lstat", function(real, _, cb)
    -- What the lstat saw before the swap: a regular file.
    return real(root .. "/f.txt", cb)
  end, function()
    return with_stub(vim.uv, "fs_open", function(real, path, flags, mode, cb)
      return real(path, flags, mode, function(err, fd)
        fds[#fds + 1] = fd
        cb(err, fd)
      end)
    end, function()
      return {
        wait(function(cb)
          src:new_lines({ path = "pipe", status = "M", added = 0, removed = 0, context = true }, cb)
        end),
      }
    end)
  end)
  eq(result, { nil, "source: read pipe: not a regular file" })
  eq(#fds, 1)
  -- Closed: a second close fails.
  eq(select(3, vim.uv.fs_close(fds[1])), "EBADF")
end

T["errors"]["a git failure is passed through, not taken for a missing ref"] = function()
  local root = new_repo({ ["f.txt"] = "a\n" }, "initial")
  local head = vim.trim(h.git(root, "rev-parse", "HEAD"))
  local object = ("%s/.git/objects/%s/%s"):format(root, head:sub(1, 2), head:sub(3))
  vim.uv.fs_chmod(object, tonumber("644", 8))
  h.write_file(root, ".git/objects/" .. head:sub(1, 2) .. "/" .. head:sub(3), "garbage")
  -- git prints `error:` lines before the `fatal:` one: the fatal one is the reason.
  local want = "^source: git rev%-parse: fatal: loose object " .. head .. " .* is corrupt$"
  for _, spec in ipairs({ {}, { base = "main" } }) do
    spec.cwd = root
    local src, err = resolve(spec)
    eq({ spec, src, (err or ""):match(want) ~= nil }, { spec, nil, true })
  end
end

T["errors"]["a throw calls back with an internal error"] = function()
  local src = must_resolve({ cwd = fixture() })
  local lines, err = wait(function(cb)
    src:old_lines(nil, cb)
  end)
  eq(lines, nil)
  eq(vim.startswith(err, "source: internal error: "), true)
end

T["errors"]["the editor's GIT_DIR and GIT_INDEX_FILE do not leak into git"] = function()
  local root = fixture()
  h.write_file(root, "keep.txt", "keep\nstaged\n")
  h.git(root, "add", "keep.txt")
  local saved = { GIT_DIR = vim.env.GIT_DIR, GIT_INDEX_FILE = vim.env.GIT_INDEX_FILE }
  vim.env.GIT_DIR, vim.env.GIT_INDEX_FILE = root .. "/missing", root .. "/missing-index"
  local ok, result = pcall(function()
    local src, err = resolve({ cwd = root, staged = true })
    return { err, src and paths(files_of(src)) }
  end)
  vim.env.GIT_DIR, vim.env.GIT_INDEX_FILE = saved.GIT_DIR, saved.GIT_INDEX_FILE
  eq(ok, true)
  eq(result, { nil, { "keep.txt" } })
end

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
    { { context = { 1 } }, "source: context must be a list of strings" },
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

T["errors"]["git killed by a signal, or failing for another reason than no repository"] = function()
  local root = fixture()
  local cases = {
    { { code = 0, signal = 9, stdout = "", stderr = "" }, "source: git rev-parse: killed by signal 9" },
    {
      { code = 128, signal = 0, stderr = "fatal: detected dubious ownership in repository at '/x'\n" },
      "source: git rev-parse: fatal: detected dubious ownership in repository at '/x'",
    },
    {
      { code = 128, signal = 0, stderr = "fatal: not a git repository (or any of the parent directories): .git\n" },
      "source: not a git repository: " .. root,
    },
  }
  for _, case in ipairs(cases) do
    local result = with_stub(vim, "system", function(real, cmd, opts, on_exit)
      if vim.tbl_contains(cmd, "--show-toplevel") then
        on_exit(case[1])
        return {}
      end
      return real(cmd, opts, on_exit)
    end, function()
      return { resolve({ cwd = root }) }
    end)
    eq({ case[1], result }, { case[1], { nil, case[2] } })
  end
end

T["errors"]["the current directory is read when resolve() is called"] = function()
  local root = fixture()
  local saved = vim.fn.getcwd()
  local result
  local ok, err = pcall(function()
    vim.cmd.cd(root)
    source().resolve({}, function(src, e)
      result = { src and src.root, e }
    end)
    vim.cmd.cd(h.tmp_dir())
    h.wait(function()
      return result ~= nil
    end)
  end)
  vim.cmd.cd(saved)
  eq({ ok, err }, { true, nil })
  eq(result, { root, nil })
end

T["deadline"] = MiniTest.new_set()

---Run `fn(slow)` with a git on PATH that never answers `subcommand` (`h.slow_git`); PATH is put
---back after, and what is left of the hung calls killed.
local function with_slow_git(subcommand, fn)
  local slow = h.slow_git(h.tmp_dir(), subcommand)
  local path = vim.env.PATH
  vim.env.PATH = slow.bin .. ":" .. path
  local ok, err = pcall(fn, slow)
  vim.env.PATH = path
  slow:kill()
  if not ok then
    error(err, 0)
  end
end

---`start(cb)`'s calls of `cb` so far, each with its arguments.
local function calls_of(start)
  local calls = {}
  start(function(...)
    calls[#calls + 1] = { ... }
  end)
  return calls
end

T["deadline"]["a git that does not answer"] = MiniTest.new_set({ parametrize = { { "rev-parse" }, { "diff" } } })

T["deadline"]["a git that does not answer"]["%s: one error, git and its child gone"] = function(subcommand)
  local root = new_repo({ ["f.txt"] = "a\n" }, "initial")
  h.write_file(root, "f.txt", "b\n")
  local src = must_resolve({ cwd = root })
  with_slow_git(subcommand, function(slow)
    local ms = h.timeout(300)
    source().GIT_TIMEOUT_MS = ms
    local calls = calls_of(function(cb)
      if subcommand == "diff" then
        src:files(cb)
      else
        source().resolve({ cwd = root }, cb)
      end
    end)
    h.wait(function()
      return #calls > 0
    end, 10000)
    eq(calls, { { nil, ("source: git %s: timed out after %d ms"):format(subcommand, ms) } })
    eq(slow:hung(), true)
    eq(
      h.wait(function()
        return slow:gone()
      end),
      true
    )
    -- The exit of the killed git does not call back again.
    h.settle(100)
    eq(#calls, 1)
  end)
end

T["deadline"]["a git that answered while the editor was blocked past the deadline is not timed out"] = function()
  local root = new_repo({ ["f.txt"] = "a\n" }, "initial")
  local ms = 100
  source().GIT_TIMEOUT_MS = ms
  local blocked = 0
  local calls = with_stub(vim, "system", function(real, ...)
    local proc = real(...)
    if blocked == 0 then
      -- Only this call, the first, has the short deadline: the ones after it must not run out.
      source().GIT_TIMEOUT_MS = 60000
      vim.uv.sleep(ms + h.timeout(500)) -- wait-ok: the event loop must not run while git answers
    end
    blocked = blocked + 1
    return proc
  end, function()
    local got = calls_of(function(cb)
      source().resolve({ cwd = root }, cb)
    end)
    h.wait(function()
      return #got > 0
    end, 10000)
    return got
  end)
  eq({ blocked > 0, #calls }, { true, 1 })
  eq({ calls[1][1] and calls[1][1].root, calls[1][2] }, { root, nil })
end

T["deadline"]["a git that exited while its child holds the output open is timed out"] = function()
  local root = new_repo({ ["f.txt"] = "a\n" }, "initial")
  local dir = h.tmp_dir()
  -- A git whose rev-parse exits at once and leaves a child with its stdout and stderr.
  h.write_file(dir, "git", {
    "#!/bin/sh",
    'case " $* " in',
    '*" rev-parse "*)',
    "  sleep 60 &",
    ('  echo $! > "%s/pid.tmp" && mv "%s/pid.tmp" "%s/pid"'):format(dir, dir, dir),
    "  exit 0",
    "  ;;",
    "esac",
    ("exec '%s' \"$@\""):format(vim.fn.exepath("git")),
  })
  assert(vim.uv.fs_chmod(dir .. "/git", tonumber("755", 8)))
  -- Its first run may take long (see h.slow_git).
  h.run({ dir .. "/git", "--version" })
  local ms = h.timeout(300)
  source().GIT_TIMEOUT_MS = ms
  local path = vim.env.PATH
  vim.env.PATH = dir .. ":" .. path
  local ok, calls = pcall(function()
    local got = calls_of(function(cb)
      source().resolve({ cwd = root }, cb)
    end)
    h.wait(function()
      return #got > 0
    end, 10000)
    return got
  end)
  vim.env.PATH = path
  local child = assert(tonumber(vim.fn.readfile(dir .. "/pid")[1]))
  vim.uv.kill(child, "sigkill")
  eq({ ok, calls }, { true, { { nil, ("source: git rev-parse: timed out after %d ms"):format(ms) } } })
  -- The output closes with the child, and git's exit does not call back again.
  h.settle(100)
  eq(#calls, 1)
end

T["deadline"]["the temporary index of the untracked files does not stay"] = MiniTest.new_set({
  parametrize = { { "add" }, { "diff" } },
})

T["deadline"]["the temporary index of the untracked files does not stay"]["%s"] = function(subcommand)
  local root = new_repo({ ["f.txt"] = "a\n" }, "initial")
  h.write_file(root, "new.txt", "new\n")
  local src = must_resolve({ cwd = root, untracked = true })
  with_slow_git(subcommand, function(slow)
    source().GIT_TIMEOUT_MS = h.timeout(1000)
    local index
    local calls = with_stub(vim.fn, "tempname", function(real)
      index = real()
      return index
    end, function()
      local got = calls_of(function(cb)
        src:files(cb)
      end)
      h.wait(function()
        return slow:hung()
      end, 10000)
      -- The index is there while git works on it.
      eq({ slow:hung(), vim.uv.fs_stat(index) ~= nil }, { true, true })
      if subcommand == "add" then
        -- What a real `git add` holds when it is killed: the lock of the index it writes.
        h.write_file(vim.fs.dirname(index), vim.fs.basename(index) .. ".lock", "")
      end
      h.wait(function()
        return #got > 0
      end, 10000)
      return got
    end)
    eq(#calls, 1)
    eq(calls[1][2]:match("^source: git %S+: timed out after %d+ ms$") ~= nil, true)
    eq({ vim.uv.fs_stat(index) == nil, vim.uv.fs_stat(index .. ".lock") == nil }, { true, true })
    eq(slow:gone() or h.wait(function()
      return slow:gone()
    end), true)
  end)
end

T["deadline"]["the editor's exit kills the git calls still running"] = function()
  local root = new_repo({ ["f.txt"] = "a\n" }, "initial")
  h.write_file(root, "f.txt", "b\n")
  local src = must_resolve({ cwd = root })
  with_slow_git("diff", function(slow)
    local calls = calls_of(function(cb)
      src:files(cb)
    end)
    -- Both diffs of the listing.
    eq(
      h.wait(function()
        return slow:hung(2)
      end, 10000),
      true
    )
    eq({ source().GIT_TIMEOUT_MS, #calls, slow:gone() }, { 60000, 0, false })
    vim.api.nvim_exec_autocmds("VimLeavePre", { group = "duet.review.source.git" })
    eq(
      h.wait(function()
        return slow:gone()
      end),
      true
    )
    h.wait(function()
      return #calls > 0
    end)
    eq(calls, { { nil, "source: git diff: killed by signal 9" } })
  end)
end

T["deadline"]["once the editor's exit began, no git is started"] = function()
  local root = new_repo({ ["f.txt"] = "a\n" }, "initial")
  h.write_file(root, "f.txt", "b\n")
  -- The first git call sets the exit's hook.
  local src = must_resolve({ cwd = root })
  vim.api.nvim_exec_autocmds("VimLeavePre", { group = "duet.review.source.git" })
  local spawned = 0
  with_stub(vim, "system", function(real, ...)
    spawned = spawned + 1
    return real(...)
  end, function()
    local calls = calls_of(function(cb)
      src:files(cb)
    end)
    eq(#calls, 0)
    h.wait(function()
      return #calls > 0
    end)
    eq(#calls, 1)
    eq(calls[1][2]:match("^source: git %S+: the editor is exiting$") ~= nil, true)
    eq(spawned, 0)
  end)
end

T["deadline"]["a --numstat that did not answer: its error, no listing by name, even with an unreadable file"] = function()
  local root = new_repo({ ["a.txt"] = "a\n", ["special.txt"] = "s\n" }, "initial")
  h.write_file(root, "a.txt", "A\n")
  h.write_file(root, "special.txt", "s\nchanged\n")
  unreadable(root, "special.txt")
  local src = must_resolve({ cwd = root })
  with_slow_git("--numstat", function()
    local ms = h.timeout(300)
    source().GIT_TIMEOUT_MS = ms
    local result, runs = with_git_runs(function()
      return { wait(function(cb)
        src:files(cb)
      end) }
    end)
    eq(result, { nil, ("source: git diff: timed out after %d ms"):format(ms) })
    eq(#numstat_runs(runs), 1)
  end)
end

T["default base"] = MiniTest.new_set()

T["default base"]["origin/HEAD, then main, then master; an error without them"] = function()
  local root = fixture()
  eq(must_resolve({ cwd = root, base = "default" }).base, "main")

  h.git(root, "update-ref", "refs/remotes/origin/trunk", "v1")
  h.git(root, "symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/trunk")
  local src = must_resolve({ cwd = root, base = "default" })
  eq({ src.base, src.old.rev }, { "origin/trunk", vim.trim(h.git(root, "rev-parse", "v1")) })
  eq(describe(src).label, "origin/trunk vs worktree (2 commits)")

  local master = new_repo({ ["a.txt"] = "a\n" }, "initial", "master")
  eq(must_resolve({ cwd = master, base = "default" }).base, "master")

  local neither = new_repo({ ["a.txt"] = "a\n" }, "initial", "dev")
  eq({ resolve({ cwd = neither, base = "default" }) }, { nil, "source: no default branch (origin/HEAD, main, master)" })
end

T["default base"]["origin/HEAD's lookup that did not answer: its error, not main"] = function()
  local root = fixture()
  h.git(root, "update-ref", "refs/remotes/origin/develop", "v1")
  h.git(root, "symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/develop")
  with_slow_git("refs/remotes/origin/HEAD", function()
    local ms = h.timeout(300)
    source().GIT_TIMEOUT_MS = ms
    local want = { nil, ("source: git symbolic-ref: timed out after %d ms"):format(ms) }
    eq({ resolve({ cwd = root, base = "default" }) }, want)
    eq({ resolve({ cwd = root, base = "v1", against = "default" }) }, want)
  end)
end

T["default base"]["origin/HEAD's lookup: exit 1 falls back to main, another exit is the error"] = function()
  -- No origin/HEAD: symbolic-ref exits 1.
  local root = fixture()
  local src, runs = with_git_runs(function()
    return must_resolve({ cwd = root, base = "default" })
  end)
  eq(src.base, "main")
  eq(#vim.tbl_filter(function(args)
    return args[1] == "symbolic-ref"
  end, runs), 1)

  -- A fatal one (exit 128): git cannot change to a directory that does not exist.
  local missing = vim.fs.joinpath(h.tmp_dir(), "missing")
  local result = with_git_runs(function()
    return { resolve({ cwd = root, base = "default" }) }
  end, function(cmd)
    if cmd[4] ~= "symbolic-ref" then
      return cmd
    end
    return vim.list_extend({ "git", "-C", missing }, cmd, 2)
  end)
  eq(result[1], nil)
  eq(vim.startswith(result[2], "source: git symbolic-ref: "), true)
  eq(result[2]:find(missing, 1, true) ~= nil, true)
end

T["default base"]["either side of a range, and as against"] = function()
  local root = fixture()
  local v1 = vim.trim(h.git(root, "rev-parse", "v1"))
  local symmetric = must_resolve({ cwd = root, base = "default...HEAD" })
  eq({ symmetric.base, symmetric.against, symmetric.old.rev }, { "main", "HEAD", v1 })
  eq(files_of(symmetric), RANGE_FILES)
  eq(describe(symmetric).label, "main...HEAD (2 commits)")
  eq(must_resolve({ cwd = root, base = "feature..default" }).against, "main")
  local against = must_resolve({ cwd = root, base = "v1", against = "default" })
  eq({ against.base, against.against, against.new.rev }, { "v1", "main", vim.trim(h.git(root, "rev-parse", "main")) })
end

T["repo_state()"] = MiniTest.new_set()

---The state of the repository at `cwd`, and the smart default of :Duet review for it.
local function state_of(cwd, opts)
  local state, err = wait(function(cb)
    source().repo_state(cwd, opts, cb)
  end)
  eq(err, nil)
  return state, { require("duet.review.args").smart_default(state) }
end

T["repo_state()"]["each state of a fixture repository and the smart default for it"] = function()
  -- main with two commits, clean.
  local root = new_repo({ ["a.txt"] = "a\n" }, "initial")
  h.write_file(root, "a.txt", "A\n")
  h.commit(root, "change")
  local state, pick = state_of(root)
  eq(state, { root = root, branch = "main", default = "main", dirty = false, has_parent = true, at_default = true })
  eq(pick, { { fields = { base = "HEAD~1", against = "HEAD" } } })

  -- main, dirty: a staged change counts, as an unstaged one does; an untracked file does not.
  h.write_file(root, "new.txt", "untracked\n")
  eq(state_of(root).dirty, false)
  -- '--untracked': an untracked file counts.
  eq(state_of(root, { untracked = true }).dirty, true)
  h.write_file(root, "a.txt", "AA\n")
  state, pick = state_of(root)
  eq({ state.dirty, pick }, { true, { { fields = {} } } })
  h.git(root, "add", "a.txt")
  eq(state_of(root).dirty, true)
  h.git(root, "reset", "-q", "--hard")

  -- feature, clean, from a subdirectory.
  h.git(root, "checkout", "-q", "-b", "feature")
  h.write_file(root, "sub/b.txt", "b\n")
  h.commit(root, "feature")
  state, pick = state_of(root .. "/sub")
  eq(state, { root = root, branch = "feature", default = "main", dirty = false, has_parent = true, at_default = false })
  eq(pick, { { fields = { base = "main...HEAD" } } })

  -- feature, dirty: ask.
  h.write_file(root, "a.txt", "dirty\n")
  state, pick = state_of(root)
  eq(state.dirty, true)
  eq(pick, {
    {
      ask = {
        { label = "Uncommitted changes", fields = {} },
        { label = "Branch vs main", fields = { base = "main...HEAD" } },
      },
    },
  })

  -- detached HEAD: no branch.
  h.git(root, "checkout", "-q", "--detach", "HEAD")
  eq(state_of(root).branch, nil)
  -- detached at main's tip: the branch against main is empty, the last commit instead.
  h.git(root, "checkout", "--", "a.txt")
  h.git(root, "checkout", "-q", "--detach", "main")
  state, pick = state_of(root)
  eq({ state.branch, state.at_default }, { nil, true })
  eq(pick, { { fields = { base = "HEAD~1", against = "HEAD" } } })
end

T["repo_state()"]["on origin/HEAD's branch, neither main nor master: the default branch"] = function()
  local root = new_repo({ ["a.txt"] = "a\n" }, "initial", "trunk")
  h.write_file(root, "a.txt", "A\n")
  h.commit(root, "change")
  h.git(root, "update-ref", "refs/remotes/origin/trunk", "HEAD")
  h.git(root, "symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/trunk")
  local state, pick = state_of(root)
  eq({ state.branch, state.default }, { "trunk", "origin/trunk" })
  eq(pick, { { fields = { base = "HEAD~1", against = "HEAD" } } })
  h.write_file(root, "a.txt", "dirty\n")
  eq(select(2, state_of(root)), { { fields = {} } })
end

T["repo_state()"]["only the changes the path filters keep count, renames by either path"] = function()
  local root = new_repo({ ["a.txt"] = "a\n", ["lua/b.lua"] = "b\n", ["old.txt"] = "o\n" }, "initial")
  h.write_file(root, "a.txt", "A\n")
  eq(state_of(root, { files = { "lua/b.lua" } }).dirty, false)
  eq(state_of(root, { files = { "a.txt" } }).dirty, true)
  eq(state_of(root, { include = { "lua" } }).dirty, false)
  eq(state_of(root, { exclude = { "a.txt" } }).dirty, false)
  eq(state_of(root, { exclude = { "lua" } }).dirty, true)
  h.git(root, "checkout", "--", "a.txt")
  h.git(root, "mv", "old.txt", "new.txt")
  eq(state_of(root, { files = { "old.txt" } }).dirty, true)
  eq(state_of(root, { files = { "new.txt" } }).dirty, true)
  eq(state_of(root, { files = { "a.txt" } }).dirty, false)
end

T["repo_state()"]["--untracked: each untracked file counts, by its path, a nested repository not"] = function()
  local root = new_repo({ ["a.txt"] = "a\n" }, "initial")
  h.write_file(root, "dir/u.txt", "u\n")
  eq(state_of(root, { untracked = true, files = { "dir/u.txt" } }).dirty, true)
  eq(state_of(root, { untracked = true, exclude = { "dir/u.txt" } }).dirty, false)
  vim.fn.delete(root .. "/dir", "rf")
  local nested = root .. "/nested"
  vim.fn.mkdir(nested, "p")
  h.git(nested, "init", "-q")
  eq(state_of(root, { untracked = true }).dirty, false)
end

T["repo_state()"]["--untracked: a file the user cannot read does not count, as Source:files() leaves it out"] = function()
  local root = new_repo({ ["a.txt"] = "a\n" }, "initial")
  h.write_file(root, "secret.txt", "s\n")
  unreadable(root, "secret.txt")
  eq(state_of(root, { untracked = true }).dirty, false)
  h.write_file(root, "new_u.txt", "u\n")
  eq(state_of(root, { untracked = true }).dirty, true)
end

T["repo_state()"]["a rename in the worktree (an intent-to-add file) counts by its old path"] = function()
  local root = new_repo({ ["old.txt"] = "same\nlines\nhere\n" }, "initial")
  vim.uv.fs_rename(root .. "/old.txt", root .. "/new.txt")
  h.git(root, "add", "-N", "new.txt")
  -- ` R new.txt\0old.txt\0`: the old path follows in the next entry.
  eq(vim.startswith(h.git(root, "status", "--porcelain"), " R"), true)
  eq(state_of(root, { files = { "old.txt" } }).dirty, true)
  eq(state_of(root, { files = { "other.txt" } }).dirty, false)
end

T["repo_state()"]["an unborn HEAD has no parent, and is no error"] = function()
  local root = new_repo({ ["a.txt"] = "a\n" })
  local state = state_of(root)
  eq({ state.branch, state.has_parent }, { "main", false })
end

T["repo_state()"]["a root commit has no parent; no repository is an error"] = function()
  local root = new_repo({ ["a.txt"] = "a\n" }, "initial")
  local state, pick = state_of(root)
  eq({ state.branch, state.dirty, state.has_parent }, { "main", false, false })
  eq(pick, { nil, "review: HEAD has no parent commit: give a base" })

  local plain = vim.fn.tempname()
  vim.fn.mkdir(plain, "p")
  eq(
    { wait(function(cb)
      source().repo_state(plain, nil, cb)
    end) },
    { nil, "source: not a git repository: " .. plain }
  )
end

T["repo_state()"]["a git that did not answer is an error, not a state"] = MiniTest.new_set({
  parametrize = {
    { "refs/remotes/origin/HEAD", "symbolic-ref" },
    { "main^{commit}", "rev-parse" },
    { "HEAD^{commit}", "rev-parse" },
  },
})

T["repo_state()"]["a git that did not answer is an error, not a state"]["%s"] = function(arg, subcommand)
  local root = new_repo({ ["a.txt"] = "a\n" }, "initial")
  h.write_file(root, "a.txt", "A\n")
  h.commit(root, "change")
  with_slow_git(arg, function()
    local ms = h.timeout(300)
    source().GIT_TIMEOUT_MS = ms
    eq(
      { wait(function(cb)
        source().repo_state(root, nil, cb)
      end) },
      { nil, ("source: git %s: timed out after %d ms"):format(subcommand, ms) }
    )
  end)
end

T["repo_state()"]["the default branch's tip: git's failure is the error"] = function()
  local root = new_repo({ ["a.txt"] = "a\n" }, "initial")
  local missing = vim.fs.joinpath(h.tmp_dir(), "missing")
  local verified = 0
  local result = with_git_runs(function()
    return { wait(function(cb)
      source().repo_state(root, nil, cb)
    end) }
  end, function(cmd)
    if not vim.tbl_contains(cmd, "main^{commit}") then
      return cmd
    end
    -- The first is the default branch's lookup, the second its tip.
    verified = verified + 1
    return verified == 2 and vim.list_extend({ "git", "-C", missing }, cmd, 2) or cmd
  end)
  eq({ verified, result[1] }, { 2, nil })
  eq(vim.startswith(result[2], "source: git rev-parse: "), true)
  eq(result[2]:find(missing, 1, true) ~= nil, true)
end

T["repo_state()"]["an unborn HEAD beside a default branch is no error, and not at it"] = function()
  local root = new_repo({ ["a.txt"] = "a\n" }, "initial")
  h.git(root, "checkout", "-q", "--orphan", "dev")
  local state = state_of(root)
  eq({ state.branch, state.default, state.has_parent, state.at_default }, { "dev", "main", false, false })
end

T["repo_state()"]["no origin/HEAD, main or master: no default branch, and no error"] = function()
  local root = new_repo({ ["a.txt"] = "a\n" }, "initial", "dev")
  h.write_file(root, "a.txt", "A\n")
  h.commit(root, "change")
  local state = state_of(root)
  eq({ state.branch, state.default, state.at_default }, { "dev", nil, false })
end

T["describe()"] = MiniTest.new_set()

T["describe()"]["parses the commits with log.showSignature set"] = function()
  if vim.fn.executable("ssh-keygen") ~= 1 then
    MiniTest.skip("needs ssh-keygen")
  end
  local root = new_repo({ ["a.txt"] = "a\n" }, "initial")
  local key = h.tmp_dir() .. "/key"
  h.run({ "ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", key })
  h.git(root, "config", "gpg.format", "ssh")
  h.git(root, "config", "user.signingkey", key)
  h.write_file(root, "a.txt", "b\n")
  h.git(root, "add", "a.txt")
  h.git(root, "commit", "-q", "-S", "-m", "signed")
  h.git(root, "config", "log.showSignature", "true")
  local d = describe(must_resolve({ cwd = root, base = "HEAD~1..HEAD" }))
  eq(d, {
    label = "HEAD~1..HEAD (1 commit)",
    commits = { { hash = vim.trim(h.git(root, "rev-parse", "--short", "HEAD")), subject = "signed" } },
  })
end

T["describe()"]["labels each mode and lists the commits in range"] = function()
  local root = fixture()
  local short = function(rev)
    return vim.trim(h.git(root, "rev-parse", "--short", rev))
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
  ---@diagnostic disable-next-line: assign-type-mismatch -- a bad spec, on purpose
  s.resolve({ files = "bad" }, record("invalid"))
  eq(calls, {})
  h.wait(function()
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
  h.wait(function()
    return #calls == 6
  end)
  eq(#calls, 6)
end

T["async"]["wait() gives up after its timeout"] = function()
  eq({ source().wait(function() end, 50) }, { nil, "source: timed out after 50 ms" })
end

return T
