---@brief Read a regular file as text, and turn text into lines as a buffer reads it. The agent
--- adapters, the document review, `show` and the plan read files through here, so the rules live once:
--- never open a FIFO or a device, say why a read failed without repeating the path, normalize the BOM
--- and CRLF.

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

---Why a file with this stat is not read, and its code; nil for a regular file.
---@param stat uv.fs_stat.result|nil
---@param stat_err string|nil
---@param name string|nil luv's error name
---@return string|nil err
---@return "ENOENT"|"EISDIR"|"ENOTFILE"|nil code
local function refused(stat, stat_err, name)
  if not stat then
    return tostring(stat_err), (name == "ENOENT" or name == "ENOTDIR") and "ENOENT" or nil
  elseif stat.type == "directory" then
    return "is a directory", "EISDIR"
  elseif stat.type ~= "file" then
    return "not a regular file", "ENOTFILE"
  end
end

---Read the regular file at `path` (symlinks followed) as text, without ever blocking: a path that
---is not a regular file (a FIFO, a socket, a device such as /dev/zero) is refused before it is
---opened, and the file is opened O_NONBLOCK and its descriptor checked again, in case the path
---changed in between.
---@param path string
---@return string|nil text
---@return string|nil err why, without the path (luv's wording, e.g. "EACCES: permission denied")
---@return "ENOENT"|"EISDIR"|"ENOTFILE"|nil code ENOENT also for ENOTDIR; EISDIR: a directory; ENOTFILE: any other non-regular file
function M.read(path)
  local uv = vim.uv
  local err, code = refused(uv.fs_stat(path))
  if err then
    return nil, without_path(err, path), code
  end
  local fd, open_err, name = uv.fs_open(path, uv.constants.O_RDONLY + (uv.constants.O_NONBLOCK or 0), 438)
  if not fd then
    return nil, without_path(open_err, path), (name == "ENOENT" or name == "ENOTDIR") and "ENOENT" or nil
  end
  local text
  err, code = refused(uv.fs_fstat(fd))
  if err then
    err = without_path(err, path)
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
