---@brief Which renderer a review view uses (|duet-config-review-renderer|): `"native"`
--- (Neovim's diff mode, duet.review.render.native), `"codediff"` (codediff.nvim's highlights,
--- duet.review.render.codediff) or `"auto"`, codediff when it is installed, else native.

local M = {}

---The renderer `review.renderer` names: `"native"`, `"codediff"` or `"auto"`.
---@return string
local function configured()
  local review = require("duet.config").get().review or {}
  return review.renderer or "native"
end

---The factory of the renderer `name` names (default: the `review.renderer` option), and the
---renderer chosen. `"codediff"` fails when codediff.nvim cannot be loaded; `"auto"` falls back
---to the native renderer then (logged).
---@param name? "native"|"codediff"|"auto"
---@return duet.RendererFactory|nil factory
---@return string|nil err
---@return "native"|"codediff"|nil chosen
function M.resolve(name)
  name = name or configured()
  local native = require("duet.review.render.native")
  if name == "native" then
    return native.new, nil, "native"
  end
  local codediff = require("duet.review.render.codediff")
  local ok, why = codediff.load()
  if ok then
    return codediff.new, nil, "codediff"
  end
  if name == "codediff" then
    return nil, "review: the codediff renderer: " .. why
  end
  require("duet.log").debug("review: renderer auto: native, %s", why)
  return native.new, nil, "native"
end

---The renderer a review opened now would use, without loading codediff.nvim: its name, and
---why (for |:checkhealth|).
---@return "native"|"codediff" name
---@return string why
function M.active()
  local name = configured()
  if name == "native" then
    return "native", 'review.renderer is "native"'
  end
  local installed, why = require("duet.review.render.codediff").installed()
  if installed then
    return "codediff", ('review.renderer is "%s" and codediff.nvim is installed'):format(name)
  end
  if name == "codediff" then
    return "codediff", 'review.renderer is "codediff", but ' .. why
  end
  return "native", 'review.renderer is "auto" and ' .. why
end

---The `review` section of |:checkhealth| duet: the renderer reviews use, and codediff.nvim's
---version and library when it is the one. It does not load codediff's diff module (which may
---download its library).
function M.health()
  local name, why = M.active()
  local configured_name = configured()
  local codediff = require("duet.review.render.codediff")
  if name == "native" then
    vim.health.ok(("renderer: native (%s)"):format(why))
    return
  end
  if not codediff.installed() then
    vim.health.error(("renderer: codediff, not available (%s)"):format(why), {
      'Install codediff.nvim (esmuellert/codediff.nvim) in a Neovim built with LuaJIT, or set review.renderer to "native" or "auto"',
    })
    return
  end
  vim.health.ok(("renderer: codediff %s (%s)"):format(codediff.version() or "(version unknown)", why))
  local ok, installer = pcall(require, "codediff.core.installer.libvscode_diff")
  if ok and type(installer) == "table" and type(installer.needs_update) == "function" then
    local checked, needs = pcall(installer.needs_update)
    if checked and needs then
      local fallback = configured_name == "auto" and " (else the native renderer)" or ""
      vim.health.warn(
        "codediff.nvim's diff library is missing or out of date: codediff downloads it when the first review opens"
          .. fallback,
        { "Run :CodeDiff install" }
      )
    end
  end
end

return M
