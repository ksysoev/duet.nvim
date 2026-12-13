---@brief Helpers shared by the MCP tool handlers (duet.tools.*): an argument with JSON null as
--- missing, a check of arguments against a small type spec, the session a call comes from (strict,
--- or with the current tab's root as a fallback), and the review spec of a tool's diff range
--- arguments (base, against, staged, untracked).

local M = {}

---An argument as given, with JSON null (vim.NIL) as missing.
---@param value any
---@return any
function M.arg(value)
  if value == vim.NIL then
    return nil
  end
  return value
end

---@alias duet.tools.ArgKind "string"|"boolean"|"strings"

---One argument of a tool, for M.check().
---@class duet.tools.ArgSpec
---@field name string the argument's name
---@field kind duet.tools.ArgKind "strings" is a list of strings (an empty one included)
---@field required? boolean missing (or null) is an error
---@field non_empty? boolean "" is an error: the string, or every string of the list
---@field desc? string what it must be, in the error: "<tool>: <name> must be <desc>"

-- What an argument of each kind must be, in the error when the spec gives no `desc`.
local DESC = { string = "a string", boolean = "a boolean", strings = "a list of strings" }

---Whether `value` is a value of `kind`.
---@param value any not nil
---@param kind duet.tools.ArgKind
---@param non_empty boolean
---@return boolean
local function matches(value, kind, non_empty)
  if kind == "boolean" then
    return type(value) == "boolean"
  elseif kind == "string" then
    return type(value) == "string" and not (non_empty and value == "")
  end
  -- An empty table is a JSON [] (or {}): an empty list.
  if type(value) ~= "table" or (next(value) ~= nil and not vim.islist(value)) then
    return false
  end
  for _, item in ipairs(value) do
    if type(item) ~= "string" or (non_empty and item == "") then
      return false
    end
  end
  return true
end

---Check the arguments `args` of `tool` against `specs`, in order: the first argument that
---does not match is the error.
---@param tool string the tool's name, for the error
---@param args table|userdata|nil the call's arguments (nil or vim.NIL: none)
---@param specs duet.tools.ArgSpec[]
---@return table<string, any>|nil values each argument of `specs` by name, null as nil
---@return string|nil err "<tool>: <name> must be <desc>"
function M.check(tool, args, specs)
  args = M.arg(args) or {}
  local values = {}
  for _, spec in ipairs(specs) do
    local name, kind = spec.name, spec.kind
    assert(DESC[kind], ("tools.common: unknown kind '%s'"):format(tostring(kind)))
    local value = M.arg(args[name])
    local ok
    if value == nil then
      ok = not spec.required
    else
      ok = matches(value, kind, spec.non_empty == true)
    end
    if not ok then
      return nil, ("%s: %s must be %s"):format(tool, name, spec.desc or DESC[kind])
    end
    values[name] = value
  end
  return values
end

---The review spec of a tool's diff range arguments, from `root`: `base`, `against` (needs
---`base`), `staged` and `untracked` (default true: an agent creates files), as for |:Duet-review|.
---"" is as missing.
---@param tool string the tool's name, for the error
---@param args table|userdata|nil the call's arguments
---@param root string the session's root, the spec's cwd
---@return duet.review.Spec|nil spec
---@return string|nil err "<tool>: <name> must be <desc>", or "<tool>: against needs base"
function M.review_spec(tool, args, root)
  local values, err = M.check(tool, args, {
    { name = "base", kind = "string" },
    { name = "against", kind = "string" },
    { name = "staged", kind = "boolean" },
    { name = "untracked", kind = "boolean" },
  })
  if not values then
    return nil, err
  end
  for _, name in ipairs({ "base", "against" }) do
    if values[name] == "" then
      values[name] = nil
    end
  end
  if values.against and not values.base then
    return nil, tool .. ": against needs base"
  end
  return {
    cwd = root,
    base = values.base,
    against = values.against,
    staged = values.staged or nil,
    -- An agent creates files: they are in its review unless it says otherwise.
    untracked = values.untracked ~= false,
  }
end

---@alias duet.tools.SessionMode
---| "strict" # an unknown session is an error
---| "fallback" # an unknown session has the current tab's project root

---The root of the session the call `req` comes from, and the session.
---@param req duet.broker.Request|nil
---@param mode duet.tools.SessionMode
---@param tool string the tool's name, for the error
---@return string|nil root nil for an unknown session in "strict" mode
---@return duet.Session|nil session nil when duet does not know it
---@return string|nil err "<tool>: the agent's session is unknown to duet" in "strict" mode
---@overload fun(req: duet.broker.Request|nil, mode: "fallback", tool: string): string, duet.Session|nil
---@overload fun(req: duet.broker.Request|nil, mode: "strict", tool: string): string|nil, duet.Session|nil, string|nil
function M.session(req, mode, tool)
  assert(mode == "strict" or mode == "fallback", ("tools.common: unknown mode '%s'"):format(tostring(mode)))
  local terminal = require("duet.terminal")
  local session = req and req.session_id and terminal.get(req.session_id) or nil
  if session then
    return session.root, session
  end
  if mode == "strict" then
    return nil, nil, ("%s: the agent's session is unknown to duet"):format(tool)
  end
  return terminal.root(), nil
end

return M
