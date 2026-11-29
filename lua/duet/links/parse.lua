---@brief Parsing `path:line` references in text (pure): the tokens a line holds, their
--- location suffixes and prefixes, and `file://` URIs. Part of |duet-links|.

local M = {}

---@class duet.Link
---@field path string the path as written, without a leading `@`; `~` is expanded by resolve()
---@field line? integer 1-based line
---@field end_line? integer last line of a range
---@field col? integer 1-based column
---@field s integer 1-based byte column where the reference starts in the text
---@field e integer 1-based byte column where it ends (inclusive)
---@field row? integer 1-based buffer row, set by the buffer functions
---@field abs? string absolute path, set once resolved
---@field tail? { row: integer, s: integer, e: integer } the part of a reference wrapped
---onto the next row; `s` and `e` then end the part on `row`

-- Parsing --------------------------------------------------------------------

-- Characters that end a token. Any 3-byte UTF-8 sequence starting with 0xE2 (U+2000 to
-- U+2FFF: punctuation, arrows, box drawing, shapes, dingbats such as "⏺ ⎿ │ ● … ’") and
-- U+00A0 also end one; they are blanked in a copy of the line so byte columns stay put.
local TOKEN = "()([^%s\"'`%(%)%[%]{}<>,;|]+)()"

---@param line string
---@return string
local function blank_symbols(line)
  return (line:gsub("\226[\128-\191][\128-\191]", "   "):gsub("\194\160", "  "))
end

-- Location suffixes, tried in order. Each returns path, line, end_line, col.
local SUFFIXES = {
  function(t)
    local p, l, e = t:match("^(.-)#L(%d+)%-L?(%d+)$")
    return p, l, e, nil
  end,
  function(t)
    local p, l, c = t:match("^(.-)#L(%d+)C(%d+)$")
    return p, l, nil, c
  end,
  function(t)
    local p, l = t:match("^(.-)#L(%d+)$")
    return p, l, nil, nil
  end,
  function(t)
    local p, l, e = t:match("^(.-):L?(%d+)%-L?(%d+)$")
    return p, l, e, nil
  end,
  function(t)
    local p, l, c = t:match("^(.-):L?(%d+):(%d+)$")
    return p, l, nil, c
  end,
  function(t)
    local p, l = t:match("^(.-):L?(%d+)$")
    return p, l, nil, nil
  end,
}

-- Locations followed by more text, as grep and ripgrep print matches: `a.lua:12:text`,
-- `a.lua:12:5:text`. Tried when no suffix matches the whole token.
local PREFIXES = { "^(.-):(%d+):(%d+):()", "^(.-):(%d+):()" }

---Split a reference like `a.lua:10-20` into its path and location.
---@param token string
---@return string path
---@return integer|nil line
---@return integer|nil end_line
---@return integer|nil col
---@return integer used bytes of `token` the reference takes, up to its location
local function split_location(token)
  for _, try in ipairs(SUFFIXES) do
    local p, l, e, c = try(token)
    if p and p ~= "" then
      return p, tonumber(l), tonumber(e), tonumber(c), #token
    end
  end
  for _, pattern in ipairs(PREFIXES) do
    local p, l, c, after = token:match(pattern)
    if after == nil then
      c, after = nil, c
    end
    if p and p ~= "" then
      -- The reference ends before the colon that starts the text.
      return p, tonumber(l), nil, tonumber(c), after - 2
    end
  end
  return token, nil, nil, nil, #token
end

---The path of a `file://` URI, still percent-encoded, or nil if `token` is not one.
---Decode it after splitting off the location: a `%23` is part of the name, not a `#`.
---@param token string
---@return string|nil
local function file_uri_path(token)
  return token:match("^file://[^/]*(/.*)$")
end

---Whether `path` looks enough like a file to be worth resolving.
---@param path string
---@param marked boolean written with `@` or in backticks
---@param located boolean followed by a line number
---@return boolean
local function plausible(path, marked, located)
  if not path:find("%a") then
    return false -- "10:30", "..", "/"
  end
  if marked or located then
    return true
  end
  return path:find("/") ~= nil or path:find("%.[%w_-]*%a[%w_-]*$") ~= nil
end

---Parse one reference without surrounding text: a path with an optional location, or a
---`file://` URI. Other URLs give nil.
---@param token string
---@param marked? boolean written with `@` or in backticks: bare names count
---@return { path: string, line?: integer, end_line?: integer, col?: integer }|nil
---@return integer|nil used bytes of `token` the reference takes: less than all of it for
---grep output such as `a.lua:12:text`
function M.parse_ref(token, marked)
  local length = #token
  local uri_path = file_uri_path(token)
  if uri_path then
    token = uri_path
    marked = true
  end
  local path, line, end_line, col, used = split_location(token)
  if uri_path then
    path, used = vim.uri_decode(path), length
  elseif path:find("://", 1, true) then
    return nil -- a URL
  end
  if not plausible(path, marked == true, line ~= nil) then
    return nil
  end
  if end_line and line and end_line < line then
    line, end_line = end_line, line
  end
  if end_line == line then
    end_line = nil
  end
  return { path = path, line = line, end_line = end_line, col = col }, used
end

---A grep or ripgrep context line, `a.lua-12-text`: the path before the first `-N-` that
---looks like a file and exists. Hyphens are common in names (`my-file-12-notes.md`), so
---this is only tried when the whole token is not a file, and a bare name without an
---extension or `/` does not count.
---@param token string
---@param exists fun(path: string): boolean
---@return { path: string, line: integer }|nil
---@return integer|nil used bytes of `token` the reference takes, up to its line number
local function context_ref(token, exists)
  local init = 1
  while true do
    local s, e, num = token:find("%-(%d+)%-", init)
    if not s then
      return nil
    end
    local path = token:sub(1, s - 1)
    if path ~= "" and not path:find("://", 1, true) and plausible(path, false, false) and exists(path) then
      return { path = path, line = tonumber(num) }, e - 1
    end
    init = s + 1
  end
end

---@class duet.links.ParseOpts
---@field exists? fun(path: string): boolean whether a path is a file; with it, grep
---context lines (`a.lua-12-text`) are recognized too

---Find the file references in a line of text, e.g. `lua/duet/init.lua:10`,
---`a.go:12:3`, `a.lua:L10-L20`, `a.lua#L10`, `@a.lua (lines 3-5)`, `` `Makefile` ``,
---`File "a.py", line 10` or `file:///abs/a.lua#L3`. URLs are skipped. Candidates are not
---checked against the filesystem (see resolve()), except through `opts.exists`.
---@param line string
---@param opts? duet.links.ParseOpts
---@return duet.Link[] links in order of appearance
function M.parse(line, opts)
  local exists = opts and opts.exists
  local links = {}
  local scan = blank_symbols(line)
  local last_e = 0
  for s, raw, after in scan:gmatch(TOKEN) do
    local e = after - 1
    if s > last_e then
      -- Strip punctuation around the reference; `@` marks one.
      local lead = raw:match("^%**@?%**")
      local trimmed = raw:sub(#lead + 1)
      local trail = trimmed:match("[.,:;!?*]*$")
      trimmed = trimmed:sub(1, #trimmed - #trail)
      local ts, te = s + #lead, e - #trail
      local at = lead:find("@", 1, true) ~= nil
      local backticked = line:sub(ts - 1, ts - 1) == "`" and line:sub(te + 1, te + 1) == "`"
      local ref, used
      if trimmed ~= "" then
        ref, used = M.parse_ref(trimmed, at or backticked)
        if exists and not (ref and exists(ref.path)) then
          local context, context_used = context_ref(trimmed, exists)
          if context then
            ref, used = context, context_used
          end
        end
      end
      if ref and used and used < #trimmed then
        te = ts + used - 1 -- `a.lua:12:text`: the text after the location is not part of it
      end
      if ref then
        -- A location written after the path: `@a.lua (lines 3-5)`, `"a.py", line 10`.
        local rest = line:sub(te + 1)
        local l1, l2, phrase_end
        local p_start, p_end, a, b = rest:find("^ %(lines? (%d+)%-?(%d*)%)")
        if not p_start then
          p_start, p_end, a = rest:find("^[\"']?,%s*line%s+(%d+)")
        end
        if p_start and not ref.line then
          l1, l2, phrase_end = tonumber(a), tonumber(b), te + p_end
          if l2 and l2 < l1 then
            l1, l2 = l2, l1
          end
          ref.line = l1
          if l2 and l2 > l1 then
            ref.end_line = l2
          end
        end
        links[#links + 1] = {
          path = ref.path,
          line = ref.line,
          end_line = ref.end_line,
          col = ref.col,
          s = at and (s + lead:find("@", 1, true) - 1) or ts,
          e = phrase_end or te,
        }
        last_e = phrase_end or te
      end
    end
  end
  return links
end

return M
