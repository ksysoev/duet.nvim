---@brief opencode's config files are JSONC (JSON with comments, read with jsonc-parser and
--- `allowTrailingComma`): strip() turns one into plain JSON, decode() reads it. Pure: no I/O and no
--- other duet modules.

local M = {}

---`text` without its comments (`//` to the end of the line, `/* … */`) and trailing commas (a `,`
---whose next character, past whitespace and comments, is `}` or `]`), all outside strings: a `//`
---in a string (a URL) stays, and a `\"` does not end one. A comment's line breaks stay, so a JSON
---error's line still points at the file's. An unterminated comment runs to the end. Pure.
---@param text string
---@return string
function M.strip(text)
  local out = {}
  -- The index in `out` of a `,` that ends a trailing comma if `}` or `]` comes next.
  local comma
  local i, n = 1, #text
  while i <= n do
    local c = text:sub(i, i)
    local two = text:sub(i, i + 1)
    if c == '"' then
      -- A string, escapes included, to its closing quote (or the end).
      local j = i + 1
      while j <= n do
        local d = text:sub(j, j)
        if d == "\\" then
          j = j + 2
        elseif d == '"' then
          break
        else
          j = j + 1
        end
      end
      out[#out + 1] = text:sub(i, j)
      comma = nil
      i = j + 1
    elseif two == "//" then
      local eol = text:find("\n", i + 2, true) or n + 1
      i = eol
    elseif two == "/*" then
      local close = text:find("*/", i + 2, true)
      local body = text:sub(i + 2, close and close - 1 or n)
      out[#out + 1] = " " .. body:gsub("[^\n]", "")
      i = close and close + 2 or n + 1
    elseif c:find("^%s$") then
      out[#out + 1] = c
      i = i + 1
    else
      if (c == "}" or c == "]") and comma then
        out[comma] = ""
      end
      out[#out + 1] = c
      comma = c == "," and #out or nil
      i = i + 1
    end
  end
  return table.concat(out)
end

---The value of the JSONC `text` (without a UTF-8 BOM; M.strip, then vim.json.decode; an empty
---object for a text of only whitespace and comments), or nil and why it does not parse. Pure.
---@param text string
---@return any value
---@return string|nil err
function M.decode(text)
  local json = M.strip((text:gsub("^\239\187\191", "")))
  -- opencode reads an empty file as an empty config.
  if vim.trim(json) == "" then
    return vim.empty_dict(), nil
  end
  local ok, value = pcall(vim.json.decode, json)
  if not ok then
    return nil, tostring(value)
  end
  return value, nil
end

return M
