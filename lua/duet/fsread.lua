---@brief Read a regular file as text, and turn text into lines as a buffer reads it. Every file read
--- outside `review/source.lua` goes through here, so the rules live once: never block on a FIFO or a
--- device, say why a read failed without repeating the path, normalize the BOM and CRLF.

local M = {}

local CHUNK = 65536

---Strip luv's trailing `: <path>` from an error message.
---@param err any
---@param path string
---@return string
local function without_path(err, path)
  local msg, suffix = tostring(err), ": " .. path
  return vim.endswith(msg, suffix) and msg:sub(1, -#suffix - 1) or msg
end

---Read the regular file at `path` (symlinks followed) as text, without ever blocking: the file is
---opened O_NONBLOCK and the opened descriptor is checked, so a FIFO is refused instead of waited
---for and a device such as /dev/zero is never read.
---@param path string
---@return string|nil text
---@return string|nil err why, without the path (luv's wording, e.g. "EACCES: permission denied")
---@return "ENOENT"|"EISDIR"|"ENOTFILE"|nil code ENOENT also for ENOTDIR; EISDIR: a directory; ENOTFILE: any other non-regular file
function M.read(path)
  local uv = vim.uv
  local fd, open_err, name = uv.fs_open(path, uv.constants.O_RDONLY + (uv.constants.O_NONBLOCK or 0), 438)
  if not fd then
    local code = (name == "ENOENT" or name == "ENOTDIR") and "ENOENT" or nil
    return nil, without_path(open_err, path), code
  end
  local text, err, code
  local stat, stat_err = uv.fs_fstat(fd)
  if not stat then
    err = without_path(stat_err, path)
  elseif stat.type == "directory" then
    err, code = "is a directory", "EISDIR"
  elseif stat.type ~= "file" then
    err, code = "not a regular file", "ENOTFILE"
  else
    local parts = {}
    while true do
      local chunk, read_err = uv.fs_read(fd, CHUNK, -1)
      if not chunk then
        err = without_path(read_err, path)
        break
      elseif chunk == "" then
        text = table.concat(parts)
        break
      end
      parts[#parts + 1] = chunk
    end
  end
  uv.fs_close(fd)
  return text, err, code
end

---The lines of `text` as a buffer reads them: without a UTF-8 BOM, and without the "\r"s of a
---dos text (every line ends in "\r\n"); a final newline ends the last line.
---@param text string
---@return string[] lines
function M.text_lines(text)
  text = text:gsub("^\239\187\191", "")
  if text:find("\r\n", 1, true) and not text:gsub("\r\n", ""):find("\n", 1, true) then
    text = text:gsub("\r\n", "\n")
  end
  return require("duet.buf").lines(text)
end

return M
