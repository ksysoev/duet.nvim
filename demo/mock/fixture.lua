-- The demo mock's fixtures (pure but for reading and writing files): a clip's recorded Messages API
-- replies, the signature each reply's request had, and the replay that hands them out in order.
--
-- A fixture is a directory, demo/fixtures/<clip>/:
--   fixture.json   { clip, claude_version, commit, duet, replies = { reply... } }, a reply
--                  { file, model, tools, messages, status, content_type }: its request's model,
--                  tool names and message count, the response's status and content type, and
--                  the plan file its request named, if any (plan_file: Claude Code's plan mode,
--                  see M.plan_file)
--   NNN.sse        each reply's body as the API sent it (an SSE stream, or JSON), byte for byte

---@class demo.mock.Fixtures
local M = {}

---@class demo.Signature        what replay checks of a request against the recorded one
---@field model string
---@field tools string[]          the tool names, in the request's order
---@field messages integer        how many messages the request has

---@class demo.Reply : demo.Signature
---@field file string             the body's file, in the fixture's directory
---@field status integer
---@field content_type string
---@field plan_file? string       the plan file its request named (M.plan_file), which replay
---                               changes to the take's own in the body (M.retarget)
---@field body? string            the body, once loaded

---@class demo.Fixture
---@field clip string
---@field claude_version string   the Claude Code version it was recorded with
---@field commit string           the scene's commit
---@field duet? string            duet's commit it was recorded with
---@field replies demo.Reply[]

---The signature of a Messages API request body, or nil and why.
---@param body string the request's JSON
---@return demo.Signature|nil
---@return string|nil err
function M.signature(body)
  local ok, req = pcall(vim.json.decode, body, { luanil = { object = true, array = true } })
  if not ok or type(req) ~= "table" then
    return nil, "the request body is not a JSON object"
  end
  if type(req.model) ~= "string" then
    return nil, "the request has no model"
  end
  local tools = {}
  for _, tool in ipairs(type(req.tools) == "table" and req.tools or {}) do
    tools[#tools + 1] = type(tool) == "table" and tostring(tool.name) or "?"
  end
  return {
    model = req.model,
    tools = tools,
    messages = type(req.messages) == "table" and #req.messages or 0,
  }
end

---The key replies of one kind share: the model and the tools. Claude Code may send a side request
---(e.g. a small model's title) beside the main turn, so replay keeps an order per kind.
---@param sig demo.Signature
---@return string
function M.kind(sig)
  return sig.model .. " [" .. table.concat(sig.tools, ",") .. "]"
end

---A short description of a signature, for errors.
---@param sig demo.Signature
---@return string
local function describe(sig)
  return ("%s with %d tools and %d messages"):format(sig.model, #sig.tools, sig.messages)
end

local function check_reply(reply, i)
  local where = ("reply %d"):format(i)
  if type(reply) ~= "table" then
    return ("%s: not an object"):format(where)
  end
  for field, kind in pairs({
    file = "string",
    model = "string",
    tools = "table",
    messages = "number",
    status = "number",
    content_type = "string",
  }) do
    if type(reply[field]) ~= kind then
      return ("%s: %s is not a %s"):format(where, field, kind)
    end
  end
  if reply.plan_file ~= nil and type(reply.plan_file) ~= "string" then
    return ("%s: plan_file is not a string"):format(where)
  end
  if reply.file:find("[/\\]") or reply.file:sub(1, 1) == "." then
    return ("%s: file %q is not a plain file name"):format(where, reply.file)
  end
  return nil
end

---Parse a fixture.json text, or nil and why.
---@param text string
---@return demo.Fixture|nil
---@return string|nil err
function M.parse(text)
  local ok, data = pcall(vim.json.decode, text, { luanil = { object = true, array = true } })
  if not ok or type(data) ~= "table" then
    return nil, "fixture.json is not a JSON object"
  end
  for _, field in ipairs({ "clip", "claude_version", "commit" }) do
    if type(data[field]) ~= "string" or data[field] == "" then
      return nil, ("fixture.json: %s is missing"):format(field)
    end
  end
  if type(data.replies) ~= "table" or #data.replies == 0 then
    return nil, "fixture.json: no replies"
  end
  for i, reply in ipairs(data.replies) do
    local err = check_reply(reply, i)
    if err then
      return nil, "fixture.json: " .. err
    end
  end
  return data
end

local function read(path)
  local f = io.open(path, "rb")
  if not f then
    return nil
  end
  local text = f:read("*a")
  f:close()
  return text
end

---Load a fixture directory with every reply's body, or nil and why.
---@param dir string
---@return demo.Fixture|nil
---@return string|nil err
function M.load(dir)
  local text = read(dir .. "/fixture.json")
  if not text then
    return nil, ("no fixture at %s (record one with `mise run demo:record <clip>`)"):format(dir)
  end
  local fixture, err = M.parse(text)
  if not fixture then
    return nil, err
  end
  for i, reply in ipairs(fixture.replies) do
    reply.body = read(dir .. "/" .. reply.file)
    if not reply.body then
      return nil, ("reply %d: %s is missing"):format(i, reply.file)
    end
  end
  return fixture
end

---fixture.json's text: one reply per line, so a re-recording reads well in a diff.
---@param fixture demo.Fixture
---@return string
function M.encode(fixture)
  local function field(name)
    return ("  %s: %s"):format(vim.json.encode(name), vim.json.encode(fixture[name]))
  end
  local lines = { "{", field("clip") .. ",", field("claude_version") .. ",", field("commit") .. "," }
  if fixture.duet then
    lines[#lines + 1] = field("duet") .. ","
  end
  lines[#lines + 1] = '  "replies": ['
  for i, reply in ipairs(fixture.replies) do
    -- Keys in a fixed order, the body left out (it has its own file).
    local parts = {}
    for _, name in ipairs({ "file", "model", "tools", "messages", "status", "content_type" }) do
      local value = reply[name]
      if name == "tools" and #value == 0 then
        parts[#parts + 1] = '"tools": []'
      else
        parts[#parts + 1] = ("%s: %s"):format(vim.json.encode(name), vim.json.encode(value))
      end
    end
    if reply.plan_file then
      parts[#parts + 1] = ('"plan_file": %s'):format(vim.json.encode(reply.plan_file))
    end
    lines[#lines + 1] = "    { " .. table.concat(parts, ", ") .. " }" .. (i < #fixture.replies and "," or "")
  end
  lines[#lines + 1] = "  ]"
  lines[#lines + 1] = "}"
  return table.concat(lines, "\n") .. "\n"
end

---@class demo.Replay
---@field fixture demo.Fixture
---@field count integer           the requests taken so far
---@field used table<integer,boolean>  the replies handed out, by index
---@field failed? string          the first error: every later request gets it too
local Replay = {}
Replay.__index = Replay

---A replay of a loaded fixture.
---@param fixture demo.Fixture
---@return demo.Replay
function M.replay(fixture)
  return setmetatable({ fixture = fixture, count = 0, used = {} }, Replay)
end

---The reply to the next request, or nil and an error that names the clip and the request. A
---request of a kind the fixture has no reply left for, or whose message count is not the recorded
---request's, fails the replay: Claude Code did not do what it did when the take was recorded.
---@param sig demo.Signature
---@return demo.Reply|nil
---@return string|nil err
function Replay:next(sig)
  self.count = self.count + 1
  local clip = self.fixture.clip
  if self.failed then
    return nil, self.failed
  end
  local kind = M.kind(sig)
  local found
  for i, reply in ipairs(self.fixture.replies) do
    if not self.used[i] and M.kind(reply) == kind then
      found = i
      break
    end
  end
  local err
  if not found then
    err = ("%s: request %d (%s): the fixture has no reply left for it (%d recorded)"):format(
      clip,
      self.count,
      describe(sig),
      #self.fixture.replies
    )
  elseif self.fixture.replies[found].messages ~= sig.messages then
    err = ("%s: request %d (%s) does not match recorded reply %d, whose request had %d messages"):format(
      clip,
      self.count,
      describe(sig),
      found,
      self.fixture.replies[found].messages
    )
  end
  if err then
    self.failed = err .. ": record the clip again with `mise run demo:record " .. clip .. "`"
    return nil, self.failed
  end
  self.used[found] = true
  return self.fixture.replies[found]
end

---The replies not handed out, as indexes.
---@return integer[]
function Replay:left()
  local left = {}
  for i = 1, #self.fixture.replies do
    if not self.used[i] then
      left[#left + 1] = i
    end
  end
  return left
end

---The events of an SSE stream, each with the blank line that ends it, so that their concatenation
---is the stream. A last event with no blank line after it is kept as it is.
---@param body string
---@return string[]
function M.events(body)
  local events = {}
  local at = 1
  while at <= #body do
    local s, e = body:find("\r?\n\r?\n", at)
    if not s then
      events[#events + 1] = body:sub(at)
      break
    end
    events[#events + 1] = body:sub(at, e)
    at = e + 1
  end
  return events
end

---The plan file a request names, or nil. In plan mode Claude Code tells the model where to write
---its plan ("create your plan at <path>"), a file it names at random for each session
---(`<word>-<word>-<word>.md` in its plans directory): a replayed reply that writes or edits the
---recorded one is retargeted to the take's (M.retarget).
---@param body string the request's JSON
---@return string|nil
function M.plan_file(body)
  return body:match("(/[%w%._%-/]*/plans/[%w%-]+%.md)")
end

---Every `from` in `text` replaced by `to`, as plain text.
---@param text string
---@param from string
---@param to string
---@return string
local function replace(text, from, to)
  return (table.concat(vim.split(text, from, { plain = true }), to))
end

-- The string a delta event streams, by its delta's type.
local DELTA_FIELD = { text_delta = "text", input_json_delta = "partial_json" }

---A reply's body with the file `from` named `to`. A stream may cut a path between two events (a
---tool call's input streams as pieces of JSON), so the deltas of a content block that names `from`
---once joined become one delta of the joined text, `from` replaced (text and tool input only: a
---thinking block, which the take neither shows nor checks, is not joined); every other event gets a
---plain replacement. A body that does not name `from` comes back as it is.
---@param body string an SSE stream, or a JSON body
---@param from string
---@param to string
---@return string
function M.retarget(body, from, to)
  if from == to then
    return body
  end
  local events = M.events(body)
  -- Each content block's deltas: their events' indexes, the data decoded, the strings they stream.
  local blocks = {} ---@type table<integer, { at: integer[], data: table[], parts: string[], field: string }>
  for i, event in ipairs(events) do
    local json = event:match("^event: content_block_delta\r?\ndata: (.-)\r?\n\r?\n$")
    local ok, data = pcall(vim.json.decode, json or "")
    local delta = ok and type(data) == "table" and type(data.delta) == "table" and data.delta or {}
    local field = DELTA_FIELD[delta.type]
    if field and type(delta[field]) == "string" and type(data.index) == "number" then
      local block = blocks[data.index] or { at = {}, data = {}, parts = {}, field = field }
      blocks[data.index] = block
      if block.field == field then
        block.at[#block.at + 1] = i
        block.data[#block.data + 1] = data
        block.parts[#block.parts + 1] = delta[field]
      end
    end
  end
  local drop = {}
  for _, block in pairs(blocks) do
    local joined = table.concat(block.parts)
    if joined:find(from, 1, true) then
      local first, data = block.at[1], block.data[1]
      data.delta[block.field] = replace(joined, from, to)
      local eol = events[first]:find("\r\n", 1, true) and "\r\n" or "\n"
      events[first] = "event: content_block_delta" .. eol .. "data: " .. vim.json.encode(data) .. eol .. eol
      for k = 2, #block.at do
        drop[block.at[k]] = true
      end
    end
  end
  local out = {}
  for i, event in ipairs(events) do
    if not drop[i] then
      out[#out + 1] = replace(event, from, to)
    end
  end
  return table.concat(out)
end

---`text` with every occurrence of each secret (a credential) replaced by "<redacted>", and how
---many it replaced. Secrets shorter than 8 bytes are left alone: they would match ordinary text.
---@param text string
---@param secrets string[]
---@return string
---@return integer count
function M.scrub(text, secrets)
  local count = 0
  for _, secret in ipairs(secrets) do
    if #secret >= 8 then
      local parts = vim.split(text, secret, { plain = true })
      count = count + #parts - 1
      text = table.concat(parts, "<redacted>")
    end
  end
  return text, count
end

---The error event of an SSE stream (e.g. an overloaded_error in a 200 reply), or nil: such a reply
---must not be recorded as a good one.
---@param body string
---@return string|nil event the event's text
function M.stream_error(body)
  for _, event in ipairs(M.events(body)) do
    if event:match("^event: error\r?\n") then
      return vim.trim(event)
    end
  end
  return nil
end

---The body of an error the Messages API way, for a request replay cannot answer. Claude Code
---shows its message.
---@param message string
---@return string
function M.error_body(message)
  return vim.json.encode({ type = "error", error = { type = "invalid_request_error", message = message } })
end

return M
