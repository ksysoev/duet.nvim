-- demo/mock.lua and demo/mock/: the demo's mock of the Messages API. The pure parts on small
-- inputs (the HTTP parser and responses, fixture parsing and loading, request signatures, the
-- replay's sequence and its errors, SSE events), then the server itself, replaying a fixture to
-- a raw TCP client.
local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

---@type demo.mock.Http
local http = dofile("demo/mock/http.lua")
---@type demo.mock.Fixtures
local fixtures = dofile("demo/mock/fixture.lua")

local T = MiniTest.new_set()

---eq() of a table-driven case, its name in the message.
---@param name string
---@param got any
---@param want any
local function check(name, got, want)
  eq({ name, got }, { name, want })
end

---A Messages API request body.
---@param model string
---@param tools string[]
---@param messages integer
---@return string
local function request(model, tools, messages)
  local body = { model = model, messages = {}, stream = true }
  if #tools > 0 then
    body.tools = {}
    for _, name in ipairs(tools) do
      body.tools[#body.tools + 1] = { name = name, input_schema = { type = "object" } }
    end
  end
  for i = 1, messages do
    body.messages[i] = { role = i % 2 == 1 and "user" or "assistant", content = "m" .. i }
  end
  return vim.json.encode(body)
end

---A reply of a fixture.
---@param n integer
---@param model string
---@param tools string[]
---@param messages integer
---@return demo.Reply
local function reply(n, model, tools, messages)
  return {
    file = ("%03d.sse"):format(n),
    model = model,
    tools = tools,
    messages = messages,
    status = 200,
    content_type = "text/event-stream",
    body = ('event: message_start\ndata: {"n":%d}\n\n'):format(n),
  }
end

---A fixture of `replies` for clip "review".
---@param replies demo.Reply[]
---@return demo.Fixture
local function fixture(replies)
  return { clip = "review", claude_version = "2.1.346", commit = "abc", replies = replies }
end

---Write a fixture directory: fixture.json and each reply's body.
---@param fx demo.Fixture
---@return string dir
local function write_fixture(fx)
  local dir = h.tmp_dir()
  h.write_file(dir, "fixture.json", fixtures.encode(fx))
  for _, r in ipairs(fx.replies) do
    h.write_file(dir, r.file, r.body)
  end
  return dir
end

T["http parser"] = MiniTest.new_set()

T["http parser"]["takes requests in pieces"] = function()
  local cases = {
    {
      name = "content-length, one feed",
      feeds = { "POST /v1/messages?beta=true HTTP/1.1\r\nHost: x\r\nContent-Length: 5\r\n\r\nhello" },
      want = { { "POST", "/v1/messages?beta=true", "/v1/messages", "hello" } },
    },
    {
      name = "split inside the head and the body",
      feeds = { "POST /v1/mess", "ages HTTP/1.1\r\nContent-Le", "ngth: 5\r\n\r\nhe", "llo" },
      want = { { "POST", "/v1/messages", "/v1/messages", "hello" } },
    },
    {
      name = "two requests, keep-alive",
      feeds = { "GET /a HTTP/1.1\r\n\r\nPOST /b HTTP/1.1\r\ncontent-length: 2\r\n\r\nhi" },
      want = { { "GET", "/a", "/a", "" }, { "POST", "/b", "/b", "hi" } },
    },
    {
      name = "chunked",
      feeds = { "POST /c HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n", "2\r\nde\r\n0\r\n\r\n" },
      want = { { "POST", "/c", "/c", "abcde" } },
    },
    {
      name = "an incomplete body waits",
      feeds = { "POST /d HTTP/1.1\r\nContent-Length: 10\r\n\r\nabc" },
      want = {},
    },
  }
  for _, case in ipairs(cases) do
    local parser = http.parser()
    local got = {}
    for _, data in ipairs(case.feeds) do
      local reqs, err = parser:feed(data)
      check(case.name, err, nil)
      for _, req in ipairs(assert(reqs, err)) do
        got[#got + 1] = { req.method, req.target, req.path, req.body }
      end
    end
    check(case.name, got, case.want)
  end
end

T["http parser"]["headers: lower-case names, repeats joined"] = function()
  local reqs = assert(http.parser():feed("GET / HTTP/1.1\r\nX-A: 1\r\nx-a: 2\r\nAnthropic-Beta:  b1 \r\n\r\n"))
  eq(reqs[1].headers, { ["x-a"] = "1, 2", ["anthropic-beta"] = "b1" })
end

T["http parser"]["fails on what is not HTTP, and stays failed"] = function()
  local cases = {
    { name = "request line", data = "HELLO\r\n\r\n", err = "bad request line" },
    { name = "header", data = "GET / HTTP/1.1\r\nno colon\r\n\r\n", err = "bad header line" },
    { name = "length", data = "GET / HTTP/1.1\r\nContent-Length: x\r\n\r\n", err = "bad content-length" },
    { name = "chunk", data = "GET / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\n", err = "bad chunk size" },
    {
      name = "chunk end",
      data = "GET / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n2\r\nabXY0\r\n\r\n",
      err = "does not end with CRLF",
    },
  }
  for _, case in ipairs(cases) do
    local parser = http.parser()
    local reqs, err = parser:feed(case.data)
    check(case.name, reqs, nil)
    check(case.name .. ": " .. tostring(err), err and err:find(case.err, 1, true) ~= nil, true)
    local _, again = parser:feed("GET / HTTP/1.1\r\n\r\n")
    check(case.name, again, err)
  end
end

T["http response"] = function()
  eq(
    http.response(200, { ["content-type"] = "text/event-stream" }, "abc"),
    "HTTP/1.1 200 OK\r\ncontent-type: text/event-stream\r\ncontent-length: 3\r\n\r\nabc"
  )
  eq(http.head(404, {}, 0), "HTTP/1.1 404 Not Found\r\ncontent-length: 0\r\n\r\n")
end

T["signature"] = function()
  local cases = {
    {
      name = "main turn",
      body = request("claude-sonnet-5-5", { "Read", "Edit" }, 3),
      want = { model = "claude-sonnet-5-5", tools = { "Read", "Edit" }, messages = 3 },
    },
    {
      name = "no tools",
      body = request("claude-haiku-5-5", {}, 1),
      want = { model = "claude-haiku-5-5", tools = {}, messages = 1 },
    },
    { name = "not JSON", body = "{", err = "not a JSON object" },
    { name = "no model", body = '{"messages":[]}', err = "no model" },
  }
  for _, case in ipairs(cases) do
    local sig, err = fixtures.signature(case.body)
    check(case.name, sig, case.want)
    check(case.name, err and err:find(case.err, 1, true) ~= nil or nil, case.err and true or nil)
  end
  eq(fixtures.kind({ model = "m", tools = { "a", "b" }, messages = 4 }), "m [a,b]")
end

T["fixture"] = MiniTest.new_set()

T["fixture"]["encode and parse round-trip"] = function()
  local fx = fixture({ reply(1, "m", {}, 1), reply(2, "m", { "Read", "Edit" }, 3) })
  fx.duet = "def"
  local text = fixtures.encode(fx)
  -- One reply per line.
  eq(#vim.split(vim.trim(text), "\n"), 10)
  local parsed = assert(fixtures.parse(text))
  for _, r in ipairs(fx.replies) do
    r.body = nil
  end
  eq(parsed, fx)
end

T["fixture"]["parse refuses a broken fixture.json"] = function()
  local good = { file = "001.sse", model = "m", tools = {}, messages = 1, status = 200, content_type = "x" }
  local function with(changes)
    return vim.json.encode(vim.tbl_extend("force", {
      clip = "review",
      claude_version = "1",
      commit = "c",
      replies = { good },
    }, changes))
  end
  local cases = {
    { name = "not JSON", text = "[", err = "not a JSON object" },
    { name = "no clip", text = with({ clip = "" }), err = "clip is missing" },
    { name = "no version", text = with({ claude_version = vim.NIL }), err = "claude_version is missing" },
    { name = "no replies", text = with({ replies = {} }), err = "no replies" },
    {
      name = "a reply without messages",
      text = with({ replies = { vim.tbl_extend("force", good, { messages = "3" }) } }),
      err = "reply 1: messages is not a number",
    },
    {
      name = "a plan file that is not a string",
      text = with({ replies = { vim.tbl_extend("force", good, { plan_file = 3 }) } }),
      err = "reply 1: plan_file is not a string",
    },
    {
      name = "a file outside the fixture",
      text = with({ replies = { good, vim.tbl_extend("force", good, { file = "../x.sse" }) } }),
      err = 'reply 2: file "../x.sse" is not a plain file name',
    },
  }
  for _, case in ipairs(cases) do
    local fx, err = fixtures.parse(case.text)
    check(case.name, fx, nil)
    check(case.name .. ": " .. tostring(err), err and err:find(case.err, 1, true) ~= nil, true)
  end
end

T["fixture"]["a reply's plan file round-trips, on its line"] = function()
  local fx = fixture({ reply(1, "m", {}, 1), reply(2, "m", { "Write" }, 3) })
  fx.replies[2].plan_file = "/tmp/scene/plans/plan-quiet-otter.md"
  local text = fixtures.encode(fx)
  eq(#vim.split(vim.trim(text), "\n"), 9)
  eq(text:find('"plan_file": "/tmp/scene/plans/plan-quiet-otter.md" }', 1, true) ~= nil, true)
  local parsed = assert(fixtures.parse(text))
  eq(parsed.replies[1].plan_file, nil)
  eq(parsed.replies[2].plan_file, "/tmp/scene/plans/plan-quiet-otter.md")
end

T["fixture"]["load reads each reply's body"] = function()
  local fx = fixture({ reply(1, "m", {}, 1), reply(2, "m", { "Read" }, 3) })
  local dir = write_fixture(fx)
  local loaded = assert(fixtures.load(dir))
  eq(loaded.replies[2].body, fx.replies[2].body)

  local none, none_err = fixtures.load(dir .. "/nowhere")
  eq(none, nil)
  eq(none_err and none_err:find("no fixture at", 1, true) ~= nil, true)

  os.remove(dir .. "/002.sse")
  local missing, err = fixtures.load(dir)
  eq(missing, nil)
  eq(err, "reply 2: 002.sse is missing")
end

T["replay"] = MiniTest.new_set()

T["replay"]["hands out the replies in order, per kind"] = function()
  local tools = { "Read", "Edit" }
  local fx = fixture({
    reply(1, "haiku", {}, 1),
    reply(2, "sonnet", tools, 1),
    reply(3, "haiku", {}, 1),
    reply(4, "sonnet", tools, 3),
  })
  local cases = {
    { name = "recorded order", order = { 1, 2, 3, 4 } },
    -- A side request (no tools) that comes after the main turn's next request this time.
    { name = "side request late", order = { 2, 1, 4, 3 } },
  }
  for _, case in ipairs(cases) do
    local replay = fixtures.replay(fx)
    for _, n in ipairs(case.order) do
      local r = fx.replies[n]
      local got, err = replay:next({ model = r.model, tools = r.tools, messages = r.messages })
      check(case.name, err, nil)
      check(case.name, assert(got).file, r.file)
    end
    check(case.name, replay:left(), {})
  end
end

T["replay"]["fails on a request the fixture cannot answer, naming the clip and the request"] = function()
  local tools = { "Read" }
  local fx = fixture({ reply(1, "sonnet", tools, 1), reply(2, "sonnet", tools, 3), reply(3, "sonnet", tools, 5) })
  local cases = {
    {
      name = "a reply removed: the next request has more messages",
      requests = { { "sonnet", tools, 1 }, { "sonnet", tools, 3 }, { "sonnet", tools, 5 } },
      remove = 2,
      at = 2,
      err = "review: request 2 (sonnet with 1 tools and 3 messages) does not match recorded reply 2, whose request had 5 messages",
    },
    {
      name = "beyond the end",
      requests = { { "sonnet", tools, 1 }, { "sonnet", tools, 3 }, { "sonnet", tools, 5 }, { "sonnet", tools, 7 } },
      at = 4,
      err = "review: request 4 (sonnet with 1 tools and 7 messages): the fixture has no reply left for it (3 recorded)",
    },
    {
      name = "another tool list",
      requests = { { "sonnet", { "Read", "Write" }, 1 } },
      at = 1,
      err = "review: request 1 (sonnet with 2 tools and 1 messages): the fixture has no reply left for it (3 recorded)",
    },
    {
      name = "another model",
      requests = { { "opus", tools, 1 } },
      at = 1,
      err = "review: request 1 (opus with 1 tools and 1 messages): the fixture has no reply left for it (3 recorded)",
    },
  }
  for _, case in ipairs(cases) do
    local replies = vim.deepcopy(fx.replies)
    if case.remove then
      table.remove(replies, case.remove)
    end
    local replay = fixtures.replay(fixture(replies))
    for i, req in ipairs(case.requests) do
      local got, err = replay:next({ model = req[1], tools = req[2], messages = req[3] })
      if i < case.at then
        check(case.name, err, nil)
      else
        check(case.name, got, nil)
        check(case.name, err, case.err .. ": record the clip again with `mise run demo:record review`")
        break
      end
    end
    -- Failed for good: the next request gets the same error.
    local _, again = replay:next({ model = "sonnet", tools = tools, messages = 1 })
    check(case.name, again and again:find(case.err, 1, true) == 1, true)
  end
end

T["sse events"] = function()
  local cases = {
    {
      name = "events with their blank line",
      body = "event: a\ndata: 1\n\nevent: b\ndata: 2\n\n",
      want = { "event: a\ndata: 1\n\n", "event: b\ndata: 2\n\n" },
    },
    { name = "crlf", body = "data: 1\r\n\r\ndata: 2\r\n\r\n", want = { "data: 1\r\n\r\n", "data: 2\r\n\r\n" } },
    { name = "an unended last event", body = "data: 1\n\ndata: 2", want = { "data: 1\n\n", "data: 2" } },
    { name = "empty", body = "", want = {} },
  }
  for _, case in ipairs(cases) do
    local events = fixtures.events(case.body)
    check(case.name, events, case.want)
    check(case.name, table.concat(events), case.body)
  end
end

T["scrub"] = function()
  local cases = {
    { name = "none", text = "plain", secrets = { "sk-secret-1" }, want = "plain", count = 0 },
    {
      name = "each occurrence of each",
      text = "a sk-secret-1 b sk-secret-1 c tok-secret-2",
      secrets = { "sk-secret-1", "tok-secret-2" },
      want = "a <redacted> b <redacted> c <redacted>",
      count = 3,
    },
    {
      name = "magic characters",
      text = "x%a.b(c)%a.b(c)",
      secrets = { "%a.b(c)%" },
      want = "x<redacted>a.b(c)",
      count = 1,
    },
    { name = "short or empty secrets left alone", text = "abc", secrets = { "", "abc" }, want = "abc", count = 0 },
  }
  for _, case in ipairs(cases) do
    local got, count = fixtures.scrub(case.text, case.secrets)
    check(case.name, { got, count }, { case.want, case.count })
  end
end

T["error body"] = function()
  eq(
    vim.json.decode(fixtures.error_body("no reply")),
    { type = "error", error = { type = "invalid_request_error", message = "no reply" } }
  )
end

T["server"] = MiniTest.new_set()

---Start the mock on a fixture; gives its state dir, port and process.
---@param dir string the fixture
---@param mode? "replay"|"record" default replay
---@param env? table<string,string> more environment
---@return string state
---@return integer port
---@return vim.SystemObj proc
local function start_mock(dir, mode, env)
  local state = h.tmp_dir()
  local proc = vim.system(
    { vim.v.progpath, "--clean", "-l", "demo/mock.lua", mode or "replay", dir, state },
    { env = vim.tbl_extend("force", { DEMO_CLIP = "review", DEMO_STREAM_MS = "1" }, env or {}) }
  )
  h.wait(function()
    return vim.uv.fs_stat(state .. "/port") ~= nil and vim.fn.readfile(state .. "/port")[1] ~= nil
  end, 10000)
  return state, assert(tonumber(vim.fn.readfile(state .. "/port")[1])), proc
end

---Send one request on a new connection; gives a function that waits for the whole response
---(Content-Length) and returns it.
---@param port integer
---@param raw string
---@return fun(): string
local function send(port, raw)
  local tcp = assert(vim.uv.new_tcp())
  local got, done = "", false
  tcp:connect("127.0.0.1", port, function(err)
    assert(not err, err)
    tcp:read_start(function(_, data)
      if data then
        got = got .. data
        local head_end = got:find("\r\n\r\n", 1, true)
        local length = tonumber(got:match("content%-length: (%d+)"))
        if head_end and length and #got >= head_end + 3 + length then
          done = true
        end
      else
        done = true
      end
    end)
    tcp:write(raw)
  end)
  return function()
    h.wait(function()
      return done
    end, 10000)
    tcp:close()
    return got
  end
end

---Send one request on a new connection and read the whole response.
---@param port integer
---@param raw string
---@return string response
local function exchange(port, raw)
  return send(port, raw)()
end

---A POST /v1/messages of `body`.
---@param body string
---@return string
local function post(body)
  return ("POST /v1/messages?beta=true HTTP/1.1\r\nHost: x\r\nContent-Type: application/json\r\nContent-Length: %d\r\n\r\n%s"):format(
    #body,
    body
  )
end

T["server"]["replays the fixture and fails on a request beyond it"] = function()
  local fx = fixture({ reply(1, "sonnet", { "Read" }, 1) })
  fx.replies[1].body = "event: message_start\ndata: {}\n\nevent: message_stop\ndata: {}\n\n"
  local dir = write_fixture(fx)
  local state, port, proc = start_mock(dir)

  local first = exchange(port, post(request("sonnet", { "Read" }, 1)))
  eq(first:match("^HTTP/1.1 (%d+)"), "200")
  eq(first:match("content%-type: ([^\r]+)"), "text/event-stream")
  eq(first:sub(-#fx.replies[1].body), fx.replies[1].body)

  -- Not a model request: answered, no reply used up.
  eq(exchange(port, "GET /v1/models HTTP/1.1\r\n\r\n"):match("^HTTP/1.1 (%d+)"), "404")

  local second = exchange(port, post(request("sonnet", { "Read" }, 3)))
  eq(second:match("^HTTP/1.1 (%d+)"), "400")
  local message = "review: request 2 (sonnet with 1 tools and 3 messages): the fixture has no reply left for it"
  eq(second:find(message, 1, true) ~= nil, true)
  eq(vim.fn.readfile(state .. "/error")[1]:find(message, 1, true), 1)

  h.write_file(state, "stop", "")
  local res = proc:wait(h.timeout(5000))
  eq(res.code, 0)
end

T["server"]["records through the API in the requests' order, the credential kept off argv and disk"] = function()
  -- The "API" is a replay mock of a recorded fixture: record writes the same fixture again.
  local tools = { "Read" }
  local fx = fixture({ reply(1, "sonnet", tools, 1), reply(2, "haiku", {}, 1), reply(3, "sonnet", tools, 3) })
  -- A reply that quotes the credential: the take and the fixture get it redacted.
  fx.replies[2].body = 'event: content_block_delta\ndata: {"text":"key sk-test-secret"}\n\n'
  local function scrubbed(body)
    return (fixtures.scrub(body, { "sk-test-secret" }))
  end
  local api_state, api_port, api = start_mock(write_fixture(fx))
  local out = h.tmp_dir() .. "/review"
  local state, port, proc = start_mock(out, "record", {
    DEMO_UPSTREAM = ("http://127.0.0.1:%d"):format(api_port),
    DEMO_CLAUDE_VERSION = "2.1.346",
    DEMO_COMMIT = "abc",
    ANTHROPIC_API_KEY = "sk-test-secret",
  })

  for _, r in ipairs(fx.replies) do
    local got = exchange(port, post(request(r.model, r.tools, r.messages)))
    eq(got:match("^HTTP/1.1 (%d+)"), "200")
    eq(got:sub(-#scrubbed(r.body)), scrubbed(r.body))
  end
  -- Not a model request: never sent on.
  eq(exchange(port, "GET /api/oauth/profile HTTP/1.1\r\n\r\n"):match("^HTTP/1.1 (%d+)"), "404")

  local recorded = assert(fixtures.load(out))
  for i, r in ipairs(recorded.replies) do
    eq({ r.file, r.model, r.tools, r.messages, r.body }, {
      fx.replies[i].file,
      fx.replies[i].model,
      fx.replies[i].tools,
      fx.replies[i].messages,
      scrubbed(fx.replies[i].body),
    })
  end
  eq({ recorded.clip, recorded.claude_version, recorded.commit }, { "review", "2.1.346", "abc" })
  eq(vim.uv.fs_stat(state .. "/error"), nil)

  -- A request the API cannot answer (beyond its fixture: a 400) fails the recording.
  local bad = exchange(port, post(request("sonnet", tools, 5)))
  eq(bad:match("^HTTP/1.1 (%d+)"), "400")
  eq(vim.fn.readfile(state .. "/error")[1]:find("review: request 4: the API answered 400", 1, true), 1)
  eq(#assert(fixtures.load(out)).replies, 3)

  h.write_file(state, "stop", "")
  eq(proc:wait(h.timeout(5000)).code, 0)
  -- The credential file is gone, and no file of the fixture or the state holds the key.
  eq(vim.uv.fs_stat(state .. "/credential"), nil)
  for _, dir in ipairs({ out, state }) do
    for _, name in ipairs(vim.fn.readdir(dir)) do
      local text = table.concat(vim.fn.readfile(dir .. "/" .. name, "b"), "\n")
      eq({ name, text:find("sk-test-secret", 1, true) }, { name, nil })
    end
  end
  h.write_file(api_state, "stop", "")
  eq(api:wait(h.timeout(5000)).code, 0)
end

T["server"]["records replies in the order their requests came, a slow one first"] = function()
  local tools = { "Read" }
  local fx = fixture({ reply(1, "sonnet", tools, 1), reply(2, "haiku", {}, 1) })
  -- The first reply streams in many events, so it ends after the second.
  fx.replies[1].body = string.rep("event: ping\ndata: {}\n\n", 12)
  local api_state, api_port, api = start_mock(write_fixture(fx), "replay", { DEMO_STREAM_MS = "100" })
  local out = h.tmp_dir() .. "/review"
  local state, port, proc = start_mock(out, "record", {
    DEMO_UPSTREAM = ("http://127.0.0.1:%d"):format(api_port),
    ANTHROPIC_API_KEY = "sk-test-secret",
  })

  local first = send(port, post(request("sonnet", tools, 1)))
  h.wait(function()
    local log = table.concat(vim.fn.readfile(state .. "/requests.log"), "\n")
    return log:find("POST", 1, true) ~= nil
  end)
  local second = exchange(port, post(request("haiku", {}, 1)))
  eq(second:match("^HTTP/1.1 (%d+)"), "200")
  -- The second is in, the first not yet: fixture.json lists none (its first slot is in flight).
  local in_flight = vim.uv.fs_stat(out .. "/fixture.json") and vim.fn.readfile(out .. "/fixture.json") or {}
  eq(table.concat(in_flight, "\n"):find('"file"', 1, true), nil)
  eq(first():match("^HTTP/1.1 (%d+)"), "200")

  local recorded = assert(fixtures.load(out))
  eq({ recorded.replies[1].model, recorded.replies[2].model }, { "sonnet", "haiku" })
  eq(recorded.replies[1].body, fx.replies[1].body)

  h.write_file(state, "stop", "")
  eq(proc:wait(h.timeout(5000)).code, 0)
  h.write_file(api_state, "stop", "")
  eq(api:wait(h.timeout(5000)).code, 0)
end

T["server"]["record: the OAuth token reaches curl in a file, with its beta flag; an error event fails"] = function()
  -- A curl that records its arguments, writes a response head and prints $FAKE_BODY.
  local bin = h.tmp_dir()
  local args_file = bin .. "/args"
  h.write_file(bin, "curl", {
    "#!/bin/sh",
    'for a in "$@"; do printf "%s\\n" "$a"; done >>"$FAKE_ARGS"',
    "head=''",
    'while [ $# -gt 0 ]; do [ "$1" = -D ] && head=$2; shift; done',
    "printf 'HTTP/1.1 200 OK\\r\\ncontent-type: text/event-stream\\r\\n\\r\\n' >\"$head\"",
    "cat >/dev/null",
    'printf "%s" "$FAKE_BODY"',
  })
  vim.fn.setfperm(bin .. "/curl", "rwx------")
  local out = h.tmp_dir() .. "/review"
  local good = "event: message_stop\ndata: {}\n\n"
  local state, port, proc = start_mock(out, "record", {
    PATH = bin .. ":" .. vim.env.PATH,
    FAKE_ARGS = args_file,
    FAKE_BODY = good,
    CLAUDE_CODE_OAUTH_TOKEN = "oat-test-secret",
  })
  local body = request("sonnet", {}, 1)
  local raw = post(body):gsub("Host: x\r\n", "Host: x\r\nAuthorization: Bearer duet-demo\r\nAnthropic-Beta: b1\r\n")
  eq(exchange(port, raw):sub(-#good), good)

  local args = vim.fn.readfile(args_file)
  local joined = table.concat(args, "\n")
  eq(joined:find("oat-test-secret", 1, true), nil)
  eq(joined:find("duet-demo", 1, true), nil)
  eq(vim.tbl_contains(args, "@" .. state .. "/credential"), true)
  eq(vim.tbl_contains(args, "anthropic-beta: b1,oauth-2025-04-20"), true)
  eq(vim.fn.getfperm(state .. "/credential"), "rw-------")
  eq(vim.fn.readfile(state .. "/credential"), { "authorization: Bearer oat-test-secret" })
  h.write_file(state, "stop", "")
  eq(proc:wait(h.timeout(5000)).code, 0)
  eq(vim.uv.fs_stat(state .. "/credential"), nil)

  -- A 200 whose stream ends in an error event (e.g. overloaded) is not a reply to keep.
  local out2 = h.tmp_dir() .. "/review"
  local state2, port2, proc2 = start_mock(out2, "record", {
    PATH = bin .. ":" .. vim.env.PATH,
    FAKE_ARGS = args_file,
    FAKE_BODY = 'event: error\ndata: {"type":"overloaded_error"}\n\n',
    ANTHROPIC_API_KEY = "sk-test-secret",
  })
  exchange(port2, post(body))
  eq(vim.fn.readfile(state2 .. "/error")[1]:find("review: request 1: the API answered 200: event: error", 1, true), 1)
  eq(vim.uv.fs_stat(out2 .. "/fixture.json"), nil)
  h.write_file(state2, "stop", "")
  eq(proc2:wait(h.timeout(5000)).code, 0)
end

T["stream error"] = function()
  eq(
    fixtures.stream_error('event: message_start\ndata: {}\n\nevent: error\ndata: {"x":1}\n\n'),
    'event: error\ndata: {"x":1}'
  )
  eq(fixtures.stream_error("event: message_stop\ndata: {}\n\n"), nil)
end

T["plan file"] = function()
  local cases = {
    {
      name = "plan mode's reminder",
      body = vim.json.encode({
        messages = {
          {
            role = "user",
            content = "No plan file exists yet. You should create your plan at "
              .. "/private/tmp/duet-demo/plans/plan-velvet-thimble.md using the Write tool.",
          },
        },
      }),
      want = "/private/tmp/duet-demo/plans/plan-velvet-thimble.md",
    },
    {
      name = "a tool call's input",
      body = '{"input":{"file_path":"/home/u/.claude/plans/a-b-c.md"}}',
      want = "/home/u/.claude/plans/a-b-c.md",
    },
    { name = "none", body = request("sonnet", { "Read" }, 3), want = nil },
    { name = "not a plan", body = '{"x":"/repo/plans/notes.txt and /repo/plans/"}', want = nil },
  }
  for _, case in ipairs(cases) do
    check(case.name, fixtures.plan_file(case.body), case.want)
  end
end

---An SSE event of `kind` with `data` (JSON-encoded).
---@param kind string
---@param data table
---@param eol? string default "\n"
---@return string
local function sse(kind, data, eol)
  eol = eol or "\n"
  return "event: " .. kind .. eol .. "data: " .. vim.json.encode(data) .. eol .. eol
end

---A delta event of content block `index`.
---@param index integer
---@param kind "text_delta"|"input_json_delta"
---@param s string
---@param eol? string
---@return string
local function delta(index, kind, s, eol)
  local d = { type = kind }
  d[kind == "text_delta" and "text" or "partial_json"] = s
  return sse("content_block_delta", { type = "content_block_delta", index = index, delta = d }, eol)
end

---What a stream's content blocks stream, joined per block, and how many delta events it has.
---@param body string
---@return table<integer, string>
---@return integer
local function streamed(body)
  local blocks, count = {}, 0
  for _, event in ipairs(fixtures.events(body)) do
    local json = event:match("^event: content_block_delta\r?\ndata: (.-)\r?\n\r?\n$")
    if json then
      count = count + 1
      local data = vim.json.decode(json)
      local i = data.index + 1
      blocks[i] = (blocks[i] or "") .. (data.delta.text or data.delta.partial_json)
    end
  end
  return blocks, count
end

T["retarget"] = function()
  local from, to = "/s/plans/plan-a-b.md", "/s/plans/plan-cool-otter.md"
  local start = sse("message_start", { type = "message_start" })
  local stop = sse("message_stop", { type = "message_stop" })
  local cases = {
    {
      name = "a tool call's input cut inside the path",
      body = start
        .. delta(0, "text_delta", "I'll write it.")
        .. delta(1, "input_json_delta", '{"file_path": "/s/pla')
        .. delta(1, "input_json_delta", 'ns/plan-a-b.md", "content": "# Plan"}')
        .. stop,
      blocks = { "I'll write it.", '{"file_path": "' .. to .. '", "content": "# Plan"}' },
      deltas = 2,
    },
    {
      name = "text cut inside the path, crlf",
      body = start
        .. delta(0, "text_delta", "Plan at /s/plans/plan-", "\r\n")
        .. delta(0, "text_delta", "a-b.md.", "\r\n")
        .. stop,
      blocks = { "Plan at " .. to .. "." },
      deltas = 1,
    },
    {
      name = "whole in one event of another kind",
      body = sse("content_block_start", { index = 0, content_block = { input = { file_path = from } } })
        .. delta(0, "input_json_delta", "{}"),
      blocks = { "{}" },
      deltas = 1,
      has = to,
    },
    { name = "a JSON body", body = vim.json.encode({ file_path = from }), blocks = {}, deltas = 0, has = to },
  }
  for _, case in ipairs(cases) do
    local got = fixtures.retarget(case.body, from, to)
    local blocks, deltas = streamed(got)
    check(case.name, blocks, case.blocks)
    check(case.name .. ": deltas", deltas, case.deltas)
    check(case.name .. ": no recorded path", got:find("plan-a-b", 1, true), nil)
    if case.has then
      check(case.name .. ": the take's path", got:find(case.has, 1, true) ~= nil, true)
    end
    check(case.name .. ": crlf kept", got:find("\r\n", 1, true) ~= nil, case.body:find("\r\n", 1, true) ~= nil)
  end

  -- Without the path, or to the same path: byte for byte as it was.
  local other = start
    .. delta(0, "input_json_delta", '{"file_path": "/s/pl')
    .. delta(0, "input_json_delta", 'an.md"}')
    .. stop
  eq(fixtures.retarget(other, from, to), other)
  eq(fixtures.retarget(other, from, from), other)
end

T["server"]["replay names the take's plan file in a reply that names the recorded one"] = function()
  local recorded, take = "/s/plans/plan-a-b.md", "/s/plans/plan-cool-otter.md"
  local fx = fixture({ reply(1, "sonnet", { "Write" }, 1), reply(2, "sonnet", { "Write" }, 3) })
  fx.replies[1].plan_file = recorded
  fx.replies[1].body = delta(0, "input_json_delta", '{"file_path": "/s/plans/pl')
    .. delta(0, "input_json_delta", 'an-a-b.md"}')
  -- A reply recorded without a plan file is sent as it is.
  fx.replies[2].body = delta(0, "text_delta", "see " .. recorded)
  local dir = write_fixture(fx)
  local state, port, proc = start_mock(dir)

  ---@param messages integer
  ---@return string
  local function plan_request(messages)
    local body = vim.json.decode(request("sonnet", { "Write" }, messages))
    body.messages[1].content = "create your plan at " .. take .. " using the Write tool"
    return vim.json.encode(body)
  end
  local first = exchange(port, post(plan_request(1)))
  eq(first:match("^HTTP/1.1 (%d+)"), "200")
  local body = first:sub(first:find("\r\n\r\n", 1, true) + 4)
  eq(#body, tonumber(first:match("content%-length: (%d+)")))
  eq(streamed(body), { '{"file_path": "' .. take .. '"}' })

  local second = exchange(port, post(plan_request(3)))
  eq(second:sub(-#fx.replies[2].body), fx.replies[2].body)
  h.write_file(state, "stop", "")
  eq(proc:wait(h.timeout(5000)).code, 0)
end

T["server"]["fails at start on a fixture with a reply missing"] = function()
  local fx = fixture({ reply(1, "sonnet", {}, 1), reply(2, "sonnet", {}, 3) })
  local dir = write_fixture(fx)
  os.remove(dir .. "/002.sse")
  local state = h.tmp_dir()
  local res = vim
    .system({ vim.v.progpath, "--clean", "-l", "demo/mock.lua", "replay", dir, state }, { env = { DEMO_CLIP = "review" } })
    :wait(h.timeout(10000))
  eq(res.code, 1)
  eq(vim.fn.readfile(state .. "/error"), { "review: reply 2: 002.sse is missing" })
end

return T
