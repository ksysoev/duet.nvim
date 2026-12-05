---@brief duet's version, read from where it is installed.
--- A LuaRocks install copies duet's directories (bridge/, plugin/, doc/) into
--- `<tree>/lib/luarocks/rocks-5.1/duet.nvim/<ver>-<rev>/`, so the path of the bridge gives the
--- version; any other install (a git checkout) is "dev". rocks.nvim reaches that directory through
--- a symlink (`site/pack/luarocks/opt/duet.nvim`, loaded with :packadd), so M.get() resolves the
--- path first. Requires no duet module when it loads: the bridge processes load it too.

local M = {}

---The version in a rock's install path: the `<ver>` of a `rocks-<lua>/duet.nvim/<ver>-<rev>`
---part of `path` (`<rev>` digits; `0.2.0-rc.1-1` gives `0.2.0-rc.1`), nil when it has none.
---Backslashes count as `/`. Pure.
---@param path string|nil
---@return string|nil
function M.parse(path)
  if type(path) ~= "string" then
    return nil
  end
  local parts = vim.split((path:gsub("\\", "/")), "/", { plain = true, trimempty = true })
  for i = 1, #parts - 2 do
    if parts[i]:match("^rocks%-") and parts[i + 1] == "duet.nvim" then
      local version = parts[i + 2]:match("^(.+)%-%d+$")
      if version then
        return version
      end
    end
  end
  return nil
end

---duet's version: the one in the install path of `path` (resolved, so a symlink to the rock's
---directory counts; as given when it cannot be resolved), else "dev". `path` defaults to the
---directory of the bridge the editor uses (duet.launch.bridge_dir()).
---@param path? string
---@return string
function M.get(path)
  if path == nil then
    path = require("duet.launch").bridge_dir()
  end
  if path == nil then
    return "dev"
  end
  return M.parse(vim.uv.fs_realpath(path) or path) or "dev"
end

return M
