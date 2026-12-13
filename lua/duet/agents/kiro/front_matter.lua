---@brief The front matter of a Kiro Markdown agent: YAML, a strict subset of it. Pure.
--- A Markdown agent (https://kiro.dev/docs/custom-agents/configuration-reference/) starts with a
--- `---` line, then YAML up to the next `---` (or `...`) line, then the prompt. M.split() cuts
--- the file there; M.parse() reads the YAML into Lua values for the agent's JSON: an object as a
--- table (an empty one `vim.empty_dict()`), a list as a list (an empty one `{}`), `null` as
--- `vim.NIL`. The subset, enough for an agent's fields:
--- - block mappings (`key: value`, nested by indentation of spaces) and block sequences
---   (`- item`, `- key: value` starting a mapping item, nested; a sequence may be a key's value
---   at the key's own indentation);
--- - flow sequences `[a, "b"]` and flow mappings `{a: 1, "b": [x]}`, nested, each on one line;
--- - plain scalars, `'single'` (`''` is a quote) and `"double"` quoted strings (escapes
---   `\" \\ \/ \n \t \r \0 \a \b \e \f \v \<space> \xXX \uXXXX \UXXXXXXXX`), booleans
---   (`true`, `True`, `TRUE`, the same for false), null (`null`, `Null`, `NULL`, `~`, nothing),
---   integers and floats in decimal;
--- - block scalars, `|` (literal) and `>` (folded), with `-`/`+` chomping and an indentation
---   digit, for multi-line text;
--- - `#` comments: a whole line, or after a space outside quotes.
--- Anything else is an error, `line N: <why>`, never a guess: anchors (`&`), aliases (`*`), tags
--- (`!`), complex keys (`? `), directives, a second document, a tab in indentation, a duplicate
--- key, a multi-line plain or flow value, and a top level that is not a mapping.

local M = {}

-- What starts a parse error that fail() throws, so M.parse() tells it from a bug.
local PARSE_ERROR = "front_matter: "

---@class (private) duet.kiro.YamlLine
---@field n integer its number in the file
---@field raw string
---@field indent? integer its leading spaces, once peeked (a sequence item's content rewrites it)
---@field text? string the line without its indentation, once peeked

---Throw a parse error at line `n`, caught by M.parse().
---@param n integer
---@param why string
local function fail(n, why)
  error(PARSE_ERROR .. ("line %d: %s"):format(n, why), 0)
end

local ESCAPES = {
  ['"'] = '"',
  ["\\"] = "\\",
  ["/"] = "/",
  [" "] = " ",
  ["\t"] = "\t",
  ["0"] = "\0",
  a = "\a",
  b = "\b",
  e = "\27",
  f = "\f",
  n = "\n",
  r = "\r",
  t = "\t",
  v = "\v",
}

local HEX_LENGTHS = { x = 2, u = 4, U = 8 }

---The UTF-8 bytes of code point `cp`, or nil for a surrogate or one past U+10FFFF.
---@param cp integer
---@return string|nil
local function utf8_char(cp)
  if cp >= 0xD800 and cp <= 0xDFFF or cp > 0x10FFFF then
    return nil
  end
  if cp < 0x80 then
    return string.char(cp)
  elseif cp < 0x800 then
    return string.char(0xC0 + math.floor(cp / 0x40), 0x80 + cp % 0x40)
  elseif cp < 0x10000 then
    return string.char(0xE0 + math.floor(cp / 0x1000), 0x80 + math.floor(cp / 0x40) % 0x40, 0x80 + cp % 0x40)
  end
  return string.char(
    0xF0 + math.floor(cp / 0x40000),
    0x80 + math.floor(cp / 0x1000) % 0x40,
    0x80 + math.floor(cp / 0x40) % 0x40,
    0x80 + cp % 0x40
  )
end

---The double-quoted string that starts at `s[pos]` (a `"`).
---@param s string
---@param pos integer
---@param n integer the line number, for errors
---@return string value
---@return integer next the position after the closing quote
local function double_quoted(s, pos, n)
  local out = {}
  local i = pos + 1
  while true do
    local c = s:sub(i, i)
    if c == "" then
      fail(n, "a double-quoted string is not closed on its line")
    elseif c == '"' then
      return table.concat(out), i + 1
    elseif c ~= "\\" then
      out[#out + 1] = c
      i = i + 1
    else
      local e = s:sub(i + 1, i + 1)
      local len = HEX_LENGTHS[e]
      if ESCAPES[e] then
        out[#out + 1] = ESCAPES[e]
        i = i + 2
      elseif len then
        local hex = s:sub(i + 2, i + 1 + len)
        local char = #hex == len and hex:match("^%x+$") and utf8_char(tonumber(hex, 16))
        if not char then
          fail(n, ("a bad escape \\%s%s"):format(e, hex))
        end
        out[#out + 1] = char
        i = i + 2 + len
      else
        fail(n, ("an unknown escape \\%s"):format(e))
      end
    end
  end
end

---The single-quoted string that starts at `s[pos]` (a `'`).
---@param s string
---@param pos integer
---@param n integer the line number, for errors
---@return string value
---@return integer next the position after the closing quote
local function single_quoted(s, pos, n)
  local out = {}
  local i = pos + 1
  while true do
    local j = s:find("'", i, true)
    if not j then
      fail(n, "a single-quoted string is not closed on its line")
    end
    ---@cast j integer
    out[#out + 1] = s:sub(i, j - 1)
    if s:sub(j + 1, j + 1) ~= "'" then
      return table.concat(out), j + 1
    end
    out[#out + 1] = "'"
    i = j + 2
  end
end

---Check the first character of a plain scalar or key: none that starts what the subset lacks.
---@param text string
---@param n integer
local function check_plain(text, n)
  local c = text:sub(1, 1)
  if c == "&" or c == "*" or c == "!" then
    fail(n, "anchors, aliases and tags are not supported")
  elseif c == "%" or c == "@" or c == "`" then
    fail(n, ("a plain value cannot start with '%s'"):format(c))
  elseif c == "?" and (text == "?" or text:match("^%?%s")) then
    fail(n, "complex keys ('? ') are not supported")
  elseif c == "-" and (text == "-" or text:match("^%-%s")) then
    fail(n, "a sequence is not allowed here")
  elseif c == "|" or c == ">" then
    fail(n, ("'%s' starts a block scalar only as a whole value"):format(c))
  end
end

---The value of a plain scalar: a boolean, null, a decimal number, else the text.
---@param text string trimmed, not empty
---@return any
local function resolve(text)
  if text == "true" or text == "True" or text == "TRUE" then
    return true
  elseif text == "false" or text == "False" or text == "FALSE" then
    return false
  elseif text == "null" or text == "Null" or text == "NULL" or text == "~" then
    return vim.NIL
  end
  if text:match("^[-+]?%d+$") or text:match("^[-+]?%d*%.?%d+[eE][-+]?%d+$") or text:match("^[-+]?%d*%.%d*$") then
    local number = tonumber(text)
    if number then
      return number
    end
  end
  return text
end

---Index of the first character after spaces from `i`.
---@param s string
---@param i integer
---@return integer
local function skip_spaces(s, i)
  return (s:find("[^ \t]", i) or #s + 1)
end

local flow_value

---A plain scalar in a flow collection, from `s[i]`: up to `,`, `[`, `]`, `{`, `}`, a `:` that
---ends a key, or a comment.
---@param s string
---@param i integer
---@param n integer
---@param key? boolean it is a flow mapping's key: it ends at a `:` too
---@return string text trimmed
---@return integer next
local function flow_plain(s, i, n, key)
  local j = i
  while j <= #s do
    local c = s:sub(j, j)
    if c:match("[,%[%]{}]") then
      break
    elseif c == "#" and s:sub(j - 1, j - 1):match("%s") then
      break
    elseif c == ":" and (key or s:sub(j + 1, j + 1):match("^[%s,%]}]?$")) then
      if not key then
        fail(n, "a mapping value is not allowed here")
      end
      break
    end
    j = j + 1
  end
  local text = vim.trim(s:sub(i, j - 1))
  if text == "" then
    fail(n, "an empty value in a flow collection")
  end
  check_plain(text, n)
  return text, j
end

---A flow collection, `[…]` or `{…}`, that starts at `s[pos]`, on this line.
---@param s string
---@param pos integer
---@param n integer
---@return table value
---@return integer next
local function flow(s, pos, n)
  local open = s:sub(pos, pos)
  local close = open == "[" and "]" or "}"
  local out = {}
  local i = pos + 1
  while true do
    i = skip_spaces(s, i)
    local c = s:sub(i, i)
    if c == "" or c == "#" then
      fail(n, "a flow collection is not closed on its line")
    elseif c == close then
      i = i + 1
      break
    elseif c == "," then
      fail(n, "an empty entry in a flow collection")
    end
    if open == "[" then
      out[#out + 1], i = flow_value(s, i, n)
    else
      local key
      if c == '"' then
        key, i = double_quoted(s, i, n)
      elseif c == "'" then
        key, i = single_quoted(s, i, n)
      else
        key, i = flow_plain(s, i, n, true)
      end
      if out[key] ~= nil then
        fail(n, ("a duplicate key '%s'"):format(key))
      end
      i = skip_spaces(s, i)
      local value = vim.NIL
      if s:sub(i, i) == ":" then
        i = skip_spaces(s, i + 1)
        local next_c = s:sub(i, i)
        if next_c ~= "," and next_c ~= close then
          value, i = flow_value(s, i, n)
        end
      end
      out[key] = value
    end
    i = skip_spaces(s, i)
    c = s:sub(i, i)
    if c == "," then
      i = i + 1
    elseif c == "" or c == "#" then
      fail(n, "a flow collection is not closed on its line")
    elseif c ~= close then
      fail(n, ("expected ',' or '%s' in a flow collection"):format(close))
    end
  end
  if open == "{" and next(out) == nil then
    out = vim.empty_dict()
  end
  return out, i
end

---A value in a flow collection, from `s[i]`.
---@param s string
---@param i integer
---@param n integer
---@return any value
---@return integer next
function flow_value(s, i, n)
  local c = s:sub(i, i)
  if c == '"' then
    return double_quoted(s, i, n)
  elseif c == "'" then
    return single_quoted(s, i, n)
  elseif c == "[" or c == "{" then
    return flow(s, i, n)
  end
  local text, j = flow_plain(s, i, n)
  return resolve(text), j
end

---Check that what follows a quoted string or a flow collection is only spaces or a comment.
---@param s string
---@param i integer
---@param n integer
local function check_end(s, i, n)
  local rest = s:sub(i)
  if not (rest:match("^%s*$") or rest:match("^%s+#")) then
    fail(n, "unexpected text after a value: " .. vim.trim(rest))
  end
end

---A value on the rest of a line in block context: nil when there is none (nothing, or a
---comment), so the value is on the lines below.
---@param text string without leading spaces
---@param n integer
---@return any
local function inline(text, n)
  local c = text:sub(1, 1)
  if c == "" or c == "#" then
    return nil
  end
  local value, i
  if c == '"' then
    value, i = double_quoted(text, 1, n)
  elseif c == "'" then
    value, i = single_quoted(text, 1, n)
  elseif c == "[" or c == "{" then
    value, i = flow(text, 1, n)
  else
    local plain = vim.trim((text:gsub("%s+#.*$", "")))
    check_plain(plain, n)
    if plain:find(":%s") or plain:sub(-1) == ":" then
      fail(n, "a mapping value is not allowed here")
    end
    return resolve(plain)
  end
  check_end(text, i, n)
  return value
end

---Whether a line's text is a block sequence item.
---@param text string
---@return boolean
local function is_item(text)
  return text == "-" or text:match("^%- ") ~= nil
end

---Split `key: rest` (a block mapping entry); nil when the text is no such entry.
---@param text string
---@param n integer
---@return string|nil key
---@return string|nil rest the text after the `:`
local function split_key(text, n)
  if text == "?" or text:match("^%?%s") then
    fail(n, "complex keys ('? ') are not supported")
  end
  local c = text:sub(1, 1)
  if c == '"' or c == "'" then
    local key, i = (c == '"' and double_quoted or single_quoted)(text, 1, n)
    local _, colon = text:find("^[ \t]*:", i)
    if not colon then
      return nil
    end
    local after = text:sub(colon + 1, colon + 1)
    if after ~= "" and not after:match("%s") then
      return nil
    end
    return key, text:sub(colon + 1)
  elseif c == "[" or c == "{" then
    return nil
  end
  local comment = text:find("%s#")
  local from = 1
  while true do
    local colon = text:find(":", from, true)
    if not colon or (comment and comment < colon) then
      return nil
    end
    local after = text:sub(colon + 1, colon + 1)
    if after == "" or after:match("%s") then
      local key = vim.trim(text:sub(1, colon - 1))
      if key == "" then
        fail(n, "an empty key")
      end
      check_plain(key, n)
      return key, text:sub(colon + 1)
    end
    from = colon + 1
  end
end

---@class (private) duet.kiro.YamlParser
---@field lines duet.kiro.YamlLine[]
---@field pos integer the next line to read
local Parser = {}
Parser.__index = Parser

---The next line with content (blank and comment lines skipped), its indentation measured; nil at
---the end. Does not consume it.
---@return duet.kiro.YamlLine|nil
function Parser:peek()
  while self.pos <= #self.lines do
    local line = self.lines[self.pos]
    if line.text then
      return line
    end
    if not (line.raw:match("^%s*$") or line.raw:match("^%s*#")) then
      local lead = line.raw:match("^[ \t]*")
      if lead:find("\t", 1, true) then
        fail(line.n, "a tab in indentation")
      end
      line.indent, line.text = #lead, line.raw:sub(#lead + 1)
      if line.indent == 0 and (line.text:match("^%-%-%-") or line.text:match("^%.%.%.")) then
        fail(line.n, "a second document is not supported")
      end
      return line
    end
    self.pos = self.pos + 1
  end
  return nil
end

---A block scalar (`|` or `>`) whose header is `header`, in a node indented `indent`; its lines
---start at the current line.
---@param header string
---@param indent integer
---@param n integer the header's line
---@return string
function Parser:block_scalar(header, indent, n)
  local style = header:sub(1, 1)
  local rest = header:sub(2)
  local chomp, explicit = "clip", nil
  for _ = 1, 2 do
    local c = rest:sub(1, 1)
    if c == "-" or c == "+" then
      chomp = c == "-" and "strip" or "keep"
      rest = rest:sub(2)
    elseif c:match("[1-9]") then
      explicit = tonumber(c)
      rest = rest:sub(2)
    end
  end
  if not (rest:match("^%s*$") or rest:match("^%s+#")) then
    fail(n, "unexpected text after a block scalar's indicator")
  end
  local width = explicit and indent + explicit or nil
  local texts = {}
  while self.pos <= #self.lines do
    local raw = self.lines[self.pos].raw
    local lead = #raw:match("^ *")
    if lead == #raw then
      texts[#texts + 1] = ""
    else
      width = width or (lead > indent and lead or nil)
      if not width or lead < width then
        break
      end
      texts[#texts + 1] = raw:sub(width + 1)
    end
    self.pos = self.pos + 1
  end
  local last = #texts
  while last > 0 and texts[last] == "" do
    last = last - 1
  end
  local body
  if style == "|" then
    body = table.concat(texts, "\n", 1, last)
  else
    -- Folded: a line break between two lines of text is a space; one followed by blank lines is
    -- dropped (each blank line is a line break); lines indented more keep theirs.
    local out, prev, blanks = {}, nil, 0
    for i = 1, last do
      local line = texts[i]
      if line == "" then
        blanks = blanks + 1
      else
        local more = line:match("^%s") ~= nil
        if prev == nil then
          out[#out + 1] = ("\n"):rep(blanks)
        elseif prev == "text" and not more then
          out[#out + 1] = blanks == 0 and " " or ("\n"):rep(blanks)
        else
          out[#out + 1] = ("\n"):rep(blanks + 1)
        end
        out[#out + 1] = line
        prev, blanks = more and "more" or "text", 0
      end
    end
    body = table.concat(out)
  end
  if chomp == "strip" or last == 0 and chomp == "clip" then
    return body
  elseif chomp == "clip" then
    return body .. "\n"
  end
  return body .. ("\n"):rep(#texts - last + (last > 0 and 1 or 0))
end

---The value of an entry whose text after the `:` (or `- `) is `rest`, in a node indented
---`indent`: inline, a block scalar, or the block on the lines below.
---@param rest string
---@param indent integer
---@param n integer the entry's line (consumed)
---@param same_indent_items boolean a sequence at `indent` is the value (a mapping's key)
---@return any
function Parser:value(rest, indent, n, same_indent_items)
  rest = rest:gsub("^[ \t]+", "")
  local head = rest:sub(1, 1)
  if head == "|" or head == ">" then
    return self:block_scalar(rest, indent, n)
  end
  local value = inline(rest, n)
  if value ~= nil then
    return value
  end
  local line = self:peek()
  if line and line.indent > indent then
    return self:block(line.indent)
  elseif line and same_indent_items and line.indent == indent and is_item(line.text) then
    return self:sequence(indent)
  end
  return vim.NIL
end

---The block node (a mapping or a sequence) whose first line, the current one, is indented
---`indent`.
---@param indent integer
---@return any
function Parser:block(indent)
  local line = assert(self:peek())
  if is_item(line.text) then
    return self:sequence(indent)
  elseif split_key(line.text, line.n) then
    return self:mapping(indent)
  end
  -- A scalar on a line of its own.
  self.pos = self.pos + 1
  return inline(line.text, line.n)
end

---A block mapping whose entries are indented `indent`.
---@param indent integer
---@return table
function Parser:mapping(indent)
  local out = {}
  while true do
    local line = self:peek()
    if not line or line.indent < indent then
      break
    elseif line.indent > indent then
      fail(line.n, "unexpected indentation")
    elseif is_item(line.text) then
      fail(line.n, "a sequence item where a key was expected")
    end
    local key, rest = split_key(line.text, line.n)
    if not key then
      fail(line.n, "expected 'key: value'")
    end
    ---@cast key string
    ---@cast rest string
    if out[key] ~= nil then
      fail(line.n, ("a duplicate key '%s'"):format(key))
    end
    self.pos = self.pos + 1
    out[key] = self:value(rest, indent, line.n, true)
  end
  if next(out) == nil then
    return vim.empty_dict()
  end
  return out
end

---A block sequence whose items (`- `) are indented `indent`.
---@param indent integer
---@return any[]
function Parser:sequence(indent)
  local out = {}
  while true do
    local line = self:peek()
    if not line or line.indent < indent or (line.indent == indent and not is_item(line.text)) then
      break
    elseif line.indent > indent then
      fail(line.n, "unexpected indentation")
    end
    local spaces = line.text:match("^%-( *)")
    local content = line.text:sub(2 + #spaces)
    if content ~= "" and content:sub(1, 1) ~= "#" and (is_item(content) or split_key(content, line.n)) then
      -- `- key: value` or `- - item`: a node that starts at the content's column.
      line.indent, line.text = indent + 1 + #spaces, content
      out[#out + 1] = self:block(line.indent)
    else
      self.pos = self.pos + 1
      out[#out + 1] = self:value(content, indent, line.n, false)
    end
  end
  return out
end

---Cut a Markdown agent's text into its front matter and its body (the prompt). No front matter
---(the text does not start with a `---` line): nil and the whole text.
---@param text string
---@return string|nil yaml the lines between the `---` lines
---@return string|nil body the rest, nil with an error
---@return string|nil err the front matter is not closed
function M.split(text)
  text = text:gsub("^\239\187\191", ""):gsub("\r\n", "\n")
  local lines = vim.split(text, "\n", { plain = true })
  if not lines[1]:match("^%-%-%-%s*$") then
    return nil, text
  end
  for i = 2, #lines do
    if lines[i]:match("^%-%-%-%s*$") or lines[i]:match("^%.%.%.%s*$") then
      return table.concat(lines, "\n", 2, i - 1), table.concat(lines, "\n", i + 1)
    end
  end
  return nil, nil, "line 1: the front matter has no closing '---'"
end

---Parse front matter YAML (the subset in the header) into a table.
---@param yaml string
---@param offset? integer the line number before its first line, for errors (default 0)
---@return table|nil value a mapping
---@return string|nil err `line N: <why>`
function M.parse(yaml, offset)
  local lines = {}
  for i, raw in ipairs(vim.split(yaml, "\n", { plain = true })) do
    lines[i] = { n = i + (offset or 0), raw = raw }
  end
  local parser = setmetatable({ lines = lines, pos = 1 }, Parser)
  local ok, result = pcall(function()
    local first = parser:peek()
    if not first then
      return vim.empty_dict()
    end
    if is_item(first.text) or not split_key(first.text, first.n) then
      fail(first.n, "the front matter must be a mapping of keys to values")
    end
    local out = parser:mapping(first.indent)
    local rest = parser:peek()
    if rest then
      fail(rest.n, "unexpected indentation")
    end
    return out
  end)
  if ok then
    return result
  end
  local err = tostring(result)
  if vim.startswith(err, PARSE_ERROR) then
    return nil, err:sub(#PARSE_ERROR + 1)
  end
  return nil, err
end

return M
