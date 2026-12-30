---@brief :checkhealth duet, with a registry of checks.
--- Built-in checks are registered at the bottom of this file. Feature checks are added
--- there too, with closures that `require` their module only when the check runs, so
--- lazy loading keeps working. Health checks may run short synchronous subprocesses
--- with a timeout. See |duet-health|.

local M = {}

---@class duet.HealthCheck
---@field name string
---@field fn fun()

---@type duet.HealthCheck[]
local checks = {}

---Register a health check. Checks run in registration order, each in its own section.
---Registering an existing name replaces that check in place.
---@param name string section title shown by :checkhealth
---@param fn fun() reports with vim.health.ok/info/warn/error
function M.register(name, fn)
  vim.validate("name", name, "string")
  vim.validate("fn", fn, "function")
  for _, check in ipairs(checks) do
    if check.name == name then
      check.fn = fn
      return
    end
  end
  checks[#checks + 1] = { name = name, fn = fn }
end

---Entry point for :checkhealth duet. A check that throws is reported as an error
---without hiding the others.
function M.check()
  for _, check in ipairs(checks) do
    vim.health.start(check.name)
    local ok, err = pcall(check.fn)
    if not ok then
      vim.health.error("check failed: " .. tostring(err))
    end
  end
end

local function check_core()
  local version = tostring(vim.version())
  if vim.fn.has("nvim-0.11") == 1 then
    vim.health.ok("Neovim " .. version)
  else
    vim.health.error("Neovim " .. version .. " is too old: duet requires Neovim >= 0.11")
  end

  if vim.fn.executable("git") == 1 then
    vim.health.ok("git found on PATH")
  else
    vim.health.error("git not found on PATH (needed for reviews)")
  end

  -- Optional: an agent walking the user through a pull request reads it with gh (`gh pr view`),
  -- and works without it.
  local gh = vim.fn.exepath("gh")
  if gh ~= "" then
    vim.health.ok("gh found: " .. gh)
  else
    vim.health.info("gh not found on PATH: an agent walking you through a pull request reads it with git alone")
  end

  local config = require("duet.config")
  local opts = config.user_opts()
  if opts == nil then
    vim.health.ok("setup() not called, using the default config")
  else
    local ok, err, unknown = config.validate(opts)
    if ok then
      vim.health.ok("config is valid")
    else
      vim.health.error("invalid config: " .. err)
    end
    if #unknown > 0 then
      vim.health.warn("unknown option(s): " .. table.concat(unknown, ", "))
    end
  end

  vim.health.info("log file: " .. require("duet.log").path())

  vim.health.info("version: " .. require("duet.version").get())

  -- Neovim cannot see which font the terminal draws with, so this is said, not checked.
  vim.health.info(
    "duet's icons (signs, statusline, terminal title) need a Nerd Font (v3) in your terminal: "
      .. "see :help duet-requirements to use plain characters instead"
  )

  local launch = require("duet.launch")
  local bridge = launch.bridge_path()
  if bridge then
    vim.health.ok("MCP bridge: " .. bridge)
  else
    vim.health.error(
      (
        "MCP bridge not found: no bridge/mcp.lua next to duet's Lua modules (%s) nor in duet's directory on "
        .. "'runtimepath' (agents start without duet's tools and hooks)"
      ):format(vim.fs.joinpath(launch.plugin_root(), "bridge")),
      { "Reinstall duet.nvim; with LuaRocks, check that the rock's directory is on 'runtimepath'" }
    )
  end
end

-- The optional plugin that draws an explanation's diagrams, and the first release that draws them on
-- its page.
local RUBRIC_MIN = "0.3.0"
local RUBRIC = ("rubric.nvim (https://github.com/ksysoev/rubric.nvim), v%s or later"):format(RUBRIC_MIN)

---The `diagrams` section: whether rubric.nvim is there, and new enough, to draw an explanation's
---diagrams. Its version is known for a LuaRocks install only (a git one says "dev"). duet
---draws none itself, and does not need it.
local function check_diagrams()
  local ok, rubric = pcall(require, "rubric")
  if not ok or type(rubric) ~= "table" or type(rubric.setup) ~= "function" then
    vim.health.info(
      ("rubric.nvim not found: an explanation's diagrams show as Mermaid source. To draw them, install %s"):format(
        RUBRIC
      )
    )
    return
  end
  local version
  if type(rubric.version) == "function" then
    local got, value = pcall(rubric.version)
    version = got and type(value) == "string" and value or nil
  end
  local release = version and vim.version.parse(version, { strict = true })
  if release and vim.version.lt(release, RUBRIC_MIN) then
    vim.health.info(
      ("rubric.nvim %s is too old to draw an explanation's diagrams: they show as Mermaid source. Update it to v%s or later"):format(
        version,
        RUBRIC_MIN
      )
    )
    return
  end
  vim.health.ok(
    "rubric.nvim found"
      .. (version and (": version " .. version) or "")
      .. (release and "" or (" (it draws an explanation's diagrams from v%s on)"):format(RUBRIC_MIN))
  )
  vim.health.info(
    "rubric.nvim draws diagrams with mermaid-text.lua: `:checkhealth rubric` says whether it is installed"
  )
end

-- Built-in checks. Add feature checks here with a lazy require, e.g.:
--   M.register("agents", function() require("duet.agents").health() end)
M.register("duet", check_core)
M.register("agents", function()
  require("duet.agents").health()
end)
M.register("links", function()
  require("duet.links").health()
end)
M.register("watch", function()
  require("duet.watch").health()
end)
M.register("diagrams", check_diagrams)
M.register("review", function()
  require("duet.review.icons").health()
end)

return M
