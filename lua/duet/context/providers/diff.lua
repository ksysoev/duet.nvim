---@brief Context provider `{diff}`: the changes of the current file since HEAD, as `git diff
--- HEAD` shows them, in a fenced `diff` block. It reads the file on disk: changes not yet
--- written are not in it. It waits for git, `M.TIMEOUT_MS` at most (providers run while
--- the command runs); a git that is slow, missing or fails leaves it empty, with the reason.

local M = {}

-- How long {diff} waits for git, in milliseconds.
M.TIMEOUT_MS = 1000

---Stop git and every process it started, before git's output has closed: git runs in a
---process group of its own (`detach`), so a child of git (an fsmonitor hook, a filter) that
---holds its output goes with it. That holds even once git has exited (vim.system closes its
---handle then): the group's id can't be another process's while a member is alive, and with
---none left the signal reaches nothing. Where the group can't be signalled, git alone is
---killed, while its handle is open (its pid may be another's after that).
---@param proc vim.SystemObj
local function kill(proc)
  if not proc.pid or vim.uv.kill(-proc.pid, "sigkill") == 0 or proc:is_closing() then
    return
  end
  pcall(proc.kill, proc, "sigkill")
end

---`git diff HEAD` of `path`, run in its directory. The plumbing command gives the same
---patch, and fails outside a repository, where `git diff` would compare two files instead
---(`--no-index`). It ignores the user's diff settings (colors, external diff tools). The
---path is literal: `[`, `*` or `?` in it match no other file.
---
---It waits once, `M.TIMEOUT_MS` at most, for git's exit and its output closed, then stops git
---and its children: not SystemObj:wait(), which waits a second time for output that a child of
---git still holds. An exit after that is ignored.
---@param path string absolute
---@return string|nil diff
---@return string|nil why there is none
local function git_diff(path)
  local cmd = { "git", "-C", vim.fs.dirname(path), "--literal-pathspecs", "diff-index", "-p", "HEAD", "--", path }
  local result ---@type vim.SystemCompleted|nil
  local opts = { text = true, env = { GIT_OPTIONAL_LOCKS = "0" }, detach = true }
  local ok, process = pcall(vim.system, cmd, opts, function(res)
    result = res
  end)
  if not ok then
    return nil, "git is not available"
  end
  -- Fast events only (git's exit among them), as SystemObj:wait() does. vim.wait() fails where
  -- waiting is not allowed (a fast callback).
  local waited, err = pcall(vim.wait, M.TIMEOUT_MS, function()
    return result ~= nil
  end, nil, true)
  if not result then
    kill(process)
    if not waited then
      return nil, require("duet.util").error_line("git diff cannot wait", err)
    end
    return nil, ("git diff took longer than %d ms"):format(M.TIMEOUT_MS)
  end
  if result.code ~= 0 then
    local first = vim.split(vim.trim(result.stderr or ""), "\n", { plain = true })[1]
    return nil, "git diff failed" .. (first ~= "" and ": " .. first or (" (exit %d)"):format(result.code))
  end
  return result.stdout or ""
end

---`{diff}`: the current file's `git diff HEAD`, staged and unstaged changes alike.
---@param ctx duet.Context
---@return duet.ContextResult|nil
---@return string|nil why it is empty
function M.diff(ctx)
  local context = require("duet.context")
  local path = context.buf_path(ctx.buf)
  if not path then
    return nil
  end
  local diff, why = git_diff(path)
  if not diff then
    return nil, why
  end
  local rel = context.relpath(ctx, path)
  diff = (diff:gsub("\n+$", ""))
  if diff == "" then
    return nil, ("no changes to %s since HEAD"):format(rel)
  end
  local fence = require("duet.context.providers.selection").fence(diff)
  return {
    text = table.concat({ fence .. "diff", diff, fence }, "\n"),
    block = true,
    data = { path = rel, diff = diff },
  }
end

return M
