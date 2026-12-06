-- The coverage map (tests/e2e/coverage.lua) lists every user-facing name: each subcommand,
-- config option, default key, placeholder, default template, health section and <Plug> mapping
-- duet has now, and nothing it no longer has. Each entry names a case that its file has, or says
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
  local plugs = {}
  for _, mode in ipairs({ "n", "x", "o", "i", "c", "t" }) do
    for _, map in ipairs(vim.api.nvim_get_keymap(mode)) do
      if vim.startswith(map.lhs, "<Plug>(duet-") and not vim.tbl_contains(plugs, map.lhs) then
        plugs[#plugs + 1] = map.lhs
      end
    end
  end
  return {
    commands = require("duet.commands").names(),
    options = vim.tbl_keys(config.schema),
    keys = vim.tbl_keys(config.defaults.terminal.keys),
    placeholders = require("duet.context").names(),
    templates = vim.tbl_keys(config.defaults.prompts),
    health = sections,
    plugs = plugs,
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

local KINDS = { "commands", "options", "keys", "placeholders", "templates", "health", "plugs" }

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

---The tokens of the Lua source `text`: its string literals ({ string = <body> }) and the code
---between them ({ code = <text> }), with comments (`-- …` and `--[[ … ]]`) left out.
---@param text string
---@return { string?: string, code?: string }[]
local function lex(text)
  local tokens = {}
  local i, from = 1, 1
  local function code(to)
    if to >= from then
      tokens[#tokens + 1] = { code = text:sub(from, to) }
    end
  end
  ---The position after the long bracket that closes `level` `=` signs, from `at`.
  local function long_end(at, level)
    local close = text:find("]" .. level .. "]", at, true)
    return close and close + #level + 2 or #text + 1, close and close - 1 or #text
  end
  while i <= #text do
    local c = text:sub(i, i)
    if text:sub(i, i + 1) == "--" then
      code(i - 1)
      local level = text:match("^%[(=*)%[", i + 2)
      if level then
        i = long_end(i + #level + 4, level)
      else
        i = (text:find("\n", i, true) or #text) + 1
      end
      from = i
    elseif c == '"' or c == "'" then
      code(i - 1)
      local j = i + 1
      while j <= #text and text:sub(j, j) ~= c do
        j = j + (text:sub(j, j) == "\\" and 2 or 1)
      end
      tokens[#tokens + 1] = { string = text:sub(i + 1, j - 1) }
      i, from = j + 1, j + 1
    elseif text:match("^%[=*%[", i) then
      code(i - 1)
      local level = text:match("^%[(=*)%[", i)
      local body = i + #level + 2
      local after, last = long_end(body, level)
      tokens[#tokens + 1] = { string = text:sub(body, last) }
      i, from = after, after
    else
      i = i + 1
    end
  end
  code(#text)
  return tokens
end

---Whether the Lua source `text` has a case named `name`: a key set to a value (`T["name"] =`,
---`["name"] =` in a table), the first string of a row of a `parametrize = { … }` table or
---of a table of cases a loop makes cases of (`local CASES = { … }`), the row `{ "name", …` or
---`{ "name" }`, or the `name` field of such a row (`{ name = "name", …`). The name anywhere
---else (an argument, a table that is not such a row, only part of a longer name, a comment)
---does not count.
---@param text string
---@param name string
---@return boolean
local function has_case(text, name)
  local tokens = lex(text)
  -- One entry per open `{`: whether it opens a table of rows, `parametrize = { … }` or
  -- `local CASES = { … }`.
  local open = {}
  local tail = ""
  for k, token in ipairs(tokens) do
    local code = token.code
    if code then
      for at = 1, #code do
        local c = code:sub(at, at)
        if c == "{" then
          local head = tail .. code:sub(1, at - 1)
          open[#open + 1] = head:match("parametrize%s*=%s*$") ~= nil or head:match("local%s+[%w_]+%s*=%s*$") ~= nil
        elseif c == "}" then
          open[#open] = nil
        end
      end
      tail = tail .. code
    else
      tail = ""
    end
    if token.string == name then
      local before = vim.trim((tokens[k - 1] or {}).code or "")
      local after = (tokens[k + 1] or {}).code or ""
      local key = vim.endswith(before, "[") and after:match("^%s*%]%s*=") and not after:match("^%s*%]%s*==")
      local row = vim.endswith(before, "{") and open[#open - 1] == true and after:match("^%s*[,}]")
      local named_row = before:match("[{,]%s*name%s*=$") and after:match("^%s*[,}]")
      if key or row or named_row then
        return true
      end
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
    if type(reason) ~= "string" then
      return "has a `reason` that is not a string"
    end
    return vim.trim(reason) == "" and "has an empty `reason`" or nil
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

T["each entry"]["names a case by its key or parametrize row only"] = MiniTest.new_set({
  parametrize = {
    { "double quotes", 'T["a case"] = function() end', true },
    { "single quotes", "T['a case'] = function() end", true },
    { "long brackets", "T[ [[a case]] ] = function() end", true },
    { "a nested key", 'T["set"]["a case"] = function() end', true },
    { "a key in a set", 'local set = MiniTest.new_set({ ["a case"] = function() end })', true },
    { "a parametrize row", 'parametrize = { { "a case", 1 } }', true },
    { "a parametrize row on lines", 'parametrize = {\n  {\n    "a case",\n    1,\n  },\n}', true },
    { "after a comment line", '-- a case\nT["a case"] = function() end', true },
    { "after a block comment", '--[[ a case ]] T["a case"] = function() end', true },
    { "after -- in a string", 'local s = "--"; T["a case"] = function() end', true },
    { "only in a longer name", 'T["a case of mine"] = function() end', false },
    { "only in a comment", "-- see a case\nlocal x = 1", false },
    { "quoted in a comment", '-- T["a case"] was here\nlocal x = 1', false },
    { "quoted in a block comment", '--[[\nT["a case"] = 1\n]]\nlocal x = 1', false },
    { "quoted in a level block comment", '--[==[\nT["a case"] = 1 ]]\n]==]\nlocal x = 1', false },
    { "an eq() argument", 'eq(x, "a case")', false },
    { "the first eq() argument", 'eq("a case", x)', false },
    { "a compared key", 'if t["a case"] == 1 then end', false },
    { "a read key", 'local x = t["a case"]', false },
    { "a later row string", 'parametrize = { { "first", "a case" } }', false },
    { "a row with no other value", 'parametrize = { { "first" }, { "a case" } }', true },
    { "a later parametrize row", 'parametrize = {\n  { "first", 1 },\n  -- {\n  { "a case", 2 },\n}', true },
    { "a table eq() argument", 'eq(x, { "a case", 1 })', false },
    { "a table in a row", 'parametrize = { { "first", { "a case", 1 } } }', false },
    { "a table after parametrize", 'parametrize = { { "first" } }\neq(x, { "a case" })', false },
    { "a row of a local table", 'local CASES = {\n  { "first", 1 },\n  { "a case", 2 },\n}', true },
    { "a local table, not a row", 'local x = { "a case", 1 }', false },
    { "a row's name field", 'local cases = { { name = "a case", x = 1 } }', true },
    { "another field", 'local cases = { { name = "first", title = "a case" } }', false },
    { "bare", "local a case = 1", false },
  },
})

T["each entry"]["names a case by its key or parametrize row only"]["%s"] = function(_, text, want)
  eq(has_case(text, "a case"), want)
end

T["each entry"]["is reported when its case is only in a longer name, a comment or an argument"] = function()
  local file = vim.fn.tempname() .. ".lua"
  vim.fn.writefile({ "-- a case", 'T["a case of mine"] = function() end', 'eq(x, "a case")' }, file)
  local problem = check_entry({ case = file .. ": a case", note = "lower level because it is a test" })
  vim.fn.delete(file)
  eq(problem, ("names a case %s does not have: %q"):format(file, "a case"))
end

T["each entry"]["is reported when its reason is not a string"] = function()
  eq(check_entry({ reason = 1 }), "has a `reason` that is not a string")
  eq(check_entry({ reason = " " }), "has an empty `reason`")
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
