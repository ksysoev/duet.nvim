local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set({ hooks = { pre_case = h.reset_modules } })

T["git_root()"] = MiniTest.new_set()

T["git_root()"]["finds the repository root"] = function()
  local root = h.tmp_git_repo({ ["a/b/file.lua"] = "x" })
  local util = require("duet.util")
  local cases = {
    { name = "from the root", path = root },
    { name = "from a nested directory", path = root .. "/a/b" },
    { name = "from a file path", path = root .. "/a/b/file.lua" },
  }
  for _, case in ipairs(cases) do
    eq({ case.name, util.git_root(case.path) }, { case.name, root })
  end
end

T["git_root()"]["returns nil outside a repository"] = function()
  local dir = h.tmp_dir()
  eq(require("duet.util").git_root(dir), nil)
end

T["git_root()"]["handles a worktree whose .git is a file"] = function()
  local root = h.tmp_git_repo({ ["f.txt"] = "x" })
  h.run({ "git", "add", "." }, root)
  h.run({ "git", "commit", "-q", "-m", "init" }, root)
  local worktree = h.tmp_dir() .. "/wt"
  h.run({ "git", "worktree", "add", "-q", worktree }, root)
  eq(vim.uv.fs_stat(worktree .. "/.git").type, "file")
  eq(require("duet.util").git_root(worktree .. "/f.txt"), worktree)
end

T["relpath()"] = MiniTest.new_set({
  parametrize = {
    { "inside", "/a/b/c.lua", "/a/b", "c.lua", true },
    { "nested", "/a/b/c/d.lua", "/a/b", "c/d.lua", true },
    { "root with a trailing slash", "/a/b/c.lua", "/a/b/", "c.lua", true },
    { "path with .. segments", "/a/b/x/../c.lua", "/a/b", "c.lua", true },
    { "path equal to root", "/a/b", "/a/b", ".", true },
    { "outside", "/x/y.lua", "/a/b", "/x/y.lua", false },
    { "sibling with a shared prefix", "/a/bc/d.lua", "/a/b", "/a/bc/d.lua", false },
  },
})

T["relpath()"]["%s"] = function(_, path, root, expected, inside)
  local rel, is_inside = require("duet.util").relpath(path, root)
  eq(rel, expected)
  eq(is_inside, inside)
end

T["path_of_name()"] = MiniTest.new_set({
  parametrize = {
    { "an absolute path", "/a/b.lua", "/a/b.lua" },
    { "a path to normalize", "/a//c/../b.lua", "/a/b.lua" },
    { "an empty name", "", false },
    { "a duet:// name", "duet://fake/1", false },
    { "another scheme", "oil:///a/b", false },
    { "a file:// URI", "file:///a/b.lua", false },
    { "a scheme with + . -", "git+ssh.x-y://host/a", false },
  },
})

T["path_of_name()"]["%s"] = function(_, name, want)
  eq(require("duet.util").path_of_name(name), want or nil)
end

T["path_of_name()"]["makes a relative name absolute"] = function()
  eq(require("duet.util").path_of_name("x/b.lua"), vim.fs.normalize(vim.fn.getcwd() .. "/x/b.lua"))
end

T["file_path()"] = MiniTest.new_set()

T["file_path()"]["gives the path only for a buffer of a real file"] = function()
  local dir = h.tmp_dir()
  local file = dir .. "/a.lua"
  vim.fn.writefile({ "x" }, file)
  -- Each case makes a buffer and returns it with the expected path (false: nil).
  local cases = {
    {
      name = "normal file",
      make = function()
        vim.cmd.edit(vim.fn.fnameescape(file))
        return vim.api.nvim_get_current_buf(), file
      end,
    },
    {
      name = "unnamed buffer",
      make = function()
        return vim.api.nvim_create_buf(true, false), false
      end,
    },
    {
      name = "duet:// buffer",
      make = function()
        local buf = vim.api.nvim_create_buf(false, false)
        vim.api.nvim_buf_set_name(buf, "duet://fake/1")
        return buf, false
      end,
    },
    {
      name = "another scheme",
      make = function()
        local buf = vim.api.nvim_create_buf(false, false)
        vim.api.nvim_buf_set_name(buf, "oil://" .. dir .. "/")
        return buf, false
      end,
    },
    {
      name = "terminal",
      make = function()
        -- A plain `sh`, not :terminal, which would start the user's $SHELL.
        local buf = vim.api.nvim_create_buf(false, true)
        vim.api.nvim_buf_call(buf, function()
          vim.fn.jobstart({ "sh", "-c", "sleep 30" }, { term = true })
        end)
        return buf, false
      end,
    },
    {
      -- No file system check: a directory's buffer gives its path, as before.
      name = "directory",
      make = function()
        local buf = vim.api.nvim_create_buf(true, false)
        vim.api.nvim_buf_set_name(buf, dir)
        return buf, vim.fs.normalize(dir)
      end,
    },
    {
      name = "help",
      make = function()
        vim.cmd("help help")
        return vim.api.nvim_get_current_buf(), false
      end,
    },
    {
      name = "quickfix",
      make = function()
        vim.fn.setqflist({ { filename = file, lnum = 1, text = "x" } })
        vim.cmd("copen")
        return vim.api.nvim_get_current_buf(), false
      end,
    },
    {
      name = "named buffer with a special buftype",
      make = function()
        local buf = vim.api.nvim_create_buf(false, true)
        vim.api.nvim_buf_set_name(buf, file .. ".scratch")
        return buf, false
      end,
    },
  }
  local util = require("duet.util")
  local before = {}
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    before[b] = true
  end
  local win = vim.api.nvim_get_current_win()
  local function clean_up()
    vim.fn.setqflist({})
    vim.cmd("silent! cclose | silent! helpclose")
    vim.api.nvim_set_current_win(win)
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
      if not before[b] then
        vim.api.nvim_buf_delete(b, { force = true }) -- also stops a terminal's job
      end
    end
  end
  for _, case in ipairs(cases) do
    local ok, err = pcall(function()
      local buf, want = case.make()
      eq({ case.name, util.file_path(buf) }, { case.name, want or nil })
    end)
    clean_up()
    if not ok then
      error(err, 0)
    end
  end
  local wiped = vim.api.nvim_create_buf(false, false)
  vim.api.nvim_buf_delete(wiped, { force = true })
  eq(util.file_path(wiped), nil)
end

T["is_float()"] = MiniTest.new_set()

T["is_float()"]["tells a floating window from a split"] = function()
  local util = require("duet.util")
  local buf = vim.api.nvim_create_buf(false, true)
  local float = vim.api.nvim_open_win(buf, false, { relative = "editor", row = 1, col = 1, width = 5, height = 2 })
  eq({ util.is_float(0), util.is_float(float) }, { false, true })
  vim.api.nvim_win_close(float, true)
end

T["notify()"] = MiniTest.new_set()

T["notify()"]["prefixes the message and defaults to INFO"] = function()
  local capture = h.capture_notify()
  require("duet.util").notify("hello")
  require("duet.util").notify("bad", vim.log.levels.ERROR)
  capture.restore()
  eq(capture.messages, {
    { msg = "[duet] hello", level = vim.log.levels.INFO },
    { msg = "[duet] bad", level = vim.log.levels.ERROR },
  })
end

T["notify()"]["works from a fast event"] = function()
  local capture = h.capture_notify()
  local util = require("duet.util")
  local timer = assert(vim.uv.new_timer())
  timer:start(0, 0, function()
    util.notify("from timer")
  end)
  vim.wait(1000, function()
    return #capture.messages > 0
  end)
  timer:close()
  capture.restore()
  eq(capture.messages, { { msg = "[duet] from timer", level = vim.log.levels.INFO } })
end

return T
