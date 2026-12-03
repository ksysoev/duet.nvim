---@brief The revdiff annotation format (pure): format() writes annotations as revdiff's
--- FormatOutput does, byte for byte, and parse() reads them back as revdiff's Parse does.
---
--- A record is a header line and the comment body under it:
--- >
---   ## path/file.go (file-level)
---   ## path/file.go:43 (+)        -- added line, new-file numbering
---   ## path/file.go:43-67 (+)     -- range
---   ## path/file.go:18 (-)        -- removed line, old-file numbering
---   ## path/file.go:18 ( )        -- context line, new-file numbering
--- <
--- Records are separated by a blank line. A body line whose first non-space text is `## `
--- gets one leading space, so it cannot be read as a header.
---
--- An annotation can ask instead of instruct (revdiff's rule): is_question() tells one, by
--- rules the caller gives (the `review.questions` option), so this module reads no config.

local M = {}

---@class duet.QuestionRules
---@field contains? string[] text anywhere in the annotation (case-insensitive, plain)
---@field starts_with? string[] words at its start (case-insensitive), followed by a non-word character or the end

---@class duet.AnnotationRecord
---@field file string path relative to the repo root, as shown in the header
---@field file_level boolean
---@field side? duet.Side nil for a file-level record
---@field start_line? integer nil for a file-level record
---@field end_line? integer end of a range; nil when there is none
---@field text string the comment body, without the record's trailing newline

---@class duet.FormatOpts
---@field header? string written before the records, followed by a blank line
---@field footer? string written after the records, on a line of its own

-- Side order for records on the same line. revdiff leaves it undefined; this keeps
-- format() deterministic.
local SIDE_ORDER = { ["-"] = 1, [" "] = 2, ["+"] = 3 }

local HEADER_PREFIX = "## "

-- The type suffixes a header ends with, and the type each one gives.
local TYPES = {
  { suffix = " (file-level)", type = "file-level" },
  { suffix = " (+)", type = "+" },
  { suffix = " (-)", type = "-" },
  { suffix = " ( )", type = " " },
}

---Whether `a` sorts before `b` in byte order (Lua's `<` on strings follows the locale).
---@param a string
---@param b string
---@return boolean
local function byte_less(a, b)
  for i = 1, math.min(#a, #b) do
    local x, y = a:byte(i), b:byte(i)
    if x ~= y then
      return x < y
    end
  end
  return #a < #b
end

---Whether annotation `a` comes before `b` in the output: files in byte order, in a file
---the file-level record first, then by start line, then by side ("-", " ", "+"), then a
---single line before a range, then by range end.
---@param a duet.AnnotationRecord
---@param b duet.AnnotationRecord
---@return boolean
function M.compare(a, b)
  if a.file ~= b.file then
    return byte_less(a.file, b.file)
  end
  -- A missing file_level is false.
  local a_file, b_file = a.file_level == true, b.file_level == true
  if a_file ~= b_file then
    return a_file
  end
  if a_file then
    return false
  end
  if a.start_line ~= b.start_line then
    return a.start_line < b.start_line
  end
  if a.side ~= b.side then
    return SIDE_ORDER[a.side] < SIDE_ORDER[b.side]
  end
  if a.end_line ~= b.end_line then
    if a.end_line == nil or b.end_line == nil then
      return a.end_line == nil
    end
    return a.end_line < b.end_line
  end
  return false
end

---Sort a copy of `list` with compare(); records that compare equal keep their order.
---@generic T: duet.AnnotationRecord
---@param list T[]
---@return T[]
function M.sorted(list)
  local items = {}
  for i, item in ipairs(list) do
    items[i] = { item = item, index = i }
  end
  table.sort(items, function(x, y)
    if M.compare(x.item, y.item) then
      return true
    end
    if M.compare(y.item, x.item) then
      return false
    end
    return x.index < y.index
  end)
  local out = {}
  for i, entry in ipairs(items) do
    out[i] = entry.item
  end
  return out
end

---Whether a line would read as a record header: its first non-space text is `## `.
---@param line string
---@return boolean
local function header_like(line)
  return line:match("^ *## ") ~= nil
end

---Give one leading space to each body line that would read as a header (revdiff's
---escapeHeaderLines).
---@param text string
---@return string
local function escape(text)
  local lines = vim.split(text, "\n", { plain = true })
  for i, line in ipairs(lines) do
    if header_like(line) then
      lines[i] = " " .. line
    end
  end
  return table.concat(lines, "\n")
end

---@param value any
---@return boolean
local function is_line(value)
  return type(value) == "number" and value >= 1 and value == math.floor(value)
end

---Check an annotation. Throws on a malformed one (a programmer error): lines are 1 or more
---(revdiff writes line 0 as file-level) and a range does not end before it starts.
---@param a duet.AnnotationRecord
local function validate(a)
  assert(type(a) == "table", "format: annotation must be a table")
  assert(type(a.file) == "string" and a.file ~= "", "format: annotation needs a file")
  assert(not a.file:find("[\r\n]"), "format: file must not contain a line break")
  assert(type(a.text) == "string", "format: annotation text must be a string")
  if a.file_level then
    return
  end
  assert(SIDE_ORDER[a.side], ("format: bad side %s"):format(vim.inspect(a.side)))
  assert(is_line(a.start_line), ("format: bad start line %s"):format(vim.inspect(a.start_line)))
  if a.end_line ~= nil then
    assert(
      is_line(a.end_line) and a.end_line >= a.start_line,
      ("format: bad end line %s"):format(vim.inspect(a.end_line))
    )
  end
end

---The header line of a valid annotation.
---@param a duet.AnnotationRecord
---@return string
local function header(a)
  if a.file_level then
    return ("## %s (file-level)"):format(a.file)
  end
  if a.end_line ~= nil then
    return ("## %s:%d-%d (%s)"):format(a.file, a.start_line, a.end_line, a.side)
  end
  return ("## %s:%d (%s)"):format(a.file, a.start_line, a.side)
end

---Write annotations in the revdiff format. Without `opts`, the output is byte-identical to
---revdiff's FormatOutput: records sorted with compare(), each a header, its escaped body and
---a newline, separated by blank lines; no annotations give "".
---Throws on a malformed annotation (a programmer error).
---@param annotations duet.AnnotationRecord[] not changed
---@param opts? duet.FormatOpts
---@return string
function M.format(annotations, opts)
  opts = opts or {}
  -- Before sorting, which would fail on a malformed one with a less useful error.
  for _, a in ipairs(annotations) do
    validate(a)
  end
  local records = {}
  for i, a in ipairs(M.sorted(annotations)) do
    records[i] = header(a) .. "\n" .. escape(a.text) .. "\n"
  end
  local out = table.concat(records, "\n")
  if opts.header then
    out = opts.header .. "\n\n" .. out
  end
  if opts.footer then
    out = out .. "\n" .. opts.footer
  end
  return out
end

---Whether an annotation's text asks a question rather than requests a change: it contains
---one of `rules.contains`, or its trimmed text starts with one of `rules.starts_with`
---followed by a character that is not a letter, digit or `_` (any non-ASCII character counts as a
---letter), or by the end. Both compare
---lowered text; empty entries are ignored.
---@param text string
---@param rules duet.QuestionRules
---@return boolean
function M.is_question(text, rules)
  local lowered = text:lower()
  for _, needle in ipairs(rules.contains or {}) do
    if needle ~= "" and lowered:find(needle:lower(), 1, true) then
      return true
    end
  end
  local trimmed = vim.trim(lowered)
  for _, word in ipairs(rules.starts_with or {}) do
    word = word:lower()
    if word ~= "" and trimmed:sub(1, #word) == word then
      local next_char = trimmed:sub(#word + 1, #word + 1)
      -- A byte of a multibyte character (>= 0x80) is part of the word: "explainé" is not "explain".
      if next_char == "" or not next_char:match("[%w_\128-\255]") then
        return true
      end
    end
  end
  return false
end

---Whether any of the annotations asks a question (is_question()).
---@param annotations { text: string }[]
---@param rules duet.QuestionRules
---@return boolean
function M.has_questions(annotations, rules)
  for _, a in ipairs(annotations) do
    if M.is_question(a.text, rules) then
      return true
    end
  end
  return false
end

---Parse one header line, as revdiff's headerRe does.
---@param line string starts with "## "
---@return duet.AnnotationRecord|nil record with an empty text
---@return string|nil err
local function parse_header(line)
  local rest = line:sub(#HEADER_PREFIX + 1)
  local kind, prefix
  for _, t in ipairs(TYPES) do
    if #rest > #t.suffix and rest:sub(-#t.suffix) == t.suffix then
      kind, prefix = t.type, rest:sub(1, -#t.suffix - 1)
      break
    end
  end
  if not kind then
    return nil, ("format: malformed annotation header: %q"):format(line)
  end
  if kind == "file-level" then
    -- A `:N` or `:N-M` tail stays in the path, as revdiff restores it.
    return { file = prefix, file_level = true, text = "" }
  end
  -- The shortest path that leaves a line number (revdiff's lazy `(.+?)`): a range and a
  -- single line cannot both fit a prefix.
  local file, first, last = prefix:match("^(..-):(%d+)%-(%d+)$")
  if not file then
    file, first = prefix:match("^(..-):(%d+)$")
  end
  if not file then
    return nil, ("format: malformed annotation header line number: %q"):format(line)
  end
  first, last = tonumber(first), last and tonumber(last) or nil
  if first == 0 then
    -- revdiff's model has line 0 for file-level, and writes it so.
    return { file = file, file_level = true, text = "" }
  end
  if last and last < first then
    -- revdiff keeps such a range; it means no range here (an end of 0 is revdiff's none).
    last = nil
  end
  return {
    file = file,
    file_level = false,
    side = kind,
    start_line = first,
    end_line = last,
    text = "",
  }
end

---Remove the wrapping format() wrote for `opts.header` and `opts.footer`.
---@param text string
---@param opts duet.FormatOpts
---@return string|nil text
---@return string|nil err
local function unwrap(text, opts)
  if opts.header then
    local head = opts.header .. "\n\n"
    if text:sub(1, #head) ~= head then
      return nil, "format: the text does not start with the expected header"
    end
    text = text:sub(#head + 1)
  end
  if opts.footer then
    local foot = "\n" .. opts.footer
    if #text < #foot or text:sub(-#foot) ~= foot then
      return nil, "format: the text does not end with the expected footer"
    end
    text = text:sub(1, -#foot - 1)
  end
  return text
end

---Read annotations in the revdiff format, as revdiff's Parse does: records in source order,
---duplicates kept. A trailing "\r" on each line is dropped. A `## ` line that is not a
---header is body text inside a record and an error before the first one; other text before
---the first header is an error too, blank lines are skipped. Each body loses one leading
---space where format() escaped a line, and its one trailing blank line. Empty or blank text
---gives {}.
---@param text string
---@param opts? duet.FormatOpts the header and footer format() was given, removed first
---@return duet.AnnotationRecord[]|nil records
---@return string|nil err starting with "format: "
function M.parse(text, opts)
  local unwrapped, unwrap_err = unwrap(text, opts or {})
  if not unwrapped then
    return nil, unwrap_err
  end
  local lines = vim.split(unwrapped, "\n", { plain = true })
  -- A final newline ends the last line rather than starting another (bufio.ScanLines).
  if lines[#lines] == "" then
    lines[#lines] = nil
  end

  local out, current, body = {}, nil, {}
  local function flush()
    if not current then
      return
    end
    if body[#body] == "" then
      body[#body] = nil
    end
    current.text = table.concat(body, "\n")
    out[#out + 1] = current
    current, body = nil, {}
  end
  local function append(line)
    if line:sub(1, 1) == " " and header_like(line) then
      line = line:sub(2)
    end
    body[#body + 1] = line
  end

  for _, line in ipairs(lines) do
    line = line:gsub("\r$", "")
    if line:sub(1, #HEADER_PREFIX) == HEADER_PREFIX then
      local record, err = parse_header(line)
      if record then
        flush()
        current = record
      elseif not current then
        return nil, err
      else
        append(line)
      end
    elseif not current then
      if vim.trim(line) ~= "" then
        return nil, "format: annotation input has content before any header"
      end
    else
      append(line)
    end
  end
  flush()
  return out
end

return M
