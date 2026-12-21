-- duet's hook bridge, the command an agent runs for a hook: `nvim -l <plugin>/bridge/hook.lua <name>`
-- (`duet.launch.hook_command(name)` gives it to adapters), or `… <name> <payload>`.
--
-- It reads the hook's JSON payload from its second argument when it has one (Codex's `notify`
-- appends it to the command, and gives no stdin), else on stdin until EOF, submits it to
-- `duet.broker` in the parent editor as the hook "hook:<name>" (over msgpack-RPC on the editor's
-- socket, bridge/rpc.lua), polls the request until it is settled (bridge/call.lua), then writes
-- the handler's `stdout` and exits with its `exit_code` (duet.broker.HookResult). The editor never
-- waits for the hook: the handler settles its request when it can, e.g. once the user has acted.
-- The process's start, main loop and exit are bridge/boot.lua's, with the fail-open policy.
--
-- Environment (the agent's, which duet sets up and its hooks inherit; all but the last):
--   NVIM            the editor's socket
--   DUET_SESSION    the agent session the hook comes from
--   DUET_LOG_LEVEL  the level of stdpath("log")/duet.log, where it logs as "bridge:<pid>"
--   DUET_LUA_DIR    the directory of duet's Lua modules, when <plugin>/lua has none (bridge/boot.lua)
--   DUET_RPC_TIMEOUT_MS  how long the editor gets to answer each RPC call (default 5000)
--   DUET_HOOK_TIME  when the hook's event happened (bridge/hook_time.lua): set not by duet in the
--                   agent's environment but per hook process by a spawner duet writes (pi's
--                   extension; any other whose hook processes can run at once should too)
--
-- Fail open: whatever goes wrong (no editor, no hook name, a payload that is not a JSON object,
-- an unknown hook, a handler that fails, a request cancelled or timed out, a result that is not a
-- hook's, the editor gone while the hook waits, an error of this script) is logged, and the
-- process exits 0 with nothing on stdout, so the agent goes on as if there were no hook. The
-- script's body runs under `xpcall` and the settle's work under `pcall`; every exit is a `cquit`.
-- An empty payload is none; a JSON null in it is `vim.NIL`. stdout carries the handler's `stdout`
-- only, written with `io.stdout` and flushed.
--
-- The hook `prompt_context` runs on every prompt the user submits, and the agent waits for it: a
-- payload with no `{word}` in it at all exits 0 at once, before boot.lua starts or connects
-- (duet.context.typed).

-- When the process started, before anything else: the agent starts a hook's process when its event
-- happens, so this is close to the event (bridge and editor share the machine's clock). The submit
-- passes `started` (duet.broker.SubmitOpts), so the editor can order the hooks of one agent: an
-- async hook, e.g. `status`, may reach the editor after a later one. Two events a few ms apart can
-- boot their processes in the other order, though, so `$DUET_HOOK_TIME`, the event's own time from
-- a spawner duet writes, wins when it is valid (bridge/hook_time.lua).
local own_start = vim.uv.hrtime()

-- <plugin>/bridge, absolute, so the bridge runs from any cwd.
local dir = vim.fs.dirname(vim.fs.normalize(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p")))

---An error nothing else caught: log it (once boot.lua has put duet.log on package.path) and
---exit 0 with nothing written, the way boot.lua exits (`cquit`, so Neovim removes its socket).
---@param err any
local function fail_open(err)
  pcall(function()
    require("duet.log").error("bridge: hook: unexpected error: %s", tostring(err))
  end)
  vim.cmd("cquit 0")
end

local function main()
  -- The payload first: the agent writes all of it and closes stdin, whether or not the editor
  -- is there. A blocking read is fine: the process does nothing else until it has it. "*a", not
  -- "a": Neovim's Lua may be PUC Lua 5.1 rather than LuaJIT. A payload in the arguments (`nvim
  -- -l` gives them in `arg`) is the one: stdin is not read then.
  local input, read_err
  if arg and type(arg[2]) == "string" then
    input = arg[2]
  else
    -- selene: allow(incorrect_standard_library_use)
    input, read_err = io.stdin:read("*a")
  end

  -- A prompt with no placeholder: nothing to add, so no editor is asked. The editor still decides
  -- which of the names typed are registered.
  if arg and arg[1] == "prompt_context" and type(input) == "string" and not input:find("{[%w_]+}") then
    vim.cmd("cquit 0")
    return
  end

  -- boot.lua next: it puts duet's Lua modules on package.path.
  local boot = dofile(dir .. "/boot.lua")
  local call = dofile(dir .. "/call.lua")
  local hook_time = dofile(dir .. "/hook_time.lua")
  local log = require("duet.log")

  local bridge = boot.start({ fail_open = true })
  local client = bridge.client

  -- `nvim -l` gives the script's arguments in `arg`.
  local name = arg and arg[1]
  if type(name) ~= "string" or name == "" then
    bridge:fail("no hook name: run it as `nvim -l bridge/hook.lua <name>`")
  end
  ---@cast name string
  local key = "hook:" .. name

  if input == nil then
    bridge:fail(("%s: cannot read stdin: %s"):format(key, tostring(read_err)))
  end
  ---@cast input string

  ---The hook's payload: a JSON object (a JSON null in it is vim.NIL), or none for empty input.
  ---Nil and why for anything else.
  ---@param text string
  ---@return table|nil payload
  ---@return string|nil err
  local function decode(text)
    if vim.trim(text) == "" then
      return nil
    end
    local ok, payload = pcall(vim.json.decode, text)
    if not ok then
      return nil, ("the payload is not JSON: %s"):format(tostring(payload))
    end
    if type(payload) ~= "table" or vim.islist(payload) and next(payload) ~= nil then
      return nil, ("the payload is not a JSON object: %s"):format(text:sub(1, 80))
    end
    return payload
  end

  local payload, decode_err = decode(input)
  if decode_err then
    bridge:fail(("%s: %s"):format(key, decode_err))
  end

  ---Write the hook's result and end with its exit code; a result that is not one fails open.
  ---@param result any
  local function finish(result)
    if type(result) ~= "table" or type(result.exit_code) ~= "number" then
      log.error("bridge: %s: not a hook result: %s", key, vim.inspect(result))
      bridge:shutdown(0, "not a hook result")
      return
    end
    local stdout = result.stdout
    if type(stdout) == "string" and stdout ~= "" then
      -- selene: allow(incorrect_standard_library_use)
      local ok, err = io.stdout:write(stdout) -- convention-ok: bridge-stdout: the hook result, its one output
      if ok then
        -- selene: allow(incorrect_standard_library_use)
        ok, err = io.stdout:flush()
      end
      if not ok then
        log.error("bridge: %s: cannot write to stdout: %s", key, tostring(err))
        bridge:shutdown(0, "stdout write failed")
        return
      end
    end
    bridge:shutdown(result.exit_code, key .. " settled")
  end

  local started, time_err = hook_time.started(os.getenv("DUET_HOOK_TIME"), own_start)
  if time_err then
    log.debug("bridge: %s: %s; the bridge's start orders it", key, time_err)
  end

  local c, err = call.submit(bridge, key, payload, {
    started = started,
    on_settle = function(result, settle_err)
      if settle_err then
        log.warn("bridge: %s: %s", key, settle_err)
        bridge:shutdown(0, settle_err)
        return
      end
      -- This runs in a callback of the main loop: a throw would not end the process, so it
      -- ends here, failing open (the first shutdown wins).
      local ok, finish_err = pcall(finish, result)
      if not ok then
        log.error("bridge: %s: %s", key, tostring(finish_err))
        bridge:shutdown(0, "finish failed")
      end
    end,
  })
  if not c then
    bridge:fail(("%s: %s"):format(key, tostring(err)))
  end

  -- The editor went away while the hook waits: the agent goes on.
  client:on_close(function()
    if not bridge:finished() then
      log.warn("bridge: %s: the editor is gone", key)
      bridge:shutdown(0, "the editor is gone")
    end
  end)

  log.debug(
    "bridge: %s submitted in %d ms (session %s, editor %s)",
    key,
    (vim.uv.hrtime() - bridge.started) / 1e6,
    bridge.session_id,
    client.address
  )

  bridge:run()
end

local ok, err = xpcall(main, debug.traceback)
if not ok then
  fail_open(err)
end
