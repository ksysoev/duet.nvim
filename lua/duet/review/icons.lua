---@brief File-type icons of the review's file panel (#598), from an icon plugin found at runtime:
--- mini.icons once set up (`_G.MiniIcons`), else nvim-web-devicons (`pcall(require, …)`). duet
--- depends on neither: with none, or with `review.icons = false`, there are no icons. The provider
--- is looked up each time the panel's rows are built, so one loaded later is found then.

local M = {}

---@alias duet.review.IconOf fun(path: string): string|nil, string|nil the icon of a path and its highlight group

---@class duet.review.IconProvider
---@field name string the plugin's name, as the health report says it
---@field icon duet.review.IconOf

---mini.icons, once set up.
---@return duet.review.IconProvider|nil
local function mini_icons()
  -- mini.icons' setup() sets this global: the one sign that it is set up.
  -- selene: allow(global_usage)
  local mini = rawget(_G, "MiniIcons")
  if type(mini) ~= "table" or type(mini.get) ~= "function" then
    return nil
  end
  return {
    name = "mini.icons",
    icon = function(path)
      local icon, hl = mini.get("file", path)
      return icon, hl
    end,
  }
end

---nvim-web-devicons, when it can be required.
---@return duet.review.IconProvider|nil
local function web_devicons()
  local ok, devicons = pcall(require, "nvim-web-devicons")
  if not ok or type(devicons) ~= "table" or type(devicons.get_icon) ~= "function" then
    return nil
  end
  return {
    name = "nvim-web-devicons",
    icon = function(path)
      local name = vim.fs.basename(path)
      return devicons.get_icon(name, vim.fn.fnamemodify(name, ":e"), { default = true })
    end,
  }
end

---The icon provider found now, in the order mini.icons, nvim-web-devicons; nil when there is none.
---@return duet.review.IconProvider|nil
function M.provider()
  return mini_icons() or web_devicons()
end

---The icon of each path as the panel draws it, or nil without icons (`review.icons` off, or no
---provider). The function it gives never throws: a provider that fails, or gives no icon, gives
---nil for that path (logged once per lookup).
---@return duet.review.IconOf|nil
function M.lookup()
  if require("duet.config").get().review.icons == false then
    return nil
  end
  local provider = M.provider()
  if not provider then
    return nil
  end
  local logged = false
  return function(path)
    local ok, icon, hl = pcall(provider.icon, path)
    if not ok or type(icon) ~= "string" or icon == "" then
      if not logged then
        logged = true
        require("duet.log").debug(
          "review icons: %s gave no icon for %s: %s",
          provider.name,
          path,
          ok and vim.inspect(icon) or require("duet.util").error_message(icon)
        )
      end
      return nil
    end
    return icon, type(hl) == "string" and hl ~= "" and hl or nil
  end
end

---The `review` section of :checkhealth duet: the icon provider of the file panel.
function M.health()
  if require("duet.config").get().review.icons == false then
    vim.health.info("file panel icons: off (review.icons = false)")
    return
  end
  local provider = M.provider()
  if provider then
    vim.health.ok("file panel icons: " .. provider.name)
  else
    vim.health.info("file panel icons: none found (load mini.icons or nvim-web-devicons for them)")
  end
end

return M
