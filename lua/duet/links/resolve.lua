---@brief Resolving a link's path to a file: against a root, then the git root that
--- contains it. Part of |duet-links|.

local M = {}

-- Resolving ------------------------------------------------------------------

---Find the file a link refers to: absolute paths and `~` as they are, relative ones
---against `cwd`, then the git root that contains `cwd`. Directories count.
---@param path string
---@param cwd? string default: the current working directory
---@return string|nil abs normalized absolute path
---@return string|nil err
function M.resolve(path, cwd)
  return M.resolver(cwd)(path)
end

---A resolve() for many paths from one `cwd`: the git root is looked up once, when the
---first path needs it, unless it is given.
---@param cwd? string default: the current working directory
---@param git_root? string|false|fun(): string|false the git root that contains `cwd`, false
---for none, or a function that gives it, called when the first path needs it
---@return fun(path: string): string|nil, string|nil
function M.resolver(cwd, git_root)
  local base, root
  return function(path)
    local expanded = path
    if path == "~" or vim.startswith(path, "~/") then
      expanded = vim.fs.normalize(path, { expand_env = false })
    end
    local candidates = {}
    if vim.startswith(expanded, "/") then
      candidates[1] = expanded
    else
      if not base then
        base = vim.fs.normalize(vim.fs.abspath(cwd or vim.uv.cwd() or "."), { expand_env = false })
        if git_root == nil then
          root = require("duet.util").git_root(base) or false
        elseif type(git_root) == "function" then
          root = git_root()
        else
          root = git_root
        end
      end
      candidates[1] = vim.fs.joinpath(base, expanded)
      if root and root ~= base then
        candidates[2] = vim.fs.joinpath(root, expanded)
      end
    end
    for _, candidate in ipairs(candidates) do
      if vim.uv.fs_stat(candidate) then
        return vim.fs.normalize(candidate, { expand_env = false }), nil
      end
    end
    return nil, ("links: no such file '%s'"):format(path)
  end
end

return M
