---@brief JSON that keeps the order of an object's keys, which vim.json does not. opencode v1's
--- permission rules are ordered (the last that matches wins), so the user's inline config duet
--- merges its own into must come out with each object's keys in the user's order.
---
--- decode() gives what vim.json.decode gives (null is vim.NIL, an empty object vim.empty_dict())
--- and records each object's keys in order on the side. set() and remove() change an object and
--- its order; encode() writes one line of JSON with each object's keys in that order. A table with
--- no recorded order (one duet built) is written as vim.json.encode shapes it, an object's keys
--- sorted. Strings, numbers and keys are written by vim.json.encode, so they read as before: a
--- caller makes sure its strings are valid UTF-8 (duet.utf8). Pure: no I/O and no other duet
--- modules.

local M = {}

-- Each object's keys, in order: the decoded ones and those set() added. Weak keys: an object
-- that is gone takes its order with it.
---@type table<table, string[]>
local orders = setmetatable({}, { __mode = "k" })

---The index of the first character at or after `i` that is not JSON whitespace.
---@param text string
---@param i integer
---@return integer
local function skip(text, i)
  return text:find("[^ \t\r\n]", i) or #text + 1
end

---The end of the JSON string that starts (its opening quote) at `i`: the index of its closing quote.
---@param text string
---@param i integer
---@return integer
local function string_end(text, i)
  local j = i + 1
  while true do
    local c = text:sub(j, j)
    if c == "\\" then
      j = j + 2
    elseif c == '"' or c == "" then
      return j
    else
      j = j + 1
    end
  end
end

---The value at `i` of the JSON `text`, which vim.json.decode has read already (so it is valid),
---and the index after it.
---@param text string
---@param i integer
---@return any value
---@return integer next
local function parse(text, i)
  local c = text:sub(i, i)
  if c == "{" then
    local object, keys = vim.empty_dict(), {}
    orders[object] = keys
    i = skip(text, i + 1)
    if text:sub(i, i) == "}" then
      return object, i + 1
    end
    while true do
      local close = string_end(text, i)
      local key = vim.json.decode(text:sub(i, close))
      i = skip(text, skip(text, close + 1) + 1) -- past the `:`
      local value
      value, i = parse(text, i)
      -- A key given twice keeps its first place and its last value, as JSON.parse does.
      if object[key] == nil then
        keys[#keys + 1] = key
      end
      object[key] = value
      i = skip(text, i)
      local sep = text:sub(i, i)
      i = skip(text, i + 1)
      if sep == "}" then
        return object, i
      end
    end
  elseif c == "[" then
    local list = {}
    i = skip(text, i + 1)
    if text:sub(i, i) == "]" then
      return list, i + 1
    end
    while true do
      local value
      value, i = parse(text, i)
      list[#list + 1] = value
      i = skip(text, i)
      local sep = text:sub(i, i)
      i = skip(text, i + 1)
      if sep == "]" then
        return list, i
      end
    end
  elseif c == '"' then
    local close = string_end(text, i)
    return vim.json.decode(text:sub(i, close)), close + 1
  end
  -- A number, true, false or null: up to the next delimiter.
  local token = text:match("^[^%s,%]}]+", i)
  return vim.json.decode(token), i + #token
end

---The value of the JSON `text`, each object's keys recorded in order, or nil and why it does not
---parse (vim.json.decode's error). Pure.
---@param text string
---@return any value
---@return string|nil err
function M.decode(text)
  local ok, err = pcall(vim.json.decode, text)
  if not ok then
    return nil, tostring(err)
  end
  return (parse(text, skip(text, 1))), nil
end

---Set `object`'s `key` to `value` (not nil): a key it has in its order keeps its place, a new one
---goes last.
---@param object table
---@param key string
---@param value any
function M.set(object, key, value)
  local keys = orders[object]
  if not keys then
    keys = {}
    orders[object] = keys
  end
  if not vim.list_contains(keys, key) then
    keys[#keys + 1] = key
  end
  object[key] = value
end

---Remove `key` from `object`, its place in the order too (a later set() puts it last).
---@param object table
---@param key string
function M.remove(object, key)
  local keys = orders[object]
  if keys then
    for i = #keys, 1, -1 do
      if keys[i] == key then
        table.remove(keys, i)
      end
    end
  end
  object[key] = nil
end

---The keys of `value` in the order to write them: those in its order still there, then the others
---sorted.
---@param value table
---@return string[]
local function object_keys(value)
  local keys, listed = {}, {}
  for _, key in ipairs(orders[value] or {}) do
    if value[key] ~= nil and not listed[key] then
      keys[#keys + 1] = key
      listed[key] = true
    end
  end
  local rest = {}
  for key in pairs(value) do
    if not listed[key] then
      rest[#rest + 1] = key
    end
  end
  table.sort(rest, function(a, b)
    return tostring(a) < tostring(b)
  end)
  return vim.list_extend(keys, rest)
end

---Append the JSON of `value` to `out`.
---@param value any
---@param out string[]
local function write(value, out)
  if type(value) ~= "table" then
    out[#out + 1] = vim.json.encode(value)
    return
  end
  if not orders[value] then
    if next(value) == nil then
      -- `[]`, or `{}` for vim.empty_dict().
      out[#out + 1] = vim.json.encode(value)
      return
    end
    if vim.islist(value) then
      out[#out + 1] = "["
      for i, item in ipairs(value) do
        if i > 1 then
          out[#out + 1] = ","
        end
        write(item, out)
      end
      out[#out + 1] = "]"
      return
    end
  end
  out[#out + 1] = "{"
  for i, key in ipairs(object_keys(value)) do
    out[#out + 1] = (i > 1 and "," or "") .. vim.json.encode(tostring(key)) .. ":"
    write(value[key], out)
  end
  out[#out + 1] = "}"
end

---The JSON text of `value`, on one line: each object's keys in its order (decode(), set()), then
---any others sorted; a table with no order as vim.json.encode shapes it. Pure.
---@param value any
---@return string
function M.encode(value)
  local out = {}
  write(value, out)
  return table.concat(out)
end

return M
