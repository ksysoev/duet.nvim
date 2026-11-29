-- The coverage map (tests/e2e/coverage.lua) lists every user-facing name: each subcommand,
-- config option, default key, placeholder, default template and health section duet has
-- now, and nothing it no longer has. Each entry names a case that its file has, or says
-- why none covers it.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local eq = MiniTest.expect.equality

local MAP = "tests/e2e/coverage.lua"
local map = dofile(MAP)

local T = MiniTest.new_set()

-- Runs in the child (duet set up): the names of each kind, as duet has them.
local NAMES = [[
  local config = require("duet.config")
  local sections = {}
  local health = vim.health
  local saved = { start = health.start, ok = health.ok, info = health.info, warn = health.warn, error = health.error }
  health.start = function(name)
    sections[#sections + 1] = name
  end
  for _, report in ipairs({ "ok", "info", "warn", "error" }) do
    health[report] = function() end
  end
  local ok, err = pcall(require("duet.health").check)
  for key, fn in pairs(saved) do
    health[key] = fn
  end
  assert(ok, err)
  return {
    commands = require("duet.commands").names(),
    options = vim.tbl_keys(config.schema),
    keys = vim.tbl_keys(config.defaults.terminal.keys),
    placeholders = require("duet.context").names(),
    templates = vim.tbl_keys(config.defaults.prompts),
    health = sections,
  }
]]

---Names in `list` that `set` has no key for, sorted.
---@param list string[]
---@param set table<string, any>
---@return string[]
local function missing(list, set)
  local out = vim.tbl_filter(function(name)
    return set[name] == nil
  end, list)
  table.sort(out)
  return out
end

local KINDS = { "commands", "options", "keys", "placeholders", "templates", "health" }

local names, child = e.new_set({ parametrize = vim.tbl_map(function(kind)
  return { kind }
end, KINDS) })
T["the map lists"] = names

names["every one of %s duet has, and no other"] = function(kind)
  local have = child.lua(NAMES)[kind]
  local listed = map[kind] or {}
  local set = {}
  for _, name in ipairs(have) do
    set[name] = true
  end
  local problems = {}
  local absent = missing(have, listed)
  if #absent > 0 then
    problems[#problems + 1] = ("%s with no entry: %s (add it to %s)"):format(kind, table.concat(absent, ", "), MAP)
  end
  local stale = missing(vim.tbl_keys(listed), set)
  if #stale > 0 then
    problems[#problems + 1] = ("%s listed but gone: %s (remove it from %s)"):format(
      kind,
      table.concat(stale, ", "),
      MAP
    )
  end
  eq(problems, {})
end

---Whether the Lua source `text` has `name` as a whole string literal ("name", 'name' or
---[[name]]) outside a comment: a name only inside a longer one, or in a comment, is not a
---case of the file.
---@param text string
---@param name string
---@return boolean
local function has_case(text, name)
  for _, literal in ipairs({ '"' .. name .. '"', "'" .. name .. "'", "[[" .. name .. "]]" }) do
    local from = 1
    while true do
      local at = text:find(literal, from, true)
      if not at then
        break
      end
      local line_start = at
      while line_start > 1 and text:sub(line_start - 1, line_start - 1) ~= "\n" do
        line_start = line_start - 1
      end
      if not text:sub(line_start, at - 1):find("--", 1, true) then
        return true
      end
      from = at + 1
    end
  end
  return false
end

---What is wrong with one entry of the map, or nil.
---@param entry table
---@return string|nil
local function check_entry(entry)
  if type(entry) ~= "table" then
    return "is not a table"
  end
  local case, reason = entry.case, entry.reason
  if (case == nil) == (reason == nil) then
    return "needs exactly one of `case` and `reason`"
  elseif reason ~= nil then
    return (type(reason) ~= "string" or vim.trim(reason) == "") and "has an empty `reason`" or nil
  end
  local file, name = tostring(case):match("^(%S+): (.+)$")
  if not file then
    return ('has `case` %q, not "<file>: <name>"'):format(tostring(case))
  end
  local f = io.open(file, "rb")
  if not f then
    return ("names %s, which does not exist"):format(file)
  end
  local text = f:read("*a")
  f:close()
  if not has_case(text, name) then
    return ("names a case %s does not have: %q"):format(file, name)
  end
  local lower = not vim.startswith(file, "tests/e2e/")
  if lower and not (type(entry.note) == "string" and vim.startswith(entry.note, "lower level because ")) then
    return ('names a case outside tests/e2e/ (%s) with no `note = "lower level because …"`'):format(file)
  end
  return nil
end

T["each entry"] = MiniTest.new_set()

T["each entry"]["names a case its file has, or a reason"] = function()
  local problems = {}
  for _, kind in ipairs(KINDS) do
    for key, entry in pairs(map[kind] or {}) do
      local problem = check_entry(entry)
      if problem then
        problems[#problems + 1] = ("%s[%q] %s"):format(kind, key, problem)
      end
    end
  end
  table.sort(problems)
  eq(problems, {})
end

T["each entry"]["names a case as a whole string, not in a comment"] = MiniTest.new_set({
  parametrize = {
    { "double quotes", 'T["a case"] = function() end', true },
    { "single quotes", "T['a case'] = function() end", true },
    { "long brackets", "T[ [[a case]] ] = function() end", true },
    { "after a comment line", '-- a case\nT["a case"] = function() end', true },
    { "only in a longer name", 'T["a case of mine"] = function() end', false },
    { "only in a comment", "-- see a case\nlocal x = 1", false },
    { "quoted in a comment", '-- T["a case"] was here\nlocal x = 1', false },
    { "bare", "local a case = 1", false },
  },
})

T["each entry"]["names a case as a whole string, not in a comment"]["%s"] = function(_, text, want)
  eq(has_case(text, "a case"), want)
end

T["each entry"]["is reported when its case is only in a longer name or a comment"] = function()
  local file = vim.fn.tempname() .. ".lua"
  vim.fn.writefile({ "-- a case", 'T["a case of mine"] = function() end' }, file)
  local problem = check_entry({ case = file .. ": a case", note = "lower level because it is a test" })
  vim.fn.delete(file)
  eq(problem, ("names a case %s does not have: %q"):format(file, "a case"))
end

T["each entry"]["of the map's kinds only"] = function()
  eq(
    missing(
      vim.tbl_keys(map),
      vim.iter(KINDS):fold({}, function(set, kind)
        set[kind] = true
        return set
      end)
    ),
    {}
  )
end

return T
