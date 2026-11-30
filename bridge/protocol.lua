-- MCP protocol core: newline-delimited JSON-RPC 2.0 over stdio, as the bridge speaks it to the agent.
--
-- Pure: it decodes a line, dispatches the message to a tool or prompt provider and builds the response.
-- It reads no stdin, writes no stdout and does not talk to the parent editor (bridge/mcp.lua does,
-- #12), so it runs in any Neovim, `nvim -l` included, and needs only `vim.json`.
--
--   local protocol = dofile(".../bridge/protocol.lua")
--   local server = protocol.Server.new({ name = "duet", version = "0.1.0", tools = tools })
--   server:handle_line(line, function(text) stdout:write(text) end)
--
-- The response to a request comes back once. Most come back before `handle` returns; a `tools/call`
-- comes back through the callback whenever the provider calls `done`, before or after that.
-- Spec: https://modelcontextprotocol.io/specification/2025-11-25

local M = {}

---Protocol versions this server speaks, latest first. `initialize` answers the client's version
---when it is one of them, else the first.
M.PROTOCOL_VERSIONS = { "2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05" }

---JSON-RPC error codes.
M.errors = {
  PARSE_ERROR = -32700,
  INVALID_REQUEST = -32600,
  METHOD_NOT_FOUND = -32601,
  INVALID_PARAMS = -32602,
  INTERNAL_ERROR = -32603,
}

---@class duet.mcp.Error             -- a JSON-RPC error, as a provider returns it
---@field code integer
---@field message string
---@field rpc_error true

---A JSON-RPC error for a provider to return instead of a result, e.g. for an unknown tool or prompt
---(`M.errors.INVALID_PARAMS`). A string error from a tool is a tool result with `isError` instead.
---@param code integer
---@param message string
---@return duet.mcp.Error
function M.rpc_error(code, message)
  return { code = code, message = message, rpc_error = true }
end

---@class duet.mcp.Tool              -- a tool as a provider lists it
---@field name string
---@field title? string
---@field description? string
---@field input_schema? table        -- JSON Schema of the arguments; missing: an object with no properties

---@class duet.mcp.ToolResult        -- what a tool gives `done`; a string is `{ text = string }`
---@field text string
---@field is_error? boolean

---@class duet.mcp.CallContext
---@field id string|number           -- the JSON-RPC id of the `tools/call` request

---@alias duet.mcp.Done fun(result?: string|duet.mcp.ToolResult, err?: string|duet.mcp.Error)

---@class duet.mcp.ToolProvider
---@field list fun(): duet.mcp.Tool[]|nil, string|nil
---Runs a tool and calls `done` once, now or later: `done(result)`, `done(nil, "message")` for a
---failed tool (a result with `isError`), or `done(nil, rpc_error(…))` for a JSON-RPC error.
---@field call fun(name: string, args: table, ctx: duet.mcp.CallContext, done: duet.mcp.Done)
---The client cancelled the call with this id (`notifications/cancelled`); its `done` is ignored.
---@field cancel? fun(id: string|number, reason?: string)

---@class duet.mcp.PromptArgument
---@field name string
---@field description? string
---@field required? boolean

---@class duet.mcp.Prompt            -- a prompt as a provider lists it
---@field name string
---@field title? string
---@field description? string
---@field arguments? duet.mcp.PromptArgument[]

---@class duet.mcp.PromptResult      -- the MCP `prompts/get` result; a string is one user message
---@field description? string
---@field messages { role: "user"|"assistant", content: table }[]

---@class duet.mcp.PromptProvider
---@field list fun(): duet.mcp.Prompt[]|nil, string|nil
---Returns the prompt with these arguments, or `nil, err`: an `rpc_error` (e.g. an unknown prompt,
---`INVALID_PARAMS`) or a string (an internal error).
---@field get fun(name: string, args: table<string, string>): string|duet.mcp.PromptResult|nil, string|duet.mcp.Error|nil

---@class duet.mcp.ServerOpts
---@field name string                -- serverInfo.name
---@field version string             -- serverInfo.version
---@field instructions? string       -- sent in the `initialize` result
---@field tools? duet.mcp.ToolProvider     -- missing: no tools
---@field prompts? duet.mcp.PromptProvider -- missing: no prompts

---@alias duet.mcp.Respond fun(response: table)

---@class duet.mcp.Server
---@field private opts duet.mcp.ServerOpts
---@field private pending table<string, table>  -- tool calls waiting for `done`: a token per call, by id key
local Server = {}
Server.__index = Server
M.Server = Server

local NO_TOOLS = {
  list = function()
    return {}
  end,
  call = function(name, _, _, done)
    done(nil, M.rpc_error(M.errors.INVALID_PARAMS, "unknown tool: " .. name))
  end,
}

local NO_PROMPTS = {
  list = function()
    return {}
  end,
  get = function(name)
    return nil, M.rpc_error(M.errors.INVALID_PARAMS, "unknown prompt: " .. name)
  end,
}

---@param opts duet.mcp.ServerOpts
---@return duet.mcp.Server
function Server.new(opts)
  assert(
    type(opts) == "table" and type(opts.name) == "string" and type(opts.version) == "string",
    "protocol: Server.new needs { name, version }"
  )
  return setmetatable({ opts = opts, pending = {} }, Server)
end

---@param id any
---@return boolean
local function valid_id(id)
  return type(id) == "string" or type(id) == "number"
end

---@param id string|number
---@return string
local function id_key(id)
  return type(id) .. ":" .. tostring(id)
end

---@param id string|number|nil  nil: the id could not be read (sent as null)
---@param code integer
---@param message string
---@return table
local function error_response(id, code, message)
  return { jsonrpc = "2.0", id = id == nil and vim.NIL or id, error = { code = code, message = message } }
end

---@param id string|number
---@param result table
---@return table
local function result_response(id, result)
  return { jsonrpc = "2.0", id = id, result = result }
end

---Whether a decoded JSON value is an object: a table that is not a non-empty array (an empty
---`[]` and `{}` decode the same).
---@param value any
---@return boolean
local function is_object(value)
  return type(value) == "table" and not (vim.islist(value) and next(value) ~= nil)
end

---A JSON object, also when empty (an empty Lua table encodes as `[]`).
---@param t table
---@return table
local function object(t)
  return next(t) == nil and vim.empty_dict() or t
end

---A copy of a JSON Schema in which every empty `properties` map encodes as `{}`.
---@param schema any
---@return any
local function normalize_schema(schema)
  if type(schema) ~= "table" then
    return schema
  end
  local out = {}
  for key, value in pairs(schema) do
    if key == "properties" and type(value) == "table" then
      local props = {}
      for name, prop in pairs(value) do
        props[name] = normalize_schema(prop)
      end
      out[key] = object(props)
    else
      out[key] = normalize_schema(value)
    end
  end
  return setmetatable(out, getmetatable(schema))
end

---Calls a provider function; a throw becomes `nil, message`.
---@return any, any
local function protect(fn, ...)
  local ok, value, err = pcall(fn, ...)
  if not ok then
    return nil, tostring(value)
  end
  return value, err
end

---The JSON-RPC error a provider failure turns into: its `rpc_error`, or an internal error.
---@param id string|number
---@param what string e.g. "tools/list"
---@param err any
---@return table
local function failure(id, what, err)
  if type(err) == "table" and err.rpc_error then
    return error_response(id, err.code, err.message)
  end
  return error_response(id, M.errors.INTERNAL_ERROR, what .. ": " .. tostring(err or "failed"))
end

---@param text string
---@param is_error boolean
---@return table
local function tool_result(text, is_error)
  return { content = { { type = "text", text = text } }, isError = is_error }
end

local methods = {}

function methods:initialize(id, params)
  local requested = params.protocolVersion
  if type(requested) ~= "string" then
    return error_response(id, M.errors.INVALID_PARAMS, "initialize: protocolVersion must be a string")
  end
  local version = M.PROTOCOL_VERSIONS[1]
  if vim.tbl_contains(M.PROTOCOL_VERSIONS, requested) then
    version = requested
  end
  return result_response(id, {
    protocolVersion = version,
    capabilities = { tools = vim.empty_dict(), prompts = vim.empty_dict() },
    serverInfo = { name = self.opts.name, version = self.opts.version },
    instructions = self.opts.instructions,
  })
end

function methods:ping(id)
  return result_response(id, vim.empty_dict())
end

methods["tools/list"] = function(self, id)
  local tools, err = protect((self.opts.tools or NO_TOOLS).list)
  if type(tools) ~= "table" then
    return failure(id, "tools/list", err)
  end
  local out = {}
  for _, tool in ipairs(tools) do
    local schema = normalize_schema(tool.input_schema or { type = "object" })
    -- MCP requires an object schema; clients that validate the list drop it all otherwise.
    if schema.type == nil then
      schema.type = "object"
    end
    if schema.properties == nil then
      schema.properties = vim.empty_dict()
    end
    out[#out + 1] = {
      name = tool.name,
      title = tool.title,
      description = tool.description,
      inputSchema = schema,
    }
  end
  return result_response(id, { tools = out })
end

methods["tools/call"] = function(self, id, params, respond)
  if type(params.name) ~= "string" then
    return error_response(id, M.errors.INVALID_PARAMS, "tools/call: name must be a string")
  end
  local args = params.arguments
  if args == nil or args == vim.NIL then
    args = {}
  elseif not is_object(args) then
    return error_response(id, M.errors.INVALID_PARAMS, "tools/call: arguments must be an object")
  end
  local key = id_key(id)
  if self.pending[key] then
    return error_response(id, M.errors.INVALID_REQUEST, "tools/call: id " .. tostring(id) .. " is in use")
  end
  -- A token of its own, so the `done` of a cancelled call cannot answer a later call with its id.
  local token = {}
  self.pending[key] = token

  local function done(result, err)
    if self.pending[key] ~= token then
      return -- answered already, or cancelled
    end
    self.pending[key] = nil
    if type(err) == "table" and err.rpc_error then
      respond(error_response(id, err.code, err.message))
    elseif err ~= nil then
      respond(result_response(id, tool_result(tostring(err), true)))
    elseif type(result) == "string" then
      respond(result_response(id, tool_result(result, false)))
    elseif type(result) == "table" and type(result.text) == "string" then
      respond(result_response(id, tool_result(result.text, result.is_error == true)))
    else
      respond(result_response(id, tool_result(params.name .. ": the tool returned no text", true)))
    end
  end

  local ok, err = pcall((self.opts.tools or NO_TOOLS).call, params.name, args, { id = id }, done)
  if not ok then
    done(nil, params.name .. ": " .. tostring(err))
  end
end

methods["prompts/list"] = function(self, id)
  local prompts, err = protect((self.opts.prompts or NO_PROMPTS).list)
  if type(prompts) ~= "table" then
    return failure(id, "prompts/list", err)
  end
  local out = {}
  for _, prompt in ipairs(prompts) do
    out[#out + 1] = {
      name = prompt.name,
      title = prompt.title,
      description = prompt.description,
      arguments = prompt.arguments,
    }
  end
  return result_response(id, { prompts = out })
end

methods["prompts/get"] = function(self, id, params)
  if type(params.name) ~= "string" then
    return error_response(id, M.errors.INVALID_PARAMS, "prompts/get: name must be a string")
  end
  local args = params.arguments
  if args == nil or args == vim.NIL then
    args = {}
  elseif not is_object(args) then
    return error_response(id, M.errors.INVALID_PARAMS, "prompts/get: arguments must be an object")
  end
  local result, err = protect((self.opts.prompts or NO_PROMPTS).get, params.name, args)
  if type(result) == "string" then
    result = { messages = { { role = "user", content = { type = "text", text = result } } } }
  end
  if type(result) ~= "table" or type(result.messages) ~= "table" then
    return failure(id, "prompts/get", err or (params.name .. ": the prompt returned no messages"))
  end
  return result_response(id, { description = result.description, messages = result.messages })
end

local notifications = {}

notifications["notifications/initialized"] = function() end

notifications["notifications/cancelled"] = function(self, params)
  local id = params.requestId
  if not valid_id(id) or not self.pending[id_key(id)] then
    return -- unknown or answered already: the spec lets us ignore it
  end
  self.pending[id_key(id)] = nil
  local cancel = (self.opts.tools or NO_TOOLS).cancel
  if cancel then
    local reason = type(params.reason) == "string" and params.reason or nil
    pcall(cancel, id, reason)
  end
end

---Handles one decoded message. Returns the response to a request, or nil for a notification, a
---response from the client, or a `tools/call`, whose response goes to `respond` (once, now or later).
---A cancelled `tools/call` gets no response. A `tools/call` with the id of one still pending gets an
---error with that id (a client error the spec forbids), and the pending call keeps its own answer.
---`respond` must not throw: a throw from it inside a tool's `done` would lose the response.
---@param msg any a decoded JSON-RPC message
---@param respond duet.mcp.Respond gets the response of a `tools/call`
---@return table|nil response
function Server:handle(msg, respond)
  assert(type(respond) == "function", "protocol: handle needs a respond callback")
  if type(msg) ~= "table" then
    return error_response(nil, M.errors.INVALID_REQUEST, "invalid request: not an object")
  end
  local id = msg.id
  if msg.method == nil and (msg.result ~= nil or msg.error ~= nil) then
    return nil -- a response from the client; this server sends no requests
  end
  if id ~= nil and not valid_id(id) then
    return error_response(nil, M.errors.INVALID_REQUEST, "invalid request: id must be a string or a number")
  end
  if msg.jsonrpc ~= "2.0" or type(msg.method) ~= "string" then
    local why = vim.islist(msg) and next(msg) ~= nil and "batches are not supported" or "not a JSON-RPC 2.0 request"
    return error_response(id, M.errors.INVALID_REQUEST, "invalid request: " .. why)
  end

  local params = msg.params
  if params == nil then
    params = {}
  end
  if id == nil then
    local notify = notifications[msg.method]
    if notify and is_object(params) then
      notify(self, params)
    end
    return nil -- a notification gets no response, not even an error
  end
  if not is_object(params) then
    return error_response(id, M.errors.INVALID_PARAMS, msg.method .. ": params must be an object")
  end
  local method = methods[msg.method]
  if not method then
    return error_response(id, M.errors.METHOD_NOT_FOUND, "method not found: " .. msg.method)
  end
  local ok, response = pcall(method, self, id, params, respond)
  if not ok then
    return error_response(id, M.errors.INTERNAL_ERROR, msg.method .. ": " .. tostring(response))
  end
  return response
end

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
function M.to_utf8(s)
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

---A copy of `value` whose strings, keys included, are valid UTF-8 (`M.to_utf8`); tables keep their
---metatables, so an empty object still encodes as `{}`.
---@param value any
---@return any
local function to_utf8_deep(value)
  if type(value) == "string" then
    return M.to_utf8(value)
  elseif type(value) ~= "table" then
    return value
  end
  local copy = {}
  for k, v in pairs(value) do
    copy[to_utf8_deep(k)] = to_utf8_deep(v)
  end
  -- debug.getmetatable: the real one, also behind a `__metatable` field.
  return setmetatable(copy, debug.getmetatable(value))
end

---Encodes a message as one line of JSON, newline included (`vim.json.encode` escapes the newlines in
---strings, so the line has no other). `vim.json.encode` passes invalid UTF-8 through, which is not
---JSON text, so every string is made valid first (`M.to_utf8`).
---@param msg table
---@return string|nil line
---@return string|nil err
function M.encode(msg)
  local ok, text = pcall(function()
    return vim.json.encode(to_utf8_deep(msg))
  end)
  if not ok then
    return nil, "protocol: cannot encode: " .. tostring(text)
  end
  return text .. "\n"
end

---Handles one line read from the client: decodes it, handles the message and gives every response
---for it to `send` as an encoded line (see `M.encode`), now or, for a `tools/call`, later. A blank
---line is skipped; a line that is not JSON gets a parse error.
---@param line string one line, without or with its newline
---@param send fun(line: string) must not throw (see `Server:handle`)
function Server:handle_line(line, send)
  if line:match("^%s*$") then
    return
  end
  local function out(response)
    local text, err = M.encode(response)
    if not text then
      text = assert(M.encode(error_response(response.id, M.errors.INTERNAL_ERROR, err)))
    end
    send(text)
  end
  local ok, msg = pcall(vim.json.decode, line)
  if not ok then
    out(error_response(nil, M.errors.PARSE_ERROR, "parse error: " .. tostring(msg)))
    return
  end
  local response = self:handle(msg, out)
  if response then
    out(response)
  end
end

return M
