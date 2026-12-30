---@brief Diff sources: a review spec (revdiff's scopes) turned into the changed files of a git
--- repository and their old and new contents. Pure git plumbing, no UI.
---
--- Modes, by the spec's fields:
---   {}                      HEAD vs worktree (staged and unstaged changes)
---   { staged = true }       HEAD vs index
---   { base = "B" }          B vs worktree
---   { base = "A", against = "B" } or { base = "A..B" }   A vs B
---   { base = "A...B" }      merge-base of A and B vs B
--- A ref `"default"` (the base, either side of a range, or against) is origin/HEAD, else main,
--- else master. Every git call runs through
--- |vim.system()| with a callback, and every callback of this module runs on the main loop on a
--- later turn. A git call has `M.GIT_TIMEOUT_MS` to answer: after that it is killed with every
--- process it started, and fails with `source: git <cmd>: timed out after <N> ms`; the calls
--- still running when the editor exits are killed too. `M.wait()` is a synchronous wrapper for
--- tests.
---
--- ```lua
--- require("duet.review.source").resolve({ base = "main...HEAD" }, function(src, err)
---   src:files(function(files, err) end)
--- end)
--- ```

local M = {}

---How long one git call may take, in ms, read at each call. Each call of a chain has its own.
---@type integer
M.GIT_TIMEOUT_MS = 60000

---@class duet.review.Spec
---@field cwd? string directory inside the repository (default: the current directory)
---@field base? string ref, `"A..B"` or `"A...B"`; a ref `"default"` is origin/HEAD, then main, then master
---@field against? string second ref, with `base`
---@field staged? boolean the index instead of the worktree
---@field untracked? boolean include untracked files (only when the new side is the worktree)
---@field worktree? boolean the uncommitted changes, as without refs and `staged`: |:Duet-review| skips its smart default
---@field files? string[] only these paths (exact, or a suffix after a `/`)
---@field include? string[] only paths under these (a path or a directory prefix)
---@field exclude? string[] leave out paths under these (after `include`)
---@field annotations? string |:Duet-review| only: a revdiff file to add the annotations of; not
---part of the scope (cmd_review() takes it out before the spec is resolved)
---@field context? string[] repo-relative paths of unchanged files to list after the changes, as
---context files (an explanation's context steps): not filtered, and not part of the scope

---@class duet.review.File
---@field path string repo-relative path (the new path of a rename)
---@field old_path? string the old path, renames only
---@field status "A"|"M"|"D"|"R"
---@field added integer lines added (0 for a binary file)
---@field removed integer lines removed (0 for a binary file)
---@field binary? true
---@field untracked? true
---@field submodule? true a submodule (gitlink): no contents, both sides read as `{}`
---@field unmerged? true unmerged in the index: an index side reads as `{}`
---@field context? true an unchanged file listed for context (duet.review.Spec's `context`): no
---old side (it reads as `{}`), the new side read-only, shown in one pane by the renderer

---@class duet.review.Commit
---@field hash string abbreviated hash
---@field subject string

---@class duet.review.Description
---@field label string e.g. `"main...HEAD (3 commits)"`
---@field commits? duet.review.Commit[] the commits in range, newest first (the git source's;
---the view reads only `label`)
---@field truncated? true more than `MAX_COMMITS` commits: the list stops there

---@class duet.review.Side
---@field kind "rev"|"index"|"worktree"
---@field rev? string commit or tree hash, for kind `"rev"`

---A git source of a review (duet.review.SourceLike). Its other fields are git's: only this
---module reads them; the view and the review session call the interface's methods.
---@class duet.review.Source: duet.review.SourceLike
---@field root string repository root
---@field mode "uncommitted"|"staged"|"base"|"range"
---@field old duet.review.Side always kind `"rev"`
---@field new duet.review.Side
---@field head? string HEAD's commit, nil when HEAD is unborn
---@field base? string the base ref as given (`"default"` resolved to its name), for labels
---@field against? string the second ref as given, for labels
---@field symmetric boolean `A...B`: `old` is their merge base
---@field untracked boolean untracked files are listed
---@field filter { files?: string[], include?: string[], exclude?: string[] }
---@field context string[] the context files to list after the changes (see set_context())
local Source = {}
Source.__index = Source

local MAX_COMMITS = 500
-- Git reads this much of a file to tell a binary one (a NUL in it).
local BINARY_PROBE = 8000
-- Bytes asked for per read of a worktree file, at least.
local READ_CHUNK = 65536

-- Asynchronous steps written in order: `async(body, cb)` runs `body` in a coroutine, and
-- `await(start)` inside it calls `start(resume)` and yields until `resume(...)` runs, giving
-- its values. `cb` gets body's return values. Every `start` here calls back on a later turn,
-- never inside the call, and `body` starts on a later turn too, so `cb` never runs inside the
-- call that started it. A throw in `body` is logged and gives `cb(nil, "source: internal error: …")`.

---@param body async fun(): any, any
---@param cb fun(value: any, err: any)
local function async(body, cb)
  local co = coroutine.create(body)
  local function step(...)
    local ok, a, b = coroutine.resume(co, ...)
    if not ok then
      require("duet.log").error("source: %s", debug.traceback(co, a))
      return cb(nil, "source: internal error: " .. tostring(a))
    end
    if coroutine.status(co) == "dead" then
      cb(a, b)
    else
      a(step)
    end
  end
  vim.schedule(step)
end

---@param start fun(resume: fun(...))
---@return any ... the values `resume` got
---@async
local function await(start)
  return coroutine.yield(start)
end

---The reason in git's stderr: its first `fatal:` line, else its first `error:` line, else its
---first line (warnings and hints come before the reason, errors before the fatal one).
---@param text? string
---@return string
local function reason(text)
  local lines = vim.tbl_map(vim.trim, vim.split(text or "", "\n", { plain = true }))
  for _, prefix in ipairs({ "fatal:", "error:" }) do
    for _, line in ipairs(lines) do
      if vim.startswith(line, prefix) then
        return line
      end
    end
  end
  return lines[1] ~= "" and lines[1] or "failed"
end

-- Variables that would point git at another repository, index or object store than `root`'s:
-- the editor's environment may have them (e.g. Neovim started from a git hook).
local REPO_ENV = { "GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY", "GIT_COMMON_DIR" }

---The environment for git: this process's, without `REPO_ENV`, with `extra` over it.
---@param extra table<string, string>
---@return table<string, string>
local function git_env(extra)
  local env = vim.uv.os_environ()
  for _, name in ipairs(REPO_ENV) do
    env[name] = nil
  end
  return vim.tbl_extend("force", env, extra)
end

-- How long a git that has exited at its deadline has for the rest of its output to be read.
local EXIT_GRACE_MS = 1000

-- The git calls still running, so the editor's exit can kill them.
local running = {} ---@type table<vim.SystemObj, true>
local leave_set = false
-- The editor is exiting: no git is started any more, which nothing would kill.
local leaving = false

---Kill a git call and every process it started: it runs in a process group of its own
---(`detach`), so a child of git (a pager, a filter, a credential or fsmonitor helper) goes with
---it, which would also hold its output open and the call's exit with it. The cost of its own
---session: no SIGHUP reaches it when the terminal goes, so an editor that dies without
---VimLeavePre (a crash, SIGKILL) leaves a git that never answers running.
---
---A git that has exited is not signalled: its pid, and the group of that number, may be
---another's by now. vim.system closes the process handle when git exits, before the call's
---exit callback, which waits for the output pipes that a child of git may hold open; so
---`is_closing()` says it. The children of an exited git are then left alone.
---@param proc vim.SystemObj
local function kill_git(proc)
  if not proc.pid or (proc.is_closing and proc:is_closing()) then
    return
  end
  if not vim.uv.kill(-proc.pid, "sigkill") then
    pcall(proc.kill, proc, "sigkill")
  end
end

---Kill each git call still running when the editor exits, so none outlives it, and start none
---after that: a killed call's callback still runs while the editor goes, and a caller that
---falls back on another git call would start it.
local function kill_git_on_leave()
  if leave_set then
    return
  end
  leave_set = true
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = vim.api.nvim_create_augroup("duet.review.source.git", { clear = true }),
    callback = function()
      leaving = true
      for proc in pairs(running) do
        kill_git(proc)
      end
      running = {}
    end,
  })
end

---Run git in `root`; `cb(stdout, nil)` or `cb(nil, err, code)` on the main loop, once. `code` is
---git's exit code (nil when git did not run, or was stopped): 1 is "not found" for `rev-parse
-----verify --quiet` and `merge-base`, anything else a failure. A git that has not exited after
---`M.GIT_TIMEOUT_MS` is killed with its process group (kill_git()), and the error is
---`source: git <cmd>: timed out after <N> ms`. A git that has exited by then, with its output
---not read to the end, has `EXIT_GRACE_MS` more before that error. Once the editor is exiting,
---git is not started: the error is `source: git <cmd>: the editor is exiting`.
---@param root string
---@param args string[]
---@param opts? { stdin?: string, index?: string }
---@param cb fun(stdout: string|nil, err: string|nil, code: integer|nil)
local function git(root, args, opts, cb)
  opts = opts or {}
  local cmd = { "git", "-c", "core.quotepath=off" }
  vim.list_extend(cmd, args)
  local env = git_env({ GIT_LITERAL_PATHSPECS = "1", GIT_OPTIONAL_LOCKS = "0", GIT_INDEX_FILE = opts.index })
  local sys_opts = { cwd = root, env = env, clear_env = true, text = false, stdin = opts.stdin, detach = true }
  local timeout_ms = M.GIT_TIMEOUT_MS
  -- This call's end: git's exit or the deadline, whichever comes first; the other is ignored.
  local ended, exited = false, false
  local deadline ---@type duet.Poll|nil
  local proc ---@type vim.SystemObj|nil
  ---@param stdout string|nil
  ---@param err string|nil
  ---@param code? integer
  local function finish(stdout, err, code)
    if ended then
      return
    end
    ended = true
    if deadline then
      deadline:cancel()
    end
    cb(stdout, err, code)
  end
  if leaving then
    vim.schedule(function()
      finish(nil, ("source: git %s: the editor is exiting"):format(args[1]))
    end)
    return
  end
  local ok, spawned = pcall(vim.system, cmd, sys_opts, function(res)
    -- Reaped: its process group may be another's by now, so nothing signals it any more.
    exited = true
    if proc then
      running[proc] = nil
    end
    vim.schedule(function()
      if (res.signal or 0) ~= 0 then
        finish(nil, ("source: git %s: killed by signal %d"):format(args[1], res.signal))
      elseif res.code ~= 0 then
        finish(nil, ("source: git %s: %s"):format(args[1], reason(res.stderr)), res.code)
      else
        finish(res.stdout or "", nil)
      end
    end)
  end)
  if not ok then
    vim.schedule(function()
      finish(nil, "source: git: " .. tostring(spawned))
    end)
    return
  end
  proc = spawned --[[@as vim.SystemObj]]
  if not exited then
    running[proc] = true
    kill_git_on_leave()
  end
  -- Not vim.system's own timeout: it sends SIGTERM to git alone, and calls back only once the
  -- output pipes close, which a child of git may keep open.
  local poll = require("duet.util").poll
  local function is_ended()
    return ended
  end
  local function time_out()
    if ended or exited then
      return
    end
    running[proc] = nil
    kill_git(proc)
    finish(nil, ("source: git %s: timed out after %d ms"):format(args[1], timeout_ms))
  end
  deadline = poll(timeout_ms, is_ended, function(_, timed_out)
    if not timed_out or ended or exited then
      -- `exited`: git answered in time and its result is on its way (scheduled above). A main
      -- loop that was blocked past the deadline is not git's timeout.
      return
    end
    if proc.is_closing and proc:is_closing() then
      -- Git exited in time, but its output is not read to the end yet: after a blocked main
      -- loop that takes a few more turns. Only a child of git that holds the output open
      -- keeps the result away for longer.
      deadline = poll(EXIT_GRACE_MS, is_ended, function(_, late)
        if late then
          time_out()
        end
      end, { later = true, name = "source" })
      return
    end
    time_out()
  end, { later = true, name = "source" })
end

---`git()` inside `async`: returns stdout, or nil, the error and git's exit code.
---@param root string
---@param args string[]
---@param opts? { stdin?: string, index?: string }
---@return string|nil stdout
---@return string|nil err
---@return integer|nil code
---@async
local function run_git(root, args, opts)
  return await(function(resume)
    git(root, args, opts, resume)
  end)
end

---A libuv fs call inside `async`: returns its result, or nil and the error.
---@param name string e.g. "fs_lstat"
---@param ... any its arguments, before the callback
---@return any result
---@return string|nil err
---@async
local function fs(name, ...)
  local args = vim.F.pack_len(...)
  return await(function(resume)
    args.n = args.n + 1
    args[args.n] = vim.schedule_wrap(function(err, result)
      resume(result, err)
    end)
    -- A call that fails at once returns nil and the error, and never calls back.
    local req, err = vim.uv[name](vim.F.unpack_len(args))
    if not req then
      vim.schedule(function()
        resume(nil, err or (name .. ": failed"))
      end)
    end
  end)
end

---Run `tasks` at once; `cb(results)` when all are done, or `cb(nil, err)` on the first error.
---@param tasks fun(done: fun(value: any, err: string|nil))[]
---@param cb fun(results: any[]|nil, err: string|nil)
local function all(tasks, cb)
  local results, left, failed = {}, #tasks, false
  for i, task in ipairs(tasks) do
    task(function(value, err)
      if failed then
        return
      end
      if err then
        failed = true
        return cb(nil, err)
      end
      results[i] = value
      left = left - 1
      if left == 0 then
        cb(results)
      end
    end)
  end
end

---Of the worktree `paths` (relative to `root`), those git can hash: a regular file the user can
---read, or a symbolic link, read or not (git stores its target, not what it points to). Anything
---else, a file the user cannot read (e.g. mode 000), a FIFO, a socket or a device, makes git fail
---to hash it, and with it the whole diff, so it is left out (#369, #622).
---@param root string
---@param paths string[]
---@return string[] readable in the order given
---@async
local function readable(root, paths)
  if #paths == 0 then
    return {}
  end
  local tasks = {}
  for i, path in ipairs(paths) do
    local full = vim.fs.joinpath(root, path)
    tasks[i] = function(done)
      -- Never an error: a path that cannot be checked is unreadable.
      local function check()
        local ok = vim.uv.fs_access(full, "R", function(_, can)
          done(can == true)
        end)
        if not ok then
          done(false)
        end
      end
      local ok = vim.uv.fs_lstat(full, function(_, stat)
        if stat and stat.type == "link" then
          done(true)
        elseif stat and stat.type == "file" then
          check()
        else
          done(false)
        end
      end)
      if not ok then
        done(false)
      end
    end
  end
  local results = await(function(resume)
    all(tasks, vim.schedule_wrap(resume))
  end)
  local kept = {}
  for i, path in ipairs(paths) do
    if results and results[i] then
      kept[#kept + 1] = path
    else
      require("duet.log").debug("source: %s left out: it cannot be read", path)
    end
  end
  return kept
end

---A path git printed, without its final newline (a path may end in a space).
---@param text string
---@return string
local function strip_newline(text)
  return (text:gsub("\r?\n$", ""))
end

---@param text string
---@return string[]
local function split_nul(text)
  local parts = vim.split(text, "\0", { plain = true })
  if parts[#parts] == "" then
    parts[#parts] = nil
  end
  return parts
end

---The commit `ref` names, or nil and `"source: invalid ref '<ref>'"` (`missing` true), or nil
---and git's error when git failed otherwise.
---@param root string
---@param ref string
---@return string|nil hash
---@return string|nil err
---@return boolean|nil missing
---@async
local function verify(root, ref)
  local invalid = ("source: invalid ref '%s'"):format(ref)
  if ref == "" or ref:sub(1, 1) == "-" then
    return nil, invalid, true
  end
  local out, err, code = run_git(root, { "rev-parse", "--verify", "--quiet", ref .. "^{commit}" })
  if out then
    return vim.trim(out)
  elseif code == 1 then
    return nil, invalid, true
  end
  return nil, err
end

---The default branch: origin/HEAD's target, else main, else master. Only "not found" falls back
---to the next: `symbolic-ref --quiet` exiting 1 (no origin/HEAD, or not a symbolic ref), a
---candidate verify() calls missing. Any other git failure, a git that did not answer included
---(a timeout, a signal, no git), is returned as git's error.
---@param root string
---@return string|nil name
---@return string|nil err
---@return boolean|nil none true when there is no default branch: none of origin/HEAD, main, master exists
---@async
local function default_branch(root)
  local candidates = {}
  local origin, origin_err, code = run_git(root, { "symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD" })
  if origin then
    if vim.trim(origin) ~= "" then
      candidates[#candidates + 1] = vim.trim(origin)
    end
  elseif code ~= 1 then
    return nil, origin_err
  end
  vim.list_extend(candidates, { "main", "master" })
  for _, name in ipairs(candidates) do
    local hash, err, missing = verify(root, name)
    if hash then
      return name
    elseif not missing then
      return nil, err
    end
  end
  return nil, "source: no default branch (origin/HEAD, main, master)", true
end

---@param value any
---@return boolean
local function is_string_list(value)
  if type(value) ~= "table" then
    return false
  end
  for _, item in pairs(value) do
    if type(item) ~= "string" then
      return false
    end
  end
  return vim.islist(value)
end

---@param spec duet.review.Spec
---@return string|nil err
local function validate(spec)
  if type(spec) ~= "table" then
    return "source: spec must be a table"
  end
  for _, key in ipairs({ "cwd", "base", "against" }) do
    if spec[key] ~= nil and type(spec[key]) ~= "string" then
      return ("source: %s must be a string"):format(key)
    end
  end
  for _, key in ipairs({ "staged", "untracked" }) do
    if spec[key] ~= nil and type(spec[key]) ~= "boolean" then
      return ("source: %s must be a boolean"):format(key)
    end
  end
  for _, key in ipairs({ "files", "include", "exclude", "context" }) do
    if spec[key] ~= nil and not is_string_list(spec[key]) then
      return ("source: %s must be a list of strings"):format(key)
    end
  end
  if spec.include and #spec.include > 0 and spec.files and #spec.files > 0 then
    return "source: include cannot be used with files"
  end
  if spec.against and not spec.base then
    return "source: against needs base"
  end
end

---Split the base into its refs: `a`, then `b` for two refs, and whether it is `A...B`.
---@param spec duet.review.Spec
---@return { a?: string, b?: string, symmetric: boolean }|nil refs
---@return string|nil err
local function parse_refs(spec)
  local base = spec.base
  if not base then
    return { symmetric = false }
  end
  for _, sep in ipairs({ "...", ".." }) do
    local at = base:find(sep, 1, true)
    if at then
      if spec.against then
        return nil, ("source: against cannot be used with a range '%s'"):format(base)
      end
      local a, b = base:sub(1, at - 1), base:sub(at + #sep)
      return { a = a ~= "" and a or "HEAD", b = b ~= "" and b or "HEAD", symmetric = sep == "..." }
    end
  end
  return { a = base, b = spec.against, symmetric = false }
end

---The empty tree's hash (sha1 or sha256, as the repository uses).
---@param root string
---@return string|nil hash
---@return string|nil err
---@async
local function empty_tree(root)
  local out, err = run_git(root, { "hash-object", "-t", "tree", "--stdin" }, { stdin = "" })
  return out and vim.trim(out), err
end

---@param path string
---@return boolean
local function is_absolute(path)
  return path:match("^/") ~= nil or path:match("^%a:[/\\]") ~= nil
end

---`path` relative to `root`: `"."` for the root itself, nil when it is outside. A `$NAME` in it is
---literal, as in git's paths.
---@param root string
---@param path string
---@return string|nil
local function under_root(root, path)
  path = vim.fs.normalize(path, { expand_env = false })
  if path == root then
    return "."
  elseif vim.startswith(path, root .. "/") then
    return path:sub(#root + 2)
  end
end

---The real path of `path`: that of its longest existing parent with the rest appended, so a
---file that no longer exists (a deleted one) still resolves. Nil when nothing above it exists.
---@param path string absolute and normalized
---@return string|nil
---@async
local function real_path(path)
  local rest = {}
  while true do
    local real = fs("fs_realpath", path)
    if real then
      table.insert(rest, 1, real)
      return table.concat(rest, "/")
    end
    local parent = vim.fs.dirname(path)
    if not parent or parent == path then
      return nil
    end
    table.insert(rest, 1, vim.fs.basename(path))
    path = parent
  end
end

---The filter's paths with absolute ones normalized and made relative to `root` (also through
---their real path, for a symlinked directory such as macOS's /tmp); an absolute path outside it
---is an error.
---@param root string
---@param list string[]
---@return string[]|nil
---@return string|nil err
---@async
local function repo_relative(root, list)
  local out = {}
  for _, path in ipairs(list) do
    if is_absolute(path) then
      local rel = under_root(root, path)
      if not rel then
        local real = real_path(vim.fs.normalize(path, { expand_env = false }))
        rel = real and under_root(root, real)
      end
      if not rel then
        return nil, "source: path outside the repository: " .. path
      end
      path = rel
    end
    out[#out + 1] = path
  end
  return out
end

---Resolve `spec` into a source; `cb(source)` or `cb(nil, err)`, on the main loop.
---@param spec duet.review.Spec
---@param cb fun(source: duet.review.Source|nil, err: string|nil)
function M.resolve(spec, cb)
  -- The current directory now, not when the body runs on a later turn.
  local current = vim.fn.getcwd()
  ---@async
  local function body()
    local err = validate(spec)
    if err then
      return nil, err
    end
    local cwd = spec.cwd or current
    local not_repo = "source: not a git repository: " .. cwd
    if vim.fn.isdirectory(cwd) ~= 1 then
      return nil, not_repo
    end
    local top
    top, err = run_git(cwd, { "rev-parse", "--show-toplevel" })
    if not top then
      ---@cast err string -- run_git() gives why when it gives no output
      return nil, err:find("not a git repository", 1, true) and not_repo or err
    end
    local root = strip_newline(top)
    if root == "" then
      return nil, not_repo
    end

    local refs
    refs, err = parse_refs(spec)
    if not refs then
      return nil, err
    end
    if spec.staged and refs.b then
      return nil, "source: staged cannot be used with two refs"
    end
    for _, side in ipairs({ "a", "b" }) do
      if refs[side] == "default" then
        refs[side], err = default_branch(root)
        if not refs[side] then
          return nil, err
        end
      end
    end

    local filter = {}
    for _, key in ipairs({ "files", "include", "exclude" }) do
      if spec[key] then
        filter[key], err = repo_relative(root, spec[key])
        if not filter[key] then
          return nil, err
        end
      end
    end

    local self = setmetatable({
      root = root,
      symmetric = refs.symmetric,
      untracked = false,
      filter = filter,
      context = vim.list_extend({}, spec.context or {}),
    }, Source)
    local head, head_err, code = run_git(root, { "rev-parse", "--verify", "--quiet", "HEAD^{commit}" })
    if not head and code ~= 1 then
      return nil, head_err
    end
    self.head = head and vim.trim(head) or nil

    if not refs.a then
      self.mode = spec.staged and "staged" or "uncommitted"
      local old = self.head
      if not old then
        old, err = empty_tree(root)
        if not old then
          return nil, err
        end
      end
      self.old = { kind = "rev", rev = old }
    else
      local a, b
      a, err = verify(root, refs.a)
      if not a then
        return nil, err
      end
      self.base = refs.a
      if refs.b then
        b, err = verify(root, refs.b)
        if not b then
          return nil, err
        end
        self.against = refs.b
        self.mode = "range"
        self.new = { kind = "rev", rev = b }
        if refs.symmetric then
          local mb, mb_err, mb_code = run_git(root, { "merge-base", a, b })
          if not mb then
            return nil, mb_code == 1 and ("source: no merge base for '%s...%s'"):format(refs.a, refs.b) or mb_err
          end
          a = vim.trim(mb)
        end
      else
        self.mode = spec.staged and "staged" or "base"
      end
      self.old = { kind = "rev", rev = a }
    end
    if not self.new then
      self.new = spec.staged and { kind = "index" } or { kind = "worktree" }
    end
    self.untracked = spec.untracked == true and self.new.kind == "worktree"
    return self
  end
  async(body, cb)
end

---The revisions `git diff` compares.
---@return string[]
function Source:diff_revs()
  if self.new.kind == "rev" then
    return { self.old.rev, self.new.rev }
  elseif self.new.kind == "index" then
    return { "--cached", self.old.rev }
  end
  return { self.old.rev }
end

local GITLINK = "160000"
-- The mode of a side the path is not on.
local ABSENT = "000000"
-- The bytes of paths a `--numstat` by name gets at most: far below any system's command line
-- limit (ARG_MAX, 1 MiB on macOS).
local NUMSTAT_CHUNK = 64 * 1024

---Parse `git diff --raw -z`: `:<old mode> <new mode> <old id> <new id> <status>`, then the
---path, or the old and new paths of a rename or copy.
---@param out string
---@return duet.review.File[]
local function parse_raw(out)
  local files, parts, i = {}, split_nul(out), 1
  while i <= #parts do
    local old_mode, new_mode, letter = parts[i]:match("^:(%d+) (%d+) %S+ %S+ (%a)")
    local file
    if letter == "R" or letter == "C" then
      local old, new = parts[i + 1], parts[i + 2]
      if letter == "R" then
        file = { path = new, old_path = old, status = "R", added = 0, removed = 0 }
      else
        file = { path = new, status = "A", added = 0, removed = 0 }
      end
      i = i + 3
    else
      local status = (letter == "A" or letter == "D") and letter or "M"
      -- Unmerged and absent on the old side (e.g. deleted there, changed on the other branch).
      if letter == "U" and old_mode == ABSENT then
        status = "A"
      end
      file = { path = parts[i + 1], status = status, added = 0, removed = 0 }
      file.unmerged = letter == "U" or nil
      i = i + 2
    end
    file.submodule = (old_mode == GITLINK or new_mode == GITLINK) or nil
    files[#files + 1] = file
  end
  return files
end

---Parse `git diff --numstat -z` into counts by new path.
---@param out string
---@return table<string, { added: integer, removed: integer, binary: boolean }>
local function parse_numstat(out)
  local counts, parts, i = {}, split_nul(out), 1
  while i <= #parts do
    local added, removed, path = parts[i]:match("^(%S+)\t(%S+)\t(.*)$")
    i = i + 1
    if added and path == "" then
      path = parts[i + 1]
      i = i + 2
    end
    if added and path then
      local binary = added == "-"
      counts[path] = {
        added = tonumber(added) or 0,
        removed = tonumber(removed) or 0,
        binary = binary,
      }
    end
  end
  return counts
end

---@param path string
---@return string
local function clean(path)
  path = path:gsub("^%./", "")
  return (path:gsub("/+$", ""))
end

---@param path string
---@param prefix string
---@return boolean
local function under(path, prefix)
  prefix = clean(prefix)
  if prefix == "" or prefix == "." then
    return true
  end
  return path == prefix or path:sub(1, #prefix + 1) == prefix .. "/"
end

---@param filter { files?: string[], include?: string[], exclude?: string[] }
---@param path string
---@return boolean
local function wanted(filter, path)
  if filter.files and #filter.files > 0 then
    local found = false
    for _, pattern in ipairs(filter.files) do
      pattern = clean(pattern)
      -- "." (or "./", or the root as an absolute path) is the whole repository.
      if pattern == "" or pattern == "." or path == pattern or vim.endswith(path, "/" .. pattern) then
        found = true
        break
      end
    end
    if not found then
      return false
    end
  end
  if filter.include and #filter.include > 0 then
    local found = false
    for _, prefix in ipairs(filter.include) do
      if under(path, prefix) then
        found = true
        break
      end
    end
    if not found then
      return false
    end
  end
  for _, prefix in ipairs(filter.exclude or {}) do
    if under(path, prefix) then
      return false
    end
  end
  return true
end

---A copy of the index with the untracked `paths` added as intent-to-add, so a diff against it
---lists them as added files. The real index is not touched.
---@param root string
---@param paths string[]
---@return string|nil index path of the temporary index
---@return string|nil err
---@async
local function untracked_index(root, paths)
  local real, err = run_git(root, { "rev-parse", "--git-path", "index" })
  if not real then
    return nil, err
  end
  real = strip_newline(real)
  if not (real:match("^/") or real:match("^%a:[/\\]")) then
    real = vim.fs.joinpath(root, real)
  end
  local tmp = vim.fn.tempname()
  local stat = fs("fs_stat", real)
  if stat then
    local ok
    ok, err = fs("fs_copyfile", real, tmp, 0)
    if not ok then
      return nil, ("source: copy the index: %s"):format(err)
    end
    -- The copy keeps the index's time: git takes an entry written in the same second as the
    -- index for racily clean and compares its contents (a file changed then, to the same
    -- size, would look unchanged against a copy written later).
    -- Whole seconds: a float of the nanoseconds may round up to the next second.
    ok, err = fs("fs_utime", tmp, stat.atime.sec, stat.mtime.sec)
    if not ok then
      fs("fs_unlink", tmp)
      return nil, ("source: copy the index: %s"):format(err)
    end
  end
  local stdin = table.concat(paths, "\0") .. "\0"
  local added
  added, err = run_git(
    root,
    { "add", "--intent-to-add", "--pathspec-from-file=-", "--pathspec-file-nul" },
    { stdin = stdin, index = tmp }
  )
  if not added then
    fs("fs_unlink", tmp)
    -- A git that was killed (its deadline, the editor's exit) leaves the lock of its write.
    fs("fs_unlink", tmp .. ".lock")
    return nil, err
  end
  return tmp
end

---A git run that does not fail the others run with it: its stdout, or its error.
---@class duet.review.GitRun
---@field out? string
---@field err? string
---@field code? integer git's exit code with `err`; nil when git did not answer (see git())

---After a `--numstat` of the worktree failed with an exit code of git's while `--raw` listed
---`files` (one that got no answer is not this case: Source:files() returns its error at once).
---A tracked file git cannot hash there (a FIFO, a socket, a device, a file the user cannot read) fails `--numstat`,
---which `--raw` lists without hashing it (#622). The `--numstat` of the other files, by name
---(both sides of a rename), so the file left out keeps +0 -0; nil when no file is left out (the
---failure was another one). git's error text is not read: it differs between versions and
---locales.
---@param root string
---@param files duet.review.File[] as `--raw` lists them
---@param numstat async fun(paths: string[]): duet.review.GitRun the diff of `paths` (not empty)
---@return duet.review.GitRun|nil
---@async
local function numstat_hashable(root, files, numstat)
  local worktree = {}
  for _, file in ipairs(files) do
    -- A deleted file is not in the worktree, a submodule is a directory git does not hash.
    if file.status ~= "D" and not file.submodule then
      worktree[#worktree + 1] = file.path
    end
  end
  local hashable = {}
  for _, path in ipairs(readable(root, worktree)) do
    hashable[path] = true
  end
  local left_out = {}
  for _, path in ipairs(worktree) do
    if not hashable[path] then
      left_out[path] = true
    end
  end
  if next(left_out) == nil then
    return nil
  end
  -- The paths in chunks of at most NUMSTAT_CHUNK bytes, so no command line is too long; a
  -- rename's two paths in one chunk, so git pairs them. No chunk is empty: no path would be the
  -- whole diff again.
  local chunks, chunk, size = {}, {}, 0
  for _, file in ipairs(files) do
    if not left_out[file.path] then
      local bytes = #file.path + 1 + (file.old_path and #file.old_path + 1 or 0)
      if #chunk > 0 and size + bytes > NUMSTAT_CHUNK then
        chunks[#chunks + 1], chunk, size = chunk, {}, 0
      end
      chunk[#chunk + 1] = file.path
      if file.old_path then
        chunk[#chunk + 1] = file.old_path
      end
      size = size + bytes
    end
  end
  if #chunk > 0 then
    chunks[#chunks + 1] = chunk
  end
  local out = {}
  for _, paths in ipairs(chunks) do
    local run = numstat(paths)
    if not run.out then
      return run
    end
    out[#out + 1] = run.out
  end
  return { out = table.concat(out) }
end

---The changed files, sorted by path; `cb(files)` or `cb(nil, err)`, on the main loop.
---@param cb fun(files: duet.review.File[]|nil, err: string|nil)
function Source:files(cb)
  ---@async
  local function body()
    local index, untracked = nil, {}
    if self.untracked then
      local out, err = run_git(self.root, { "ls-files", "--others", "--exclude-standard", "-z" })
      if not out then
        return nil, err
      end
      -- A nested repository is listed as its directory, `dir/`: left out, like a submodule's
      -- contents.
      -- A file the user cannot read is left out too (see readable()).
      local paths = readable(
        self.root,
        vim.tbl_filter(function(path)
          return not vim.endswith(path, "/")
        end, split_nul(out))
      )
      for _, path in ipairs(paths) do
        untracked[path] = true
      end
      if #paths > 0 then
        index, err = untracked_index(self.root, paths)
        if not index then
          return nil, err
        end
      end
    end

    local diff = { "diff", "--no-color", "--no-ext-diff", "--no-textconv", "-M", "-z" }
    ---A diff of `format`, of `paths` only when given; its done gets `{ out?, err? }`, never an
    ---error, so one diff's failure does not end the other.
    ---@param format string
    ---@param paths? string[]
    ---@return fun(done: fun(run: duet.review.GitRun))
    local function task(format, paths)
      local args = vim.list_extend(vim.list_extend(vim.list_extend({}, diff), { format }), self:diff_revs())
      args[#args + 1] = "--"
      vim.list_extend(args, paths or {})
      return function(done)
        git(self.root, args, { index = index }, function(out, err, code)
          done({ out = out, err = err, code = code })
        end)
      end
    end
    ---@param tasks fun(done: fun(run: duet.review.GitRun))[]
    ---@return duet.review.GitRun[]
    ---@async
    local function run(tasks)
      return await(function(resume)
        all(tasks, resume)
      end)
    end
    local results = run({ task("--raw"), task("--numstat") })
    local raw, numstat = results[1], results[2]
    -- Only a --numstat that git ended with an exit code may be an unhashable file; one that got
    -- no answer would only get none again, chunk by chunk.
    if raw.out and not numstat.out and numstat.code and self.new.kind == "worktree" then
      numstat = numstat_hashable(
        self.root,
        parse_raw(raw.out),
        ---@async
        function(paths)
          return run({ task("--numstat", paths) })[1]
        end
      ) or numstat
    end
    if index then
      fs("fs_unlink", index)
    end
    if not raw.out then
      return nil, raw.err
    end
    if not numstat.out then
      return nil, numstat.err
    end

    local counts = parse_numstat(numstat.out)
    local files = {}
    for _, file in ipairs(parse_raw(raw.out)) do
      if wanted(self.filter, file.path) or (file.old_path and wanted(self.filter, file.old_path)) then
        local count = counts[file.path]
        if count then
          file.added, file.removed = count.added, count.removed
          file.binary = count.binary or nil
        end
        file.untracked = untracked[file.path] or nil
        files[#files + 1] = file
      end
    end
    table.sort(files, function(x, y)
      return x.path < y.path
    end)
    -- The context files after the changes, in the order given, each once and not one of them.
    local listed = {}
    for _, file in ipairs(files) do
      listed[file.path] = true
    end
    for _, path in ipairs(self.context or {}) do
      if not listed[path] then
        listed[path] = true
        files[#files + 1] = { path = path, status = "M", added = 0, removed = 0, context = true }
      end
    end
    return files
  end
  async(body, cb)
end

---Lines of `content`; `{}` for a binary one. Each side decides on its own content, so the
---result does not depend on which side was read first.
---@param content string
---@return string[]
local function to_lines(content)
  if content:sub(1, BINARY_PROBE):find("\0", 1, true) then
    return {}
  end
  return require("duet.buf").lines(content)
end

---@param root string
---@param object string e.g. "<rev>:<path>" or ":0:<path>" (stage 0 of the index)
---@param filters? boolean in worktree form (eol conversion, smudge filters), as checked out
---@return string|nil content
---@return string|nil err
---@async
local function blob(root, object, filters)
  return run_git(root, { "cat-file", filters and "--filters" or "blob", object })
end

---A worktree file as git stores it: a symlink's target, else the file's bytes. Anything but a
---regular file or a symlink fails at once, "not a regular file": the open of a FIFO would never
---return (and keep the editor from quitting), a device such as /dev/zero never ends (#619).
---@param path string
---@return string|nil content
---@return string|nil err
---@async
local function read_worktree(path)
  local stat, err = fs("fs_lstat", path)
  if not stat then
    return nil, err
  end
  if stat.type == "link" then
    return fs("fs_readlink", path)
  end
  if stat.type ~= "file" then
    return nil, "not a regular file"
  end
  -- The path may have changed since the lstat: open without blocking (a FIFO's open waits for a
  -- writer) and check what was opened.
  local flags = vim.uv.constants.O_RDONLY + (vim.uv.constants.O_NONBLOCK or 0)
  local fd
  fd, err = fs("fs_open", path, flags, 438)
  if not fd then
    return nil, err
  end
  local opened
  opened, err = fs("fs_fstat", fd)
  if not opened or opened.type ~= "file" then
    fs("fs_close", fd)
    return nil, err or "not a regular file"
  end
  stat = opened
  -- A read may return less than asked: read until EOF (an empty chunk).
  local chunks, offset = {}, 0
  while true do
    local chunk
    chunk, err = fs("fs_read", fd, math.max(stat.size - offset, READ_CHUNK), offset)
    if not chunk or chunk == "" then
      break
    end
    chunks[#chunks + 1] = chunk
    offset = offset + #chunk
  end
  fs("fs_close", fd)
  if err then
    return nil, err
  end
  return table.concat(chunks)
end

---List the unchanged files `paths` (repo-relative) after the changes from now on, as context
---files (duet.review.File's `context`), in the order given; a path among the changes is not
---listed again.
---@param paths string[]
function Source:set_context(paths)
  self.context = vim.list_extend({}, paths)
end

---Whether `path` can name a file of the repository: relative, without a `..` segment or a
---newline, and with no `.git` segment (in any case: a case-insensitive file system has one).
---@param path string
---@return boolean
local function plain_path(path)
  if path == "" or is_absolute(path) or path:find("\n", 1, true) then
    return false
  end
  for segment in vim.gsplit(path, "/", { plain = true }) do
    if segment == ".." or segment:lower() == ".git" then
      return false
    end
  end
  return true
end

---Of the repo-relative `paths`, those that are a file in the worktree at `root` the user can
---read (a regular file or a symlink, see readable()), under a directory that is in the
---repository (not through a symlinked directory that leads out of it or into its `.git`).
---@param root string
---@param paths string[]
---@return string[] in the order given
---@async
local function worktree_files(root, paths)
  local root_real = real_path(root)
  local found = {}
  for _, path in ipairs(paths) do
    local full = vim.fs.joinpath(root, path)
    local stat = fs("fs_lstat", full)
    if stat and (stat.type == "file" or stat.type == "link") then
      local parent = root_real and real_path(vim.fs.dirname(full))
      -- The root, or under it and not in its .git (a symlinked directory may lead there).
      local inside = parent
        and (
          parent == root_real or (vim.startswith(parent, root_real .. "/") and plain_path(parent:sub(#root_real + 2)))
        )
      if inside then
        found[#found + 1] = path
      end
    end
  end
  return readable(root, found)
end

---Of the repo-relative `paths` (files the review does not list), those the new side has as a
---file (in the worktree, one the user can read, a regular file or a symlink, not through a
---symlinked directory leading out of the repository; at a ref or in the index, a blob), as
---context files (duet.review.File's `context`), in the order given; `cb(files)` or `cb(nil, err)`.
---@param paths string[]
---@param cb fun(files: duet.review.File[]|nil, err: string|nil)
function Source:context_files(paths, cb)
  ---@async
  local function body()
    local wanted_paths = vim.tbl_filter(plain_path, paths)
    local there = {}
    if #wanted_paths == 0 then
      return {}
    end
    if self.new.kind == "worktree" then
      for _, path in ipairs(worktree_files(self.root, wanted_paths)) do
        there[path] = true
      end
    else
      local prefix = self.new.kind == "index" and ":0:" or (self.new.rev .. ":")
      local input = {}
      for i, path in ipairs(wanted_paths) do
        input[i] = prefix .. path .. "\n"
      end
      local out, err = run_git(
        self.root,
        { "cat-file", "--batch-check=%(objecttype)" },
        { stdin = table.concat(input) }
      )
      if not out then
        return nil, err
      end
      -- One line per object asked for, in order: its type, or "<object> missing".
      local lines = vim.split(out, "\n", { plain = true })
      for i, path in ipairs(wanted_paths) do
        there[path] = lines[i] == "blob"
      end
    end
    local files, seen = {}, {}
    for _, path in ipairs(wanted_paths) do
      if there[path] and not seen[path] then
        seen[path] = true
        files[#files + 1] = { path = path, status = "M", added = 0, removed = 0, context = true }
      end
    end
    return files
  end
  async(body, cb)
end

---The file's lines on the old side; `{}` for an added, binary, submodule or context file. Against the
---worktree, they are in worktree form (as checked out), so line endings match the new side.
---@param file duet.review.File
---@param cb fun(lines: string[]|nil, err: string|nil)
function Source:old_lines(file, cb)
  ---@async
  local function body()
    if file.status == "A" or file.binary or file.submodule or file.context then
      return {}
    end
    local object = self.old.rev .. ":" .. (file.old_path or file.path)
    local content, err = blob(self.root, object, self.new.kind == "worktree")
    if not content then
      return nil, err
    end
    return to_lines(content)
  end
  async(body, cb)
end

---The file's lines on the new side; `{}` for a deleted, binary or submodule file, and for an
---unmerged one read from the index.
---@param file duet.review.File
---@param cb fun(lines: string[]|nil, err: string|nil)
function Source:new_lines(file, cb)
  ---@async
  local function body()
    if file.status == "D" or file.binary or file.submodule then
      return {}
    end
    if file.unmerged and self.new.kind == "index" then
      return {}
    end
    local content, err
    if self.new.kind == "rev" then
      content, err = blob(self.root, self.new.rev .. ":" .. file.path)
    elseif self.new.kind == "index" then
      content, err = blob(self.root, ":0:" .. file.path)
    else
      content, err = read_worktree(vim.fs.joinpath(self.root, file.path))
      if not content then
        err = ("source: read %s: %s"):format(file.path, err)
      end
    end
    if not content then
      return nil, err
    end
    return to_lines(content)
  end
  async(body, cb)
end

---What a review is of, for the key of its annotation store: the mode, the refs and the
---filter. The refs are as given, so a review of `main...HEAD` keeps its annotations as HEAD
---moves on, except in a range between two commits (`A B`, `A..B`): its lines mean something
---only in those commits, so it is keyed by the commits the refs resolved to, and a review of
---`HEAD~1 HEAD` after another commit does not show the last one's annotations. Saved
---annotations are found by it: keep it byte-identical.
---@return string
function Source:scope()
  local filter = self.filter or {}
  local base, against = self.base or "", self.against or ""
  if self.mode == "range" and not self.symmetric then
    base, against = self.old.rev, self.new.rev
  end
  return table.concat({
    "diff",
    self.mode,
    base,
    against,
    self.symmetric and "..." or "..",
    self.untracked and "untracked" or "",
    table.concat(filter.files or {}, "\31"),
    table.concat(filter.include or {}, "\31"),
    table.concat(filter.exclude or {}, "\31"),
  }, "\n")
end

---The label of a side's buffers: a short hash, `index` or `worktree`.
---@param side duet.review.Side
---@return string
local function side_label(side)
  if side.kind == "rev" then
    return side.rev:sub(1, 7)
  end
  return side.kind
end

---The labels of the old and the new side's buffers: a short hash, `index` or `worktree`.
---@return string old
---@return string new
function Source:labels()
  return side_label(self.old), side_label(self.new)
end

---The file's own path, to show its own buffer on the new side: when `review.worktree_buffer`
---is on, the new side is the worktree and the file is a regular one there the user can read (not
---a context file). Nil otherwise: a file the user cannot read fails its read, naming why, rather
---than showing an empty buffer (#622).
---@param file duet.review.File
---@return string|nil
function Source:real_path(file)
  if not self:own_buffer() then
    return nil
  end
  if file.status == "D" or file.binary or file.submodule or file.context then
    return nil
  end
  local path = vim.fs.joinpath(self.root, file.path)
  local stat = vim.uv.fs_lstat(path)
  return stat and stat.type == "file" and vim.uv.fs_access(path, "R") == true and path or nil
end

---Whether the review may show a file's own buffer: `review.worktree_buffer` is on and the new
---side is the worktree (else real_path() gives nil for every file).
---@return boolean
function Source:own_buffer()
  return require("duet.config").get().review.worktree_buffer == true and self.new.kind == "worktree"
end

---@param n integer
---@param truncated? true
---@return string
local function count_label(n, truncated)
  return ("%d%s commit%s"):format(n, truncated and "+" or "", n == 1 and "" or "s")
end

---A label for the review and the commits in range; `cb(description)` or `cb(nil, err)`.
---@param cb fun(description: duet.review.Description|nil, err: string|nil)
function Source:describe(cb)
  ---@async
  local function body()
    local range, label
    if self.mode == "uncommitted" then
      return { label = "uncommitted changes", commits = {} }
    elseif self.mode == "staged" and not self.base then
      return { label = "staged changes", commits = {} }
    elseif self.mode == "range" then
      label = self.base .. (self.symmetric and "..." or "..") .. self.against
      range = self.old.rev .. ".." .. self.new.rev
    else
      label = ("%s vs %s"):format(self.base, self.mode == "staged" and "index" or "worktree")
      range = self.head and (self.old.rev .. ".." .. self.head)
    end

    local commits, truncated = {}, nil
    if range then
      local args = { "log", "--no-color", "--no-show-signature", "-z", "--format=%h%x1f%s" }
      vim.list_extend(args, { "-n", tostring(MAX_COMMITS + 1), range })
      local out, err = run_git(self.root, args)
      if not out then
        return nil, err
      end
      for _, entry in ipairs(split_nul(out)) do
        local hash, subject = entry:match("^([^\31]*)\31(.*)$")
        if hash then
          commits[#commits + 1] = { hash = vim.trim(hash), subject = subject }
        end
      end
      if #commits > MAX_COMMITS then
        commits[#commits] = nil
        truncated = true
      end
    end
    return {
      label = ("%s (%s)"):format(label, count_label(#commits, truncated)),
      commits = commits,
      truncated = truncated,
    }
  end
  async(body, cb)
end

---@class duet.review.RepoState
---@field root string repository root
---@field branch? string the current branch, nil when HEAD is detached
---@field default? string the default branch (see `"default"`), nil when there is none
---@field dirty boolean tracked files have changes, staged or not (untracked files count only when asked)
---@field has_parent boolean HEAD has a parent commit
---@field at_default boolean HEAD is the default branch's commit (e.g. detached there)

---The state of the repository at `cwd` that the smart default of |:Duet-review| reads (see
---duet.review.args.smart_default()); `cb(state)` or `cb(nil, err)`, on the main loop. `err` is
---git's on any git failure, a git that did not answer included; only "not found" is not one: no
---default branch (`default` nil), a detached HEAD, an unborn HEAD.
---@param cwd string
---@param opts? { untracked?: boolean, files?: string[], include?: string[], exclude?: string[] } untracked
---files count as changes (a review with `--untracked`); only the changes the filters keep count
---@param cb fun(state: duet.review.RepoState|nil, err: string|nil)
function M.repo_state(cwd, opts, cb)
  opts = opts or {}
  ---@async
  local function body()
    local not_repo = "source: not a git repository: " .. cwd
    if vim.fn.isdirectory(cwd) ~= 1 then
      return nil, not_repo
    end
    local top, err = run_git(cwd, { "rev-parse", "--show-toplevel" })
    if not top then
      ---@cast err string -- run_git() gives why when it gives no output
      return nil, err:find("not a git repository", 1, true) and not_repo or err
    end
    local root = strip_newline(top)
    if root == "" then
      return nil, not_repo
    end
    local branch, branch_err, code = run_git(root, { "symbolic-ref", "--quiet", "--short", "HEAD" })
    if not branch and code ~= 1 then
      return nil, branch_err
    end
    local filter = {}
    for _, key in ipairs({ "files", "include", "exclude" }) do
      if opts[key] then
        filter[key], err = repo_relative(root, opts[key])
        if not filter[key] then
          return nil, err
        end
      end
    end
    local status, status_err = run_git(root, {
      "status",
      "--porcelain",
      "-z",
      -- Each untracked file, as Source:files() lists them, not their directories.
      opts.untracked and "--untracked-files=all" or "--untracked-files=no",
    })
    if not status then
      return nil, status_err
    end
    -- Each entry is `XY <path>`; a rename or copy (in X or Y) is followed by its old path. A
    -- nested repository is listed as its directory, `dir/`, and an untracked file the user
    -- cannot read is left out, as Source:files() does.
    local dirty = false
    local untracked = {}
    local entries = split_nul(status)
    local i = 1
    while i <= #entries and not dirty do
      local entry = entries[i]
      local xy = entry:sub(1, 2)
      local renamed = xy:find("[RC]") ~= nil
      local path = entry:sub(4)
      if xy == "??" then
        if not vim.endswith(path, "/") and wanted(filter, path) then
          untracked[#untracked + 1] = path
        end
      else
        dirty = (not vim.endswith(path, "/") and wanted(filter, path))
          or (renamed and entries[i + 1] ~= nil and wanted(filter, entries[i + 1]))
      end
      i = i + (renamed and 2 or 1)
    end
    dirty = dirty or #readable(root, untracked) > 0
    local parent, parent_err, parent_code = run_git(root, { "rev-parse", "--verify", "--quiet", "HEAD~1^{commit}" })
    if not parent and parent_code ~= 1 then
      -- An unborn HEAD has no parent either; any other failure is git's.
      local head, _, head_code = run_git(root, { "rev-parse", "--verify", "--quiet", "HEAD^{commit}" })
      if head or head_code ~= 1 then
        return nil, parent_err
      end
    end
    -- No default branch (none of origin/HEAD, main, master exists) is not an error here: the
    -- smart default does without. A git failure while looking for it is.
    local default, default_err, none = default_branch(root)
    if not default and not none then
      return nil, default_err
    end
    local at_default = false
    if default then
      -- An unborn HEAD (exit 1) is not at the default branch; any other failure is git's.
      local head, head_err, head_code = run_git(root, { "rev-parse", "--verify", "--quiet", "HEAD^{commit}" })
      if not head and head_code ~= 1 then
        return nil, head_err
      end
      local tip, tip_err, missing = verify(root, default)
      if not tip and not missing then
        return nil, tip_err
      end
      at_default = head ~= nil and tip ~= nil and vim.trim(head) == tip
    end
    return {
      root = root,
      branch = branch and vim.trim(branch) ~= "" and vim.trim(branch) or nil,
      default = default,
      dirty = dirty,
      has_parent = parent ~= nil,
      at_default = at_default,
    }
  end
  async(body, cb)
end

---Wait for an asynchronous call (tests only): `start(cb)` is called with a callback, and the
---values it gets are returned, or nil and `"source: timed out after N ms"`.
---@param start fun(cb: fun(...))
---@param timeout_ms? integer default 10000
---@return any first the first value, or nil on a timeout
---@return any ... the others, or the error on a timeout
function M.wait(start, timeout_ms)
  timeout_ms = timeout_ms or 10000
  local result
  start(function(...)
    result = vim.F.pack_len(...)
  end)
  if not vim.wait(timeout_ms, function()
    return result ~= nil
  end, 10) then
    return nil, ("source: timed out after %d ms"):format(timeout_ms)
  end
  return vim.F.unpack_len(result)
end

return M
