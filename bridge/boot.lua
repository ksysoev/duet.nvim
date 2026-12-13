-- The start and end of a bridge process, shared by the bridges run with `nvim -l`
-- (bridge/mcp.lua and bridge/hook.lua).
--
-- `boot.start(opts)` puts duet's Lua modules on `package.path` (<plugin>/lua when it has them,
-- else `$DUET_LUA_DIR`, the directory that holds duet/launch.lua, which the editor gives every
-- bridge), tags the log `bridge:<pid>`, checks
-- `$DUET_SESSION` and connects to the editor at `$NVIM` with the deadline of
-- `$DUET_RPC_TIMEOUT_MS`. It gives a `duet.bridge.Process`: the client, the session id, and the
-- main loop (`run()`) that ends with `shutdown()` and exits with `cquit`.
--
-- A fatal error (`process:fail(msg)`, and every failure at start) follows the failure policy:
--   strict (default)  the message on stderr ("duet bridge: <msg>") and in the log; exit 1
--   open              in the log only; exit 0 with nothing written, so a hook fails open
--
-- Load it with `dofile(<plugin>/bridge/boot.lua)`; it needs no `package.path` of its own.

-- <plugin>/bridge/boot.lua, absolute, so the bridge runs from any cwd; root is <plugin>.
local script = vim.fs.normalize(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p"))
local root = vim.fs.dirname(vim.fs.dirname(script))
-- duet's modules: <plugin>/lua when it has them (a git install: they match this bridge, whatever
-- $DUET_LUA_DIR an agent's shell inherited), else $DUET_LUA_DIR (a LuaRocks install, whose
-- modules are not under <plugin>: the editor says where they are), else <plugin>/lua. The same
-- order as protocol.lua's for duet/utf8.lua.
local lua_dir = root .. "/lua"
local beside = io.open(lua_dir .. "/duet/launch.lua", "r")
if beside then
  beside:close()
else
  local given = os.getenv("DUET_LUA_DIR")
  if given ~= nil and given ~= "" then
    lua_dir = given
  end
end
package.path = ("%s/?.lua;%s/?/init.lua;%s"):format(lua_dir, lua_dir, package.path)

-- Line coverage of the test runs, only with DUET_COVERAGE=1 (`mise run coverage`, see
-- tests/linecov.lua). Without it, nothing is loaded. It writes nothing to stdout, and a failure
-- to start leaves the bridge as it is.
local coverage_err
if os.getenv("DUET_COVERAGE") == "1" then
  local ok, started, err = pcall(function()
    return dofile(root .. "/tests/linecov.lua").start()
  end)
  coverage_err = not ok and tostring(started) or err
end

local rpc = dofile(root .. "/bridge/rpc.lua")
-- The duet module every bridge requires; of duet's modules a bridge requires only this one and
-- (bridge/mcp.lua) duet.version, whose get(<bridge dir>) is serverInfo.version. With
-- $DUET_LOG_LEVEL unset, duet.log loads duet.config for the level, which is then the default one
-- (setup() never runs here), and it loads duet.util only to create a missing log directory
-- (`util.mkdir_private`, mode 0700).
local log = require("duet.log")
if coverage_err then
  log.warn("bridge: no line coverage: %s", coverage_err)
end

local M = {}

---The plugin's root directory, absolute: the parent of bridge/.
M.root = root

---The directory of duet's Lua modules, first on `package.path`: <plugin>/lua when it has them,
---else `$DUET_LUA_DIR`.
M.lua_dir = lua_dir

-- One round of the main loop's wait.
local WAIT_ROUND_MS = 0x7fffffff

-- How long the queued writes to stdout get to flush before exit.
local FLUSH_MS = 1000

---Exit with `code` the way Neovim quits, so it removes its own server socket (`v:servername`,
---which `nvim -l` listens on too) and its temp dir; `os.exit()` would leave both behind.
---@param code integer
local function exit(code)
  vim.cmd("cquit " .. code)
end

---The deadline of each RPC call: `$DUET_RPC_TIMEOUT_MS`, else rpc's default.
---@return integer
local function rpc_timeout()
  local text = os.getenv("DUET_RPC_TIMEOUT_MS")
  if text == nil or text == "" then
    return rpc.TIMEOUT_MS
  end
  local ms = tonumber(text)
  if ms == nil or ms < 1 or ms > rpc.MAX_TIMEOUT_MS or ms ~= math.floor(ms) then
    log.warn(
      "bridge: $DUET_RPC_TIMEOUT_MS is not an integer from 1 to %d: %s; using %d",
      rpc.MAX_TIMEOUT_MS,
      text,
      rpc.TIMEOUT_MS
    )
    return rpc.TIMEOUT_MS
  end
  return ms
end

---@class duet.bridge.BootOpts
---@field fail_open? boolean  -- a fatal error exits 0 with nothing written (a hook); else exit 1

---@class duet.bridge.Process     -- a bridge process, from `boot.start()`
---@field client duet.bridge.Client
---@field session_id string        -- $DUET_SESSION
---@field started integer          -- hrtime of the start, for the "ready" log line
---@field fail_open boolean
---@field exit_code integer        -- of the exit once the main loop ends (`shutdown`)
---@field ended boolean            -- `shutdown` has run
local Process = {}
Process.__index = Process

---A fatal error: by the policy, say it on stderr and in the log and exit 1, or (fail open) log
---it and exit 0. Does not return.
---@param msg string
function Process:fail(msg)
  log.error("bridge: %s", msg)
  if self.fail_open then
    exit(0)
    return
  end
  -- selene: allow(incorrect_standard_library_use)
  io.stderr:write("duet bridge: " .. msg .. "\n")
  exit(1)
end

---End the main loop with `code`; the first call wins.
---@param code integer
---@param why string for the log
function Process:shutdown(code, why)
  if self.ended then
    return
  end
  self.ended = true
  self.exit_code = code
  log.debug("bridge: exit %d: %s", code, why)
end

---Whether the bridge is ending: `shutdown` has run.
---@return boolean
function Process:finished()
  return self.ended
end

---@class duet.bridge.RunOpts
---@field on_end? fun()          -- once the main loop ends, before the flush (e.g. stop reading)
---@field flush? uv.uv_pipe_t    -- shut down and given FLUSH_MS to write out what is queued

---Run the main loop until `shutdown()`, then flush `opts.flush`, close the client and exit with
---the code `shutdown` gave. Does not return.
---@param opts? duet.bridge.RunOpts
function Process:run(opts)
  opts = opts or {}
  -- vim.wait() takes a timeout that fits in an int (math.huge does not on every build), so wait
  -- in long rounds.
  while not self.ended do
    vim.wait(WAIT_ROUND_MS, function()
      return self.ended
    end, 50)
  end
  if opts.on_end then
    opts.on_end()
  end
  if opts.flush then
    local flushed = false
    opts.flush:shutdown(function()
      flushed = true
    end)
    vim.wait(FLUSH_MS, function()
      return flushed
    end, 10)
  end
  self.client:close()
  exit(self.exit_code)
end

---Start a bridge process: tag the log, check `$DUET_SESSION`, connect to `$NVIM`. A failure
---at start ends the process by the failure policy (`Process:fail`).
---@param opts? duet.bridge.BootOpts
---@return duet.bridge.Process
function M.start(opts)
  opts = opts or {}
  local self = setmetatable({
    started = vim.uv.hrtime(),
    fail_open = opts.fail_open == true,
    exit_code = 0,
    ended = false,
  }, Process)

  log.set_tag("bridge:" .. vim.fn.getpid())
  log.debug("bridge: start, server %s", vim.v.servername)

  local session_id = os.getenv("DUET_SESSION")
  if session_id == nil or session_id == "" then
    self:fail("$DUET_SESSION is not set; the bridge must be started by duet")
  end
  ---@cast session_id string
  self.session_id = session_id

  local client, connect_err = rpc.connect(nil, { timeout_ms = rpc_timeout() })
  if not client then
    self:fail(connect_err)
  end
  ---@cast client duet.bridge.Client
  self.client = client
  return self
end

return M
