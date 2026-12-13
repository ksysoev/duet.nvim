---@brief UTF-8 for the JSON duet writes. `vim.json.encode` passes invalid UTF-8 through, which is
--- not JSON text, so every writer of JSON either repairs its strings (`repair`, `encode`) or, for
--- a value that must stay byte-exact such as a path, refuses it (`find_invalid`).
---
--- Who repairs: text that may be lossy, such as review comments (duet.review.store) and the MCP
--- protocol's messages (bridge/protocol.lua's `encode`). Who refuses, with an error that names the
--- value: the review store, an annotation on a file whose name is not UTF-8; the Claude adapter's
--- `launch`, an MCP config or settings value that is not (it throws `error(msg, 0)`, which
--- `duet.launch.prepare` reports as `launch: adapter error: …`).
---
--- Pure and without dependencies: the bridge processes (`nvim -l bridge/mcp.lua`) load it too.

local M = {}

local REPLACEMENT = "\239\191\189" -- U+FFFD

---The length of the UTF-8 sequence that `byte` starts, and the range its second byte must be in
---(RFC 3629: no overlong forms, no surrogates, nothing above U+10FFFF); nil for a byte that
---starts none.
---@param byte integer
---@return integer|nil len
---@return integer|nil lo
---@return integer|nil hi
local function sequence(byte)
  if byte >= 0xC2 and byte <= 0xDF then
    return 2, 0x80, 0xBF
  elseif byte == 0xE0 then
    return 3, 0xA0, 0xBF
  elseif byte == 0xED then
    return 3, 0x80, 0x9F
  elseif byte >= 0xE1 and byte <= 0xEF then
    return 3, 0x80, 0xBF
  elseif byte == 0xF0 then
    return 4, 0x90, 0xBF
  elseif byte >= 0xF1 and byte <= 0xF3 then
    return 4, 0x80, 0xBF
  elseif byte == 0xF4 then
    return 4, 0x80, 0x8F
  end
  return nil
end

---`s` as valid UTF-8: each invalid sequence (its longest start that could still begin a valid one,
---else one byte) becomes U+FFFD, as Unicode recommends. Text without a byte above 0x7F costs one
---search, and valid text is returned as it is.
---@param s string
---@return string
function M.repair(s)
  local i = s:find("[\128-\255]")
  if not i then
    return s
  end
  local parts = {}
  local copied = 1 -- the first byte not yet in `parts`
  while i do
    local len, lo, hi = sequence(s:byte(i))
    local after = i + 1 -- the byte after the valid start of a sequence
    if len then
      local byte = s:byte(after)
      if byte and byte >= lo and byte <= hi then
        after = after + 1
        while after < i + len do
          byte = s:byte(after)
          if not byte or byte < 0x80 or byte > 0xBF then
            break
          end
          after = after + 1
        end
      end
    end
    if not len or after ~= i + len then
      parts[#parts + 1] = s:sub(copied, i - 1)
      parts[#parts + 1] = REPLACEMENT
      copied = after
    end
    i = s:find("[\128-\255]", after)
  end
  if copied == 1 then
    return s
  end
  parts[#parts + 1] = s:sub(copied)
  return table.concat(parts)
end

---Whether `s` is valid UTF-8.
---@param s string
---@return boolean
function M.is_valid(s)
  return M.repair(s) == s
end

---A copy of `value` whose strings, keys included, are valid UTF-8 (`M.repair`); tables keep their
---metatables, so an empty object still encodes as `{}`.
---@param value any
---@return any
function M.repair_deep(value)
  if type(value) == "string" then
    return M.repair(value)
  elseif type(value) ~= "table" then
    return value
  end
  local copy = {}
  for k, v in pairs(value) do
    copy[M.repair_deep(k)] = M.repair_deep(v)
  end
  -- debug.getmetatable: the real one, also behind a `__metatable` field.
  return setmetatable(copy, debug.getmetatable(value))
end

---A string in `value` (itself, or a key or value at any depth of a table) that is not valid
---UTF-8, or nil when there is none.
---@param value any
---@return string|nil
function M.find_invalid(value)
  if type(value) == "string" then
    return not M.is_valid(value) and value or nil
  elseif type(value) ~= "table" then
    return nil
  end
  for k, v in pairs(value) do
    local bad = M.find_invalid(k) or M.find_invalid(v)
    if bad then
      return bad
    end
  end
  return nil
end

---`vim.json.encode(value)` with every string, keys included, made valid UTF-8 first
---(`M.repair_deep`), so the text is valid JSON. Throws what `vim.json.encode` throws.
---@param value any
---@return string
function M.encode(value)
  return vim.json.encode(M.repair_deep(value))
end

return M
