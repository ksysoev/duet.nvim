---@brief Context provider `{diff}`: the changes of the current file since HEAD, as `git diff
--- HEAD` shows them, in a fenced `diff` block. It reads the file on disk: changes not yet
--- written are not in it. It waits for git, `M.TIMEOUT_MS` at most (providers run while
--- the command runs); a git that is slow, missing or fails leaves it empty, with the reason.

local M = {}

-- How long {diff} waits for git, in milliseconds.
M.TIMEOUT_MS = 1000

---`git diff HEAD` of `path`, run in its directory. The plumbing command gives the same
---patch, and fails outside a repository, where `git diff` would compare two files instead
---(`--no-index`). It ignores the user's diff settings (colors, external diff tools). The
---path is literal: `[`, `*` or `?` in it match no other file.
---@param path string absolute
---@return string|nil diff
---@return string|nil why there is none
local function git_diff(path)
  local cmd = { "git", "-C", vim.fs.dirname(path), "--literal-pathspecs", "diff-index", "-p", "HEAD", "--", path }
  local ok, process = pcall(vim.system, cmd, { text = true, env = { GIT_OPTIONAL_LOCKS = "0" } })
  if not ok then
    return nil, "git is not available"
  end
  local result = process:wait(M.TIMEOUT_MS) -- convention-ok: sync-wait: {diff} waits for git, 1 s at most
  -- nil: git was killed, and has not closed its output yet.
  if not result or result.code == 124 then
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
