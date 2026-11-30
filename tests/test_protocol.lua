local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local protocol = dofile("bridge/protocol.lua")

local T = MiniTest.new_set()

local NULL = vim.NIL
local EMPTY = {} -- an empty JSON object or array, as it decodes

---A tool provider over a table of tools by name: `run(args, done, ctx)` runs one.
---@param tools table<string, { tool: table, run: fun(args: table, done: function, ctx: table) }>
---@return duet.mcp.ToolProvider provider
---@return { cancelled: table[] } seen
local function tool_provider(tools)
  local seen = { cancelled = {} }
  local provider = {
    list = function()
      local out = {}
      for _, name in ipairs(vim.tbl_keys(tools)) do
        out[#out + 1] = tools[name].tool
      end
      table.sort(out, function(a, b)
        return a.name < b.name
      end)
      return out
    end,
    call = function(name, args, ctx, done)
      local entry = tools[name]
      if not entry then
        return done(nil, protocol.rpc_error(protocol.errors.INVALID_PARAMS, "unknown tool: " .. name))
      end
      entry.run(args, done, ctx)
    end,
    cancel = function(id, reason)
      table.insert(seen.cancelled, { id = id, reason = reason })
    end,
  }
  return provider, seen
end

local ECHO = {
  tool = {
    name = "echo",
    description = "Echo the text",
    input_schema = {
      type = "object",
      properties = { text = { type = "string" } },
      required = { "text" },
    },
  },
  run = function(args, done)
    done(args.text)
  end,
}

local FAIL = {
  tool = { name = "fail", description = "Always fails" },
  run = function(_, done)
    done(nil, "fail: no luck")
  end,
}

local THROW = {
  tool = { name = "throw", input_schema = { type = "object", properties = {} } },
  run = function()
    error("boom", 0)
  end,
}

local function new_server(opts)
  opts = opts or {}
  local tools, seen = tool_provider(opts.tools or { echo = ECHO, fail = FAIL, throw = THROW })
  local server = protocol.Server.new({
    name = "duet",
    version = "0.1.0",
    instructions = opts.instructions,
    tools = tools,
    prompts = opts.prompts,
  })
  return server, seen
end

---Feeds lines to the server and returns what it sent, as the raw lines.
---@param server duet.mcp.Server
---@param lines string[]
---@return string[]
local function feed_raw(server, lines)
  local sent = {}
  for _, line in ipairs(lines) do
    server:handle_line(line, function(text)
      table.insert(sent, text)
    end)
  end
  return sent
end

---Feeds lines to the server and returns what it sent, decoded.
---@param server duet.mcp.Server
---@param lines string[]
---@return table[]
local function feed(server, lines)
  return vim.tbl_map(function(text)
    return vim.json.decode(text)
  end, feed_raw(server, lines))
end

local function result(id, value)
  return { jsonrpc = "2.0", id = id, result = value }
end

local function err(id, code, message)
  return { jsonrpc = "2.0", id = id, error = { code = code, message = message } }
end

local function text_result(id, text, is_error)
  return result(id, { content = { { type = "text", text = text } }, isError = is_error })
end

local INITIALIZE_RESULT = {
  protocolVersion = "2025-06-18",
  capabilities = { tools = EMPTY, prompts = EMPTY },
  serverInfo = { name = "duet", version = "0.1.0" },
}

local ECHO_LISTED = {
  name = "echo",
  description = "Echo the text",
  inputSchema = { type = "object", properties = { text = { type = "string" } }, required = { "text" } },
}

-- Recorded requests, one line each, and the exact responses (decoded).
T["recorded requests"] = MiniTest.new_set({
  parametrize = {
    {
      "initialize with a supported version",
      [[{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{"roots":{}},"clientInfo":{"name":"claude-code","version":"2.1.0"}}}]],
      { result(0, INITIALIZE_RESULT) },
    },
    {
      "initialize with an unknown version",
      [[{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2099-01-01","capabilities":{},"clientInfo":{"name":"x","version":"1"}}}]],
      { result(1, vim.tbl_extend("force", INITIALIZE_RESULT, { protocolVersion = protocol.PROTOCOL_VERSIONS[1] })) },
    },
    {
      "initialize without a version",
      [[{"jsonrpc":"2.0","id":2,"method":"initialize","params":{}}]],
      { err(2, -32602, "initialize: protocolVersion must be a string") },
    },
    { "initialized notification", [[{"jsonrpc":"2.0","method":"notifications/initialized"}]], {} },
    { "ping", [[{"jsonrpc":"2.0","id":"p1","method":"ping"}]], { result("p1", EMPTY) } },
    {
      "tools/list",
      [[{"jsonrpc":"2.0","id":3,"method":"tools/list","params":{}}]],
      {
        result(3, {
          tools = {
            ECHO_LISTED,
            { name = "fail", description = "Always fails", inputSchema = { type = "object", properties = EMPTY } },
            { name = "throw", inputSchema = { type = "object", properties = EMPTY } },
          },
        }),
      },
    },
    {
      "tools/call ok",
      [[{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"echo","arguments":{"text":"hi\nthere"}}}]],
      { text_result(4, "hi\nthere", false) },
    },
    {
      "tools/call with a tool error",
      [[{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"fail","arguments":{}}}]],
      { text_result(5, "fail: no luck", true) },
    },
    {
      "tools/call with a tool that throws",
      [[{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"throw"}}]],
      { text_result(6, "throw: boom", true) },
    },
    {
      "tools/call of an unknown tool",
      [[{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"nope","arguments":{}}}]],
      { err(7, -32602, "unknown tool: nope") },
    },
    {
      "tools/call without a name",
      [[{"jsonrpc":"2.0","id":8,"method":"tools/call","params":{"arguments":{}}}]],
      { err(8, -32602, "tools/call: name must be a string") },
    },
    {
      "tools/call with arguments that are not an object",
      [[{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"echo","arguments":"hi"}}]],
      { err(9, -32602, "tools/call: arguments must be an object") },
    },
    {
      "unknown method",
      [[{"jsonrpc":"2.0","id":10,"method":"resources/list"}]],
      { err(10, -32601, "method not found: resources/list") },
    },
    { "unknown notification", [[{"jsonrpc":"2.0","method":"notifications/roots/list_changed"}]], {} },
    {
      "params that are not an object",
      [[{"jsonrpc":"2.0","id":11,"method":"ping","params":"x"}]],
      { err(11, -32602, "ping: params must be an object") },
    },
    {
      "wrong jsonrpc version",
      [[{"jsonrpc":"1.0","id":12,"method":"ping"}]],
      { err(12, -32600, "invalid request: not a JSON-RPC 2.0 request") },
    },
    {
      "no method",
      [[{"jsonrpc":"2.0","id":13}]],
      { err(13, -32600, "invalid request: not a JSON-RPC 2.0 request") },
    },
    {
      "null id",
      [[{"jsonrpc":"2.0","id":null,"method":"ping"}]],
      { err(NULL, -32600, "invalid request: id must be a string or a number") },
    },
    {
      "object id",
      [[{"jsonrpc":"2.0","id":{"a":1},"method":"ping"}]],
      { err(NULL, -32600, "invalid request: id must be a string or a number") },
    },
    {
      "batch",
      [=[[{"jsonrpc":"2.0","id":14,"method":"ping"}]]=],
      { err(NULL, -32600, "invalid request: batches are not supported") },
    },
    {
      "not an object",
      [[42]],
      { err(NULL, -32600, "invalid request: not an object") },
    },
    { "a response from the client", [[{"jsonrpc":"2.0","id":15,"result":{}}]], {} },
    { "blank line", "  ", {} },
  },
})

T["recorded requests"]["get the exact responses"] = function(_, line, expected)
  local server = new_server()
  eq(feed(server, { line }), expected)
end

T["malformed JSON gets a parse error with a null id"] = function()
  local server = new_server()
  local sent = feed(server, { [[{"jsonrpc":"2.0","id":1,"method":]] })
  eq(#sent, 1)
  eq(sent[1].id, NULL)
  eq(sent[1].error.code, -32700)
  eq(vim.startswith(sent[1].error.message, "parse error: "), true)
  -- The server keeps going after it.
  eq(feed(server, { [[{"jsonrpc":"2.0","id":2,"method":"ping"}]] }), { result(2, EMPTY) })
end

T["every response is one line of JSON ending in a newline"] = function()
  local server = new_server()
  local sent = feed_raw(server, {
    [[{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"echo","arguments":{"text":"a\nb\r\nc"}}}]],
    [[{"jsonrpc":"2.0","id":2,"method":"tools/list"}]],
    "{bad",
  })
  eq(#sent, 3)
  for _, line in ipairs(sent) do
    eq(line:sub(-1), "\n")
    eq(line:sub(1, -2):find("[\r\n]"), nil)
  end
end

T["empty objects encode as {}, not []"] = function()
  local server = new_server()
  local sent = feed_raw(server, {
    [[{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}]],
    [[{"jsonrpc":"2.0","id":2,"method":"ping"}]],
    [[{"jsonrpc":"2.0","id":3,"method":"tools/list"}]],
  })
  eq(sent[1]:find('"tools":{}', 1, true) ~= nil, true)
  eq(sent[1]:find('"prompts":{}', 1, true) ~= nil, true)
  eq(sent[2]:find('"result":{}', 1, true) ~= nil, true)
  -- fail has no schema, throw has `properties = {}`: both are sent as an object.
  local _, count = sent[3]:gsub('"properties":{}', "")
  eq(count, 2)
end

T["nested empty properties encode as {} and the provider's schema is left alone"] = function()
  local schema = {
    type = "object",
    properties = { opts = { type = "object", properties = {} } },
  }
  local server = new_server({
    tools = { nested = { tool = { name = "nested", input_schema = schema }, run = function() end } },
  })
  local sent = feed_raw(server, { [[{"jsonrpc":"2.0","id":1,"method":"tools/list"}]] })
  eq(sent[1]:find('"opts":{', 1, true) ~= nil, true)
  eq(sent[1]:find('"properties":{}', 1, true) ~= nil, true)
  eq(getmetatable(schema.properties.opts.properties), nil)
end

T["instructions go in the initialize result"] = function()
  local server = new_server({ instructions = "Use duet's tools." })
  local sent = feed(server, {
    [[{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05"}}]],
  })
  eq(sent[1].result.instructions, "Use duet's tools.")
  eq(sent[1].result.protocolVersion, "2024-11-05")
end

T["tool results"] = MiniTest.new_set({
  parametrize = {
    { "a string", { "hello" }, text_result(1, "hello", false) },
    { "a table", { { text = "hello" } }, text_result(1, "hello", false) },
    { "a table marked as an error", { { text = "bad", is_error = true } }, text_result(1, "bad", true) },
    { "an error string", { nil, "went wrong" }, text_result(1, "went wrong", true) },
    {
      "a JSON-RPC error",
      { nil, protocol.rpc_error(-32602, "bad path") },
      err(1, -32602, "bad path"),
    },
    { "nothing", {}, text_result(1, "t: the tool returned no text", true) },
  },
})

T["tool results"]["become the MCP result"] = function(_, args, expected)
  local server = new_server({
    tools = {
      t = {
        tool = { name = "t" },
        run = function(_, done)
          done(args[1], args[2])
        end,
      },
    },
  })
  eq(feed(server, { [[{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"t"}}]] }), { expected })
end

T["an async tool result comes through the callback after handle returns"] = function()
  local later = {}
  local server = new_server({
    tools = {
      slow = {
        tool = { name = "slow" },
        run = function(args, done, ctx)
          later[ctx.id] = function()
            done("done " .. args.n)
          end
        end,
      },
    },
  })
  local responses = {}
  local function respond(response)
    table.insert(responses, response)
  end
  local call = function(id, n)
    return server:handle(
      { jsonrpc = "2.0", id = id, method = "tools/call", params = { name = "slow", arguments = { n = n } } },
      respond
    )
  end
  eq(call(1, "one"), nil)
  eq(call("two", "two"), nil)
  eq(responses, {})
  -- A ping is answered at once, while the calls are pending.
  eq(server:handle({ jsonrpc = "2.0", id = 3, method = "ping" }, respond), result(3, vim.empty_dict()))

  -- Resolved from a timer, the second call first.
  local timer = assert(vim.uv.new_timer())
  timer:start(10, 0, function()
    vim.schedule(function()
      later["two"]()
      later[1]()
      later[1]() -- a second `done` is ignored
    end)
  end)
  h.wait(function()
    return #responses == 2
  end)
  timer:close()
  eq(responses, { text_result("two", "done two", false), text_result(1, "done one", false) })
end

T["a cancelled call is forwarded to the provider and gets no response"] = function()
  local dones = {}
  local server, seen = new_server({
    tools = {
      wait = {
        tool = { name = "wait" },
        run = function(_, done, ctx)
          dones[ctx.id] = done
        end,
      },
    },
  })
  local responses = {}
  local function send(line)
    table.insert(responses, vim.json.decode(line))
  end
  server:handle_line([[{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"wait"}}]], send)
  server:handle_line(
    [[{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":7,"reason":"user pressed Esc"}}]],
    send
  )
  eq(seen.cancelled, { { id = 7, reason = "user pressed Esc" } })
  dones[7]("too late")
  eq(responses, {})

  -- Cancelling an unknown id, or one again, does nothing.
  server:handle_line([[{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":7}}]], send)
  server:handle_line([[{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":"x"}}]], send)
  eq(#seen.cancelled, 1)
  eq(responses, {})

  -- The id can be used again once its call is over.
  server:handle_line([[{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"wait"}}]], send)
  dones[7]("now")
  eq(responses, { text_result(7, "now", false) })
end

T["the done of a cancelled call does not answer a later call with its id"] = function()
  local dones = {}
  local server = new_server({
    tools = {
      wait = {
        tool = { name = "wait" },
        run = function(args, done)
          dones[args.n] = done
        end,
      },
    },
  })
  local responses = {}
  local function send(line)
    table.insert(responses, vim.json.decode(line))
  end
  for _, line in ipairs({
    [[{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"wait","arguments":{"n":"first"}}}]],
    [[{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":5}}]],
    [[{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"wait","arguments":{"n":"second"}}}]],
  }) do
    server:handle_line(line, send)
  end
  dones.first("stale")
  eq(responses, {})
  dones.second("fresh")
  eq(responses, { text_result(5, "fresh", false) })
end

T["a schema without a type is listed as an object"] = function()
  local server = new_server({
    tools = { untyped = { tool = { name = "untyped", input_schema = vim.empty_dict() }, run = function() end } },
  })
  local sent = feed(server, { [[{"jsonrpc":"2.0","id":1,"method":"tools/list"}]] })
  eq(sent[1].result.tools[1].inputSchema, { type = "object", properties = EMPTY })
end

T["arrays are not objects"] = MiniTest.new_set({
  parametrize = {
    {
      [[{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"echo","arguments":[1,2]}}]],
      err(1, -32602, "tools/call: arguments must be an object"),
    },
    {
      [[{"jsonrpc":"2.0","id":2,"method":"prompts/get","params":{"name":"x","arguments":["a"]}}]],
      err(2, -32602, "prompts/get: arguments must be an object"),
    },
    { [[{"jsonrpc":"2.0","id":3,"method":"ping","params":[1]}]], err(3, -32602, "ping: params must be an object") },
  },
})

T["arrays are not objects"]["as params or arguments"] = function(line, expected)
  eq(feed(new_server(), { line }), { expected })
end

T["a call whose id is pending is rejected"] = function()
  local server = new_server({
    tools = { wait = { tool = { name = "wait" }, run = function() end } },
  })
  local line = [[{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"wait"}}]]
  eq(feed(server, { line, line }), { err(1, -32600, "tools/call: id 1 is in use") })
end

T["a failing tools/list"] = MiniTest.new_set({
  parametrize = {
    {
      "returns an error",
      function()
        return nil, "no parent"
      end,
      "tools/list: no parent",
    },
    {
      "throws",
      function()
        error("boom", 0)
      end,
      "tools/list: boom",
    },
  },
})

T["a failing tools/list"]["is an internal error"] = function(_, list, message)
  local server = protocol.Server.new({ name = "duet", version = "0", tools = { list = list, call = function() end } })
  eq(feed(server, { [[{"jsonrpc":"2.0","id":1,"method":"tools/list"}]] }), { err(1, -32603, message) })
end

local PROMPTS = {
  list = function()
    return {
      {
        name = "review",
        description = "Review the changes",
        arguments = { { name = "focus", description = "What to look at", required = false } },
      },
      { name = "hello" },
    }
  end,
  get = function(name, args)
    if name == "review" then
      return {
        description = "Review",
        messages = {
          { role = "user", content = { type = "text", text = "Review " .. (args.focus or "everything") } },
        },
      }
    elseif name == "hello" then
      return "Hello"
    elseif name == "broken" then
      return nil, "broken: no template"
    end
    return nil, protocol.rpc_error(protocol.errors.INVALID_PARAMS, "unknown prompt: " .. name)
  end,
}

T["prompts"] = MiniTest.new_set({
  parametrize = {
    {
      "prompts/list",
      [[{"jsonrpc":"2.0","id":1,"method":"prompts/list"}]],
      result(1, {
        prompts = {
          {
            name = "review",
            description = "Review the changes",
            arguments = { { name = "focus", description = "What to look at", required = false } },
          },
          { name = "hello" },
        },
      }),
    },
    {
      "prompts/get with arguments",
      [[{"jsonrpc":"2.0","id":2,"method":"prompts/get","params":{"name":"review","arguments":{"focus":"tests"}}}]],
      result(2, {
        description = "Review",
        messages = { { role = "user", content = { type = "text", text = "Review tests" } } },
      }),
    },
    {
      "prompts/get of a string prompt",
      [[{"jsonrpc":"2.0","id":3,"method":"prompts/get","params":{"name":"hello"}}]],
      result(3, { messages = { { role = "user", content = { type = "text", text = "Hello" } } } }),
    },
    {
      "prompts/get of an unknown prompt",
      [[{"jsonrpc":"2.0","id":4,"method":"prompts/get","params":{"name":"nope"}}]],
      err(4, -32602, "unknown prompt: nope"),
    },
    {
      "prompts/get of a prompt that fails",
      [[{"jsonrpc":"2.0","id":5,"method":"prompts/get","params":{"name":"broken"}}]],
      err(5, -32603, "prompts/get: broken: no template"),
    },
    {
      "prompts/get without a name",
      [[{"jsonrpc":"2.0","id":6,"method":"prompts/get","params":{}}]],
      err(6, -32602, "prompts/get: name must be a string"),
    },
  },
})

T["prompts"]["get the exact responses"] = function(_, line, expected)
  local server = new_server({ prompts = PROMPTS })
  eq(feed(server, { line }), { expected })
end

T["a server without providers has no tools and no prompts"] = function()
  local server = protocol.Server.new({ name = "duet", version = "0" })
  eq(
    feed(server, {
      [[{"jsonrpc":"2.0","id":1,"method":"tools/list"}]],
      [[{"jsonrpc":"2.0","id":2,"method":"prompts/list"}]],
      [[{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"x"}}]],
      [[{"jsonrpc":"2.0","id":4,"method":"prompts/get","params":{"name":"y"}}]],
    }),
    {
      result(1, { tools = EMPTY }),
      result(2, { prompts = EMPTY }),
      err(3, -32602, "unknown tool: x"),
      err(4, -32602, "unknown prompt: y"),
    }
  )
end

local FFFD = "\239\191\189"

T["invalid UTF-8"] = MiniTest.new_set({
  parametrize = {
    { "ascii is unchanged", "plain text\n", "plain text\n" },
    { "empty is unchanged", "", "" },
    {
      "valid multi-byte text is unchanged",
      "é — ❯ 𝄞 \244\143\191\191 \239\191\189",
      "é — ❯ 𝄞 \244\143\191\191 \239\191\189",
    },
    { "\\xff", "a\255b", "a" .. FFFD .. "b" },
    { "\\xfe\\xff", "\254\255", FFFD .. FFFD },
    { "lone continuation", "a\128b", "a" .. FFFD .. "b" },
    { "two lone continuations", "\128\191", FFFD .. FFFD },
    { "truncated 2-byte at the end", "a\195", "a" .. FFFD },
    { "truncated 3-byte before ascii", "\226\130x", FFFD .. "x" },
    { "truncated 4-byte before a valid char", "\240\159\152é", FFFD .. "é" },
    { "lead after a lead", "\195\195\169", FFFD .. "é" },
    { "overlong 2-byte (C0 80)", "\192\128", FFFD .. FFFD },
    { "overlong 3-byte (E0 80 80)", "\224\128\128", FFFD .. FFFD .. FFFD },
    { "overlong 4-byte (F0 80 80 80)", "\240\128\128\128", FFFD .. FFFD .. FFFD .. FFFD },
    { "surrogate (ED A0 80)", "\237\160\128", FFFD .. FFFD .. FFFD },
    { "above U+10FFFF (F4 90 80 80)", "\244\144\128\128", FFFD .. FFFD .. FFFD .. FFFD },
    { "F5 is never a lead", "\245\128", FFFD .. FFFD },
    { "valid text around invalid bytes", "é\255ü\128❯", "é" .. FFFD .. "ü" .. FFFD .. "❯" },
  },
})

T["invalid UTF-8"]["becomes U+FFFD"] = function(_, input, expected)
  local out = protocol.to_utf8(input)
  eq(out, expected)
  eq(h.is_utf8(out), true)
  -- The test's own check agrees on the input.
  eq(h.is_utf8(input), input == expected)
end

T["a response with invalid UTF-8 is valid JSON, keys and nested strings included"] = function()
  local server = new_server()
  local sent = feed_raw(server, {
    vim.json.encode({
      jsonrpc = "2.0",
      id = 1,
      method = "tools/call",
      params = { name = "echo", arguments = { text = "latin1: caf\233 \255" } },
    }),
  })
  eq(#sent, 1)
  eq(h.is_utf8(sent[1]), true)
  eq(vim.json.decode(sent[1]).result.content[1].text, "latin1: caf" .. FFFD .. " " .. FFFD)

  local empty = vim.empty_dict()
  local msg = { result = { ["k\255"] = { "v\128" }, empty = empty } }
  local line = assert(protocol.encode(msg))
  eq(vim.json.decode(line), { result = { ["k" .. FFFD] = { "v" .. FFFD }, empty = EMPTY } })
  eq(line:find('"empty":{}', 1, true) ~= nil, true)
  -- The message itself is left alone.
  eq(msg.result["k\255"], { "v\128" })
  eq(getmetatable(msg.result.empty), getmetatable(empty))
  -- A table whose metatable is protected still encodes.
  local locked = setmetatable({ text = "x\255" }, { __metatable = "locked" })
  eq(vim.json.decode(assert(protocol.encode({ result = locked }))), { result = { text = "x" .. FFFD } })
end

T["a response that cannot be encoded becomes an internal error"] = function()
  local server = new_server({
    tools = {
      bad = {
        tool = { name = "bad", input_schema = { type = "object", default = print } },
        run = function() end,
      },
    },
  })
  local sent = feed(server, { [[{"jsonrpc":"2.0","id":1,"method":"tools/list"}]] })
  eq(#sent, 1)
  eq(sent[1].id, 1)
  eq(sent[1].error.code, -32603)
end

T["runs under nvim -l without the editor or duet"] = function()
  local dir = h.tmp_dir()
  local script = dir .. "/run.lua"
  vim.fn.writefile({
    "local before = vim.tbl_keys(package.loaded)",
    "local protocol = dofile(_G.arg[1])",
    "local server = protocol.Server.new({ name = 'duet', version = '0' })",
    "for _, line in ipairs({",
    [=[  [[{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}]],]=],
    [=[  [[{"jsonrpc":"2.0","id":2,"method":"tools/list"}]],]=],
    "}) do",
    "  server:handle_line(line, function(text) io.stdout:write(text) end)",
    "end",
    "local after = vim.tbl_keys(package.loaded)",
    "io.stdout:write(#after - #before, ' ', #vim.api.nvim_list_uis(), '\\n')",
  }, script)
  local path = vim.fn.fnamemodify("bridge/protocol.lua", ":p")
  local out = h.run({ vim.v.progpath, "--clean", "-l", script, path }, dir, h.isolated_env(dir))
  local lines = vim.split(out, "\n", { trimempty = true })
  eq(#lines, 3)
  eq(vim.json.decode(lines[1]).result.protocolVersion, "2025-03-26")
  eq(vim.json.decode(lines[2]), result(2, { tools = EMPTY }))
  -- Loading it adds no module, and there is no UI.
  eq(lines[3], "0 0")
end

return T
