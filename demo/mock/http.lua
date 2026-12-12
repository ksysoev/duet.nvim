-- The demo mock's HTTP/1.1 (pure): an incremental request parser and a response writer. Enough for
-- Claude Code's requests to a local server: a body by Content-Length or chunked, keep-alive.

---@class demo.mock.Http
local M = {}

---@class demo.http.Request
---@field method string
---@field target string    the request target as sent, e.g. "/v1/messages?beta=true"
---@field path string      the target without its query
---@field headers table<string,string>  names in lower case; a repeated header's values joined by ", "
---@field body string

---@class demo.http.Parser
---@field buf string       what has come in and is not parsed yet
---@field failed? string   why the stream cannot be parsed (then every feed fails)
local Parser = {}
Parser.__index = Parser

---A parser of the requests on one connection.
---@return demo.http.Parser
function M.parser()
  return setmetatable({ buf = "" }, Parser)
end

---The head of a request: its request line and headers, or nil and why.
---@param head string the text before the blank line, without it
---@return demo.http.Request|nil
---@return string|nil err
local function parse_head(head)
  local lines = vim.split(head, "\r\n", { plain = true })
  local method, target = lines[1]:match("^(%u+) (%S+) HTTP/1%.[01]$")
  if not method then
    return nil, ("bad request line: %q"):format(lines[1])
  end
  local headers = {}
  for i = 2, #lines do
    local name, value = lines[i]:match("^([^:%s]+):%s*(.-)%s*$")
    if not name then
      return nil, ("bad header line: %q"):format(lines[i])
    end
    name = name:lower()
    headers[name] = headers[name] and (headers[name] .. ", " .. value) or value
  end
  return {
    method = method,
    target = target,
    path = target:match("^[^?]*"),
    headers = headers,
    body = "",
  }
end

---A chunked body at the start of `buf`: the body and where it ends, or nil (not all of it yet), or
---false and why.
---@param buf string
---@param from integer the index of the body's first byte
---@return string|false|nil body
---@return integer|string|nil next the index after the body, or why it is bad
local function chunked(buf, from)
  local parts = {}
  local at = from
  while true do
    local line_end = buf:find("\r\n", at, true)
    if not line_end then
      return nil
    end
    local hex = buf:sub(at, line_end - 1):match("^%x+")
    local size = hex and tonumber(hex, 16)
    if not size then
      return false, ("bad chunk size: %q"):format(buf:sub(at, line_end - 1))
    end
    local data_start = line_end + 2
    if size == 0 then
      -- No trailers from the clients the mock serves: the last chunk ends with a blank line.
      if #buf < data_start + 1 then
        return nil
      end
      if buf:sub(data_start, data_start + 1) ~= "\r\n" then
        return false, "trailers are not supported"
      end
      return table.concat(parts), data_start + 2
    end
    if #buf < data_start + size + 1 then
      return nil
    end
    if buf:sub(data_start + size, data_start + size + 1) ~= "\r\n" then
      return false, "a chunk does not end with CRLF"
    end
    parts[#parts + 1] = buf:sub(data_start, data_start + size - 1)
    at = data_start + size + 2
  end
end

---Take in bytes of the connection. Gives the requests they complete, in order, or nil and why the
---stream is not HTTP the parser reads (it then stays failed).
---@param data string
---@return demo.http.Request[]|nil
---@return string|nil err
function Parser:feed(data)
  if self.failed then
    return nil, self.failed
  end
  self.buf = self.buf .. data
  local requests = {}
  while true do
    local head_end = self.buf:find("\r\n\r\n", 1, true)
    if not head_end then
      break
    end
    local req, err = parse_head(self.buf:sub(1, head_end - 1))
    if not req then
      self.failed = err
      return nil, err
    end
    local from = head_end + 4
    local next_at
    if (req.headers["transfer-encoding"] or ""):lower():find("chunked", 1, true) then
      local body, rest = chunked(self.buf, from)
      if body == false then
        self.failed = rest --[[@as string]]
        return nil, self.failed
      end
      if body == nil then
        break
      end
      req.body = body
      next_at = rest --[[@as integer]]
    else
      local length = tonumber(req.headers["content-length"] or "0")
      if not length or length < 0 then
        self.failed = ("bad content-length: %q"):format(req.headers["content-length"])
        return nil, self.failed
      end
      if #self.buf < from + length - 1 then
        break
      end
      req.body = self.buf:sub(from, from + length - 1)
      next_at = from + length
    end
    self.buf = self.buf:sub(next_at)
    requests[#requests + 1] = req
  end
  return requests
end

local REASONS = {
  [200] = "OK",
  [400] = "Bad Request",
  [404] = "Not Found",
  [500] = "Internal Server Error",
  [502] = "Bad Gateway",
}

---The head of a response with a body of `length` bytes (Content-Length), the connection kept open.
---@param status integer
---@param headers table<string,string> e.g. { ["content-type"] = "text/event-stream" }
---@param length integer
---@return string
function M.head(status, headers, length)
  local lines = { ("HTTP/1.1 %d %s"):format(status, REASONS[status] or "Status") }
  local names = vim.tbl_keys(headers)
  table.sort(names)
  for _, name in ipairs(names) do
    if name ~= "content-length" then
      lines[#lines + 1] = ("%s: %s"):format(name, headers[name])
    end
  end
  lines[#lines + 1] = ("content-length: %d"):format(length)
  return table.concat(lines, "\r\n") .. "\r\n\r\n"
end

---A whole response: head and body.
---@param status integer
---@param headers table<string,string>
---@param body string
---@return string
function M.response(status, headers, body)
  return M.head(status, headers, #body) .. body
end

return M
