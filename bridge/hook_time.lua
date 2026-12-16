-- When a hook's event happened, for the hook bridge's `started` (duet.broker.SubmitOpts): the
-- agent's own time of the event when the code that spawned the hook gave one, else the bridge's
-- own start. Pure: the caller reads the environment and the clock. Loaded with dofile.
--
-- `$DUET_HOOK_TIME` holds the event's time: a decimal integer of nanoseconds on the clock of
-- `vim.uv.hrtime()` (libuv's `uv_hrtime`, the machine's monotonic clock; Node's
-- `process.hrtime.bigint()` reads the same one). Each hook runs in its own process, and two events
-- a few ms apart can boot theirs in the other order, so only a time taken where the event fires
-- orders them. A spawner duet writes sets it in the child's environment only (pi's extension), so
-- no later process inherits it; any other hook (Claude's, Codex's, …) has none and keeps the
-- bridge's start. A value that is empty, not a decimal integer, or later than the bridge's own
-- start (another clock, or a stale variable from elsewhere) is not the event's: the bridge's start
-- stands, and the caller logs why. The check guards one direction only: a clock behind the
-- editor's (none known: libuv reads the same one in Node and Neovim) would pass and read as old.

local M = {}

---The hook's `started`: `value` ($DUET_HOOK_TIME) when it is a valid time, else `own`.
---@param value string|nil $DUET_HOOK_TIME, nil when it is unset
---@param own number the bridge's own start (vim.uv.hrtime())
---@return number started
---@return string|nil why `value` was set but not used, nil when it was used or unset
function M.started(value, own)
  if value == nil then
    return own, nil
  end
  if value == "" then
    return own, "$DUET_HOOK_TIME is empty"
  end
  if not value:match("^%d+$") then
    return own, ("$DUET_HOOK_TIME is not a decimal integer: %q"):format(value:sub(1, 40))
  end
  local at = tonumber(value) --[[@as number]]
  if at > own then
    return own, ("$DUET_HOOK_TIME %s is later than the bridge's start %d"):format(value:sub(1, 40), own)
  end
  return at, nil
end

return M
