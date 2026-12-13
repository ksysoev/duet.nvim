-- One broker request a bridge waits for: submitted to `duet.broker` in the editor, then polled
-- with backoff until it is settled. Shared by the bridges run with `nvim -l` (bridge/mcp.lua for
-- each tool call; bridge/hook.lua for its hook).
--
-- `call.submit(process, tool, args, opts)` gives a `duet.bridge.Call`, or `nil, err, kind` when
-- the request was not made. The call settles once with `opts.on_settle(result, err)`: the
-- broker's result, or an error (the request failed, or was cancelled in the editor:
-- "cancelled: <reason>", or the editor could not be asked: `call.transport_error`). The polls
-- back off from POLL_FIRST_MS to POLL_MAX_MS, each through `client:when_idle()` (after the RPC
-- call in progress, whose wait runs the main loop). A poll that times out keeps the request,
-- and the call is polled again once the editor answers (`client:responding()`), so a blocked
-- editor (a prompt, a `:!` command) does not end it. A poll that fails otherwise withdraws the
-- request. `call:cancel(reason)` withdraws it for the caller (no settle); `call:fail(err)`
-- settles it at once (the editor is gone).
--
-- Load it with `dofile(<plugin>/bridge/call.lua)` after `bridge/boot.lua` has set
-- `package.path`.

local log = require("duet.log")

local M = {}

-- The backoff of a call's polls: the first after POLL_FIRST_MS, then twice as long each time,
-- up to POLL_MAX_MS.
M.POLL_FIRST_MS = 25
M.POLL_MAX_MS = 200

---The error a call gets when the editor could not be asked: "duet: the editor is gone" once it
---is; "duet: the editor is not responding" when it did not answer in time; else the RPC error.
---@param client duet.bridge.Client
---@param err string
---@param kind? duet.bridge.ErrKind
---@return string
function M.transport_error(client, err, kind)
  log.warn("bridge: %s", err)
  if client:closed() then
    return "duet: the editor is gone"
  end
  if kind == "timeout" then
    return "duet: the editor is not responding"
  end
  return "duet: " .. err
end

---A tool's text, or a hook's duet.broker.HookResult.
---@alias duet.bridge.OnSettle fun(result?: string|duet.broker.HookResult, err?: string)

---@class duet.bridge.CallOpts
---@field label? string              -- names the call in the log (default: the request id)
---@field started? number            -- passed to the broker's submit (duet.broker.SubmitOpts)
---@field on_settle duet.bridge.OnSettle

---@class duet.bridge.Call         -- a broker request in flight
---@field process duet.bridge.Process
---@field broker_id integer
---@field tool string
---@field label string
---@field on_settle duet.bridge.OnSettle
---@field delay integer            -- before the next poll, ms
---@field done boolean             -- settled or cancelled: its poll chain ends
local Call = {}
Call.__index = Call

---Whether the call is still waited for: not settled or cancelled, and the bridge not ending.
---@return boolean
function Call:current()
  return not self.done and not self.process:finished()
end

---Settle the call with `on_settle(result, err)`, once.
---@param result? string|duet.broker.HookResult
---@param err? string
function Call:settle(result, err)
  if self.done then
    return
  end
  self.done = true
  log.debug(
    "bridge: call %s (%s, request %d) settled%s",
    self.label,
    self.tool,
    self.broker_id,
    err and ": error" or ""
  )
  self.on_settle(result, err)
end

---Settle the call at once with the error `err`, e.g. when the editor is gone.
---@param err string
function Call:fail(err)
  self:settle(nil, err)
end

---Withdraw the request for the caller: no settle, the polls stop, and the broker is told (not
---waited for: past a deadline the editor would skip it, and the request would stay).
---@param reason? string
function Call:cancel(reason)
  if self.done then
    return
  end
  self.done = true
  log.debug("bridge: call %s (%s, request %d) cancelled by the agent", self.label, self.tool, self.broker_id)
  local _, err = self.process.client:notify("cancel", self.broker_id, reason)
  if err then
    log.warn("bridge: cancel of request %d failed: %s", self.broker_id, err)
  end
end

---Poll once the delay is over; again after a longer delay while it is pending, or while the
---editor does not answer. Each call has its own chain, which ends once it is not current.
function Call:schedule_poll()
  if not self:current() then
    return
  end
  local delay = self.delay
  self.delay = math.min(delay * 2, M.POLL_MAX_MS)
  vim.defer_fn(function()
    -- After the call in progress, if any: the wait for its answer runs timers like this one.
    self.process.client:when_idle(function()
      self:poll()
    end)
  end, delay)
end

---Poll once. While the editor does not answer (a call timed out, `responding()`), the poll waits
---for it rather than calling: the request stays pending in the editor, and a poll that timed
---out is tried again, so a blocked editor (a prompt, a dialog) does not end the call.
function Call:poll()
  if not self:current() then
    return -- cancelled, answered since (the editor went away), or the bridge is ending
  end
  local client = self.process.client
  if not client:closed() and not client:responding() then
    self:schedule_poll()
    return
  end
  local res, err, kind = client:call("poll", self.broker_id)
  if not self:current() then
    return
  end
  if not res and kind == "timeout" and not client:closed() then
    log.warn("bridge: %s; request %d is kept, polled again once it answers", err, self.broker_id)
    self:schedule_poll()
    return
  end
  if not res then
    ---@cast err string
    if not client:closed() then
      -- The editor is still there: withdraw the request, so it does not stay pending. Not
      -- waited for: an editor that did not answer the poll may not answer this either.
      local _, cancel_err = client:notify("cancel", self.broker_id, "bridge: poll failed")
      if cancel_err then
        log.warn("bridge: cancel of request %d failed: %s", self.broker_id, cancel_err)
      end
    end
    self:settle(nil, M.transport_error(client, err, kind))
    return
  end
  local answer = res[1] or {}
  if answer.state == "pending" then
    self:schedule_poll()
  elseif answer.state == "done" then
    self:settle(answer.result)
  elseif answer.state == "cancelled" then
    self:settle(nil, "cancelled: " .. (answer.result or "cancelled"))
  else
    self:settle(nil, answer.result or (self.tool .. ": failed"))
  end
end

---Submit `tool` with `args` for the process's session and start polling it. Fails with
---`nil, err, kind` when no request was made: kind `"transport"` (err from `transport_error`),
---or the broker's kind (`"unknown"`: no such tool) or nil, with its message.
---@param process duet.bridge.Process
---@param tool string
---@param args table|nil
---@param opts duet.bridge.CallOpts
---@return duet.bridge.Call|nil call, string? err, string? kind
function M.submit(process, tool, args, opts)
  local client = process.client
  local res, err, kind = client:call("submit", process.session_id, tool, args, {
    chan = client.remote_chan,
    started = opts.started,
  })
  if not res then
    ---@cast err string
    return nil, M.transport_error(client, err, kind), "transport"
  end
  local broker_id = res[1]
  if broker_id == nil then
    return nil, res[2] or (tool .. ": failed"), res[3]
  end
  local self = setmetatable({
    process = process,
    broker_id = broker_id,
    tool = tool,
    label = opts.label or tostring(broker_id),
    on_settle = opts.on_settle,
    delay = M.POLL_FIRST_MS,
    done = false,
  }, Call)
  log.debug("bridge: call %s (%s) is request %d", self.label, tool, broker_id)
  self:schedule_poll()
  return self
end

return M
