---@brief Finding references in terminal rows (pure, given `resolve` and `is_file`),
--- joining those a TUI wrapped onto the next row. Part of |duet-links|.

local parse = require("duet.links.parse").parse

local M = {}

-- A row this many cells short of the terminal's width still counts as full when the TUI
-- wrapped it: Claude Code breaks its prompt one cell early.
local WRAP_SLACK = 1

---@class duet.links.FindOpts
---@field resolve fun(path: string): string|nil the absolute path a link's path refers to
---@field is_file? fun(abs: string): boolean whether a resolved path is a regular file, for
---grep context lines (default: asks the filesystem)
---@field first? integer buffer row of `lines[1]` (default 1)
---@field width? integer the terminal's width in cells; without it, no lines are joined
---@field memo? fun(row: integer, key: string): duet.links.Memo where to keep what `resolve`
---and `is_file` gave for the paths of a row, by its buffer row and its text (`key`; for a
---row joined with the next one, both texts with a newline between them). Without it, one
---memo serves the call.

---@class duet.links.Memo what `resolve` and `is_file` gave, by path and by absolute path
---@field paths table<string, string|false>
---@field files table<string, boolean>

---@param abs string
---@return boolean
local function is_file(abs)
  local stat = vim.uv.fs_stat(abs)
  return stat ~= nil and stat.type == "file"
end

---Whether row `head`, without its trailing spaces, may go on in the next row: it fills
---the terminal's width, but is not wider (rows from before the terminal was narrowed).
---@param head string
---@param width? integer
---@return boolean
local function may_wrap(head, width)
  if not width or head == "" then
    return false
  end
  local cells = vim.fn.strdisplaywidth(head)
  return cells <= width and cells >= width - WRAP_SLACK
end

---Whether `token`, the joined text of a reference across a full row `head` and the next
---row, was one word wrapped rather than two. With no indent, the terminal wrapped the
---line, which it does mid-text, so the row must fill the width: one cell short only when
---the next row starts with a wide character, which did not fit in the last cell. A row
---that fills the width and then ends is indistinguishable from it. An indent means a TUI
---wrapped it: that breaks at a space unless the word is too wide for a row, so the
---reference must be.
---@param head string
---@param indent string
---@param rest string the next row after its indent
---@param token string
---@param width integer
---@return boolean
local function one_word(head, indent, rest, token, width)
  if indent == " " then
    return false -- text the terminal wrapped, not an indent: TUIs indent by two or more
  end
  if indent == "" then
    local cells = vim.fn.strdisplaywidth(head)
    return cells == width or (cells == width - 1 and vim.fn.strdisplaywidth(vim.fn.strcharpart(rest, 0, 1)) == 2)
  end
  return vim.fn.strdisplaywidth(token) > width - vim.fn.strdisplaywidth(indent)
end

---The links in `lines` (buffer rows from `opts.first`) that resolve, with `row` and `abs`,
---in order. A reference wrapped at the terminal's width (libvterm wraps long lines, and a
---TUI such as Claude Code wraps its text and indents what follows) is found by joining a
---full row with the next one, without its indent. Joined, it counts only if it resolves;
---its part on the next row is in `tail`.
---@param lines string[]
---@param opts duet.links.FindOpts
---@return duet.Link[]
function M.find(lines, opts)
  local first = opts.first or 1
  local shared = { paths = {}, files = {} }
  -- The memo in use: that of the row being parsed.
  local memo = shared
  local function use(row, key)
    memo = opts.memo and opts.memo(row, key) or shared
  end
  -- A path another row of this call looked up is not looked up again.
  local function resolve(path)
    if memo.paths[path] == nil then
      if shared.paths[path] == nil then
        shared.paths[path] = opts.resolve(path) or false
      end
      memo.paths[path] = shared.paths[path]
    end
    return memo.paths[path] or nil
  end
  local parse_opts = {
    exists = function(path)
      local abs = resolve(path)
      if abs and memo.files[abs] == nil then
        if shared.files[abs] == nil then
          shared.files[abs] = (opts.is_file or is_file)(abs)
        end
        memo.files[abs] = shared.files[abs]
      end
      return abs ~= nil and memo.files[abs]
    end,
  }
  ---@type duet.Link[][]
  local rows = {}
  for i, text in ipairs(lines) do
    rows[i] = {}
    use(first + i - 1, text)
    for _, link in ipairs(parse(text, parse_opts)) do
      link.abs = resolve(link.path)
      if link.abs then
        link.row = first + i - 1
        table.insert(rows[i], link)
      end
    end
  end
  -- A TUI pads the rows it draws with spaces, which the terminal keeps in the buffer.
  local trimmed = vim.tbl_map(function(text)
    return (text:gsub("%s+$", ""))
  end, lines)
  for i = 1, #lines - 1 do
    local head = trimmed[i]
    local indent, rest = trimmed[i + 1]:match("^(%s*)(.*)$")
    if rest ~= "" and may_wrap(head, opts.width) then
      local joined = head .. rest
      use(first + i - 1, lines[i] .. "\n" .. lines[i + 1])
      for _, link in ipairs(parse(joined, parse_opts)) do
        local abs = link.s <= #head
          and link.e > #head
          and one_word(head, indent, rest, joined:sub(link.s, link.e), opts.width)
          and resolve(link.path)
        local tail_e = link.e - #head + #indent
        -- A tail that fills its row too may go on in a third row: not recognized.
        local cut = tail_e == #trimmed[i + 1] and lines[i + 2] ~= nil and may_wrap(trimmed[i + 1], opts.width)
        if abs and not cut then
          -- The parts on each row, found on their own, are replaced by the whole.
          rows[i] = vim.tbl_filter(function(other)
            return other.e < link.s
          end, rows[i])
          rows[i + 1] = vim.tbl_filter(function(other)
            return other.s > tail_e
          end, rows[i + 1])
          link.row, link.e, link.abs = first + i - 1, #head, abs
          link.tail = { row = first + i, s = #indent + 1, e = tail_e }
          table.insert(rows[i], link)
        end
      end
    end
  end
  local found = {}
  for _, row in ipairs(rows) do
    vim.list_extend(found, row)
  end
  return found
end

---Whether a resolved path is a regular file (the default `is_file` of find()).
---@type fun(abs: string): boolean
M.is_file = is_file

return M
