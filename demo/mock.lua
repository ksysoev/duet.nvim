-- The demo's mock of the Messages API, run with `nvim -l` (no Node or Python): a take's Claude Code
-- talks to it through ANTHROPIC_BASE_URL. demo/render.sh starts it.
--
--   nvim -l demo/mock.lua replay <fixture dir> <state dir>
--   nvim -l demo/mock.lua record <fixture dir> <state dir>
--
-- replay answers each POST /v1/messages with the fixture's next reply (demo/mock/fixture.lua),
-- streamed as it was recorded (the plan file a reply names changed to the take's: Claude Code's
-- plan mode names it at random). A request it has no reply for fails the take: the mock answers it
-- with an API error, writes the reason to <state dir>/error, and render.sh stops the take.
-- record sends each model request on to the real API with the maintainer's credentials (curl: the
-- mock's own environment's ANTHROPIC_API_KEY, else CLAUDE_CODE_OAUTH_TOKEN, in a 0600 file of the
-- state dir while it runs), passes the reply through and saves it into the fixture directory
-- (fixture.json rewritten after each reply); an error reply fails the recording. Other requests
-- get a 404 in both modes.
--
-- It listens on 127.0.0.1 at a free port, written to <state dir>/port once it listens, and logs
-- each request to <state dir>/requests.log. It runs until <state dir>/stop exists or the process
-- that started it is gone (nvim -l dies on a SIGTERM before Lua sees it).
-- Environment: DEMO_CLIP (the clip's name), DEMO_CLAUDE_VERSION, DEMO_COMMIT and DEMO_DUET
-- (record: what fixture.json notes), DEMO_STREAM_MS (replay: the pause between two events of a
-- stream, default 8), DEMO_UPSTREAM (record: default https://api.anthropic.com).

local uv = vim.uv
local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
local http = dofile(here .. "/mock/http.lua")
local fixtures = dofile(here .. "/mock/fixture.lua")

local mode, fixture_dir, state_dir = arg[1], arg[2], arg[3]
if not (mode == "replay" or mode == "record") or not fixture_dir or not state_dir then
  -- selene: allow(incorrect_standard_library_use)
  io.stderr:write("usage: nvim -l demo/mock.lua replay|record <fixture dir> <state dir>\n")
  vim.cmd.cquit()
end
local clip = vim.env.DEMO_CLIP or vim.fn.fnamemodify(fixture_dir, ":t")

local log_file = assert(io.open(state_dir .. "/requests.log", "a"))
local function log(fmt, ...)
  log_file:write(os.date("%H:%M:%S ") .. fmt:format(...) .. "\n")
  log_file:flush()
end

local function write_file(path, text)
  local f = assert(io.open(path, "wb"))
  f:write(text)
  f:close()
end

-- The first error is the one render.sh shows: a failed replay keeps failing every request.
local function fail(message)
  if uv.fs_stat(state_dir .. "/error") then
    log("error: %s", message)
    return
  end
  write_file(state_dir .. "/error", message .. "\n")
  log("error: %s", message)
end

local function json_response(status, body)
  return http.response(status, { ["content-type"] = "application/json" }, body)
end

-- --- replay ----------------------------------------------------------------------------------

local replay
if mode == "replay" then
  local fixture, err = fixtures.load(fixture_dir)
  if not fixture then
    fail(("%s: %s"):format(clip, err))
    vim.cmd.cquit()
    return
  end
  replay = fixtures.replay(fixture)
end
local pause = tonumber(vim.env.DEMO_STREAM_MS or "") or 8

---Send a recorded reply: its head, then its events one at a time, so the take shows the reply
---streaming in as it did.
---@param client uv.uv_tcp_t
---@param reply demo.Reply
---@param body string the reply's body as this take gets it
local function send_reply(client, reply, body)
  local headers = { ["content-type"] = reply.content_type }
  if not reply.content_type:find("event%-stream") or pause <= 0 then
    client:write(http.response(reply.status, headers, body))
    return
  end
  client:write(http.head(reply.status, headers, #body))
  local events = fixtures.events(body)
  local i = 0
  local timer = assert(uv.new_timer())
  timer:start(0, pause, function()
    i = i + 1
    if i > #events or client:is_closing() then
      timer:stop()
      timer:close()
      return
    end
    client:write(events[i])
  end)
end

local function answer_replay(client, req)
  local sig, err = fixtures.signature(req.body)
  local reply
  if sig then
    reply, err = replay:next(sig)
  end
  if not reply then
    fail(err)
    client:write(json_response(400, fixtures.error_body("demo mock: " .. err)))
    return
  end
  log("reply %s (%s)", reply.file, fixtures.kind(sig))
  -- Plan mode names its plan file at random: the take's, not the recorded one.
  local body = reply.body --[[@as string]]
  local plan_file = reply.plan_file and fixtures.plan_file(req.body)
  if plan_file and plan_file ~= reply.plan_file then
    body = fixtures.retarget(body, reply.plan_file, plan_file)
    log("reply %s: plan file %s", reply.file, plan_file)
  end
  send_reply(client, reply, body)
end

-- --- record ----------------------------------------------------------------------------------

local recorded ---@type demo.Fixture
if mode == "record" then
  vim.fn.mkdir(fixture_dir, "p")
  for _, name in ipairs(vim.fn.readdir(fixture_dir)) do
    if name == "fixture.json" or name:match("^%d+%.sse$") then
      os.remove(fixture_dir .. "/" .. name)
    end
  end
  recorded = {
    clip = clip,
    claude_version = vim.env.DEMO_CLAUDE_VERSION or "unknown",
    commit = vim.env.DEMO_COMMIT or "unknown",
    duet = vim.env.DEMO_DUET,
    replies = {},
  }
end
local upstream = vim.env.DEMO_UPSTREAM or "https://api.anthropic.com"

-- The request headers sent on: Claude Code's own, but for its (dummy) credential and what curl
-- sets itself. No accept-encoding, so the reply is saved as the API's plain text.
local DROP = {
  host = true,
  ["content-length"] = true,
  connection = true,
  ["accept-encoding"] = true,
  ["transfer-encoding"] = true,
  authorization = true,
  ["x-api-key"] = true,
}

---The credential header for the real API, in a file only this user can read (curl reads it with
---`-H @file`: not on its argv, where `ps` shows it), and the beta flag it needs; nil and why without
---one.
---@param path string
---@return string|nil beta
---@return string|nil err
local function write_credential(path)
  local key, token = vim.env.ANTHROPIC_API_KEY, vim.env.CLAUDE_CODE_OAUTH_TOKEN
  local header, beta
  if key and key ~= "" then
    header = "x-api-key: " .. key
  elseif token and token ~= "" then
    header, beta = "authorization: Bearer " .. token, "oauth-2025-04-20"
  else
    return nil, "record needs ANTHROPIC_API_KEY or CLAUDE_CODE_OAUTH_TOKEN (claude setup-token) in its environment"
  end
  local fd = assert(uv.fs_open(path, "w", tonumber("600", 8)))
  uv.fs_write(fd, header .. "\n")
  uv.fs_close(fd)
  return beta or ""
end

---curl's arguments for one request: Claude Code's headers, the credential from `credential_file`.
---@param req demo.http.Request
---@param header_file string where curl writes the response's head
---@param credential_file string
---@param oauth_beta string the beta flag the credential needs, or ""
---@return string[]
local function curl_args(req, header_file, credential_file, oauth_beta)
  local args = { "curl", "-sS", "--http1.1", "-X", req.method, "-D", header_file, "-o", "-" }
  local beta
  for name, value in pairs(req.headers) do
    if name == "anthropic-beta" then
      beta = value
    elseif not DROP[name] then
      vim.list_extend(args, { "-H", name .. ": " .. value })
    end
  end
  vim.list_extend(args, { "-H", "@" .. credential_file })
  if oauth_beta ~= "" then
    beta = beta and (beta .. "," .. oauth_beta) or oauth_beta
  end
  if beta then
    vim.list_extend(args, { "-H", "anthropic-beta: " .. beta })
  end
  if req.body ~= "" then
    vim.list_extend(args, { "--data-binary", "@-" })
  end
  args[#args + 1] = upstream .. req.target
  return args
end

---The status and content type of curl's saved response head (the last one, after any 100).
local function read_head(path)
  local f = io.open(path, "rb")
  local text = f and f:read("*a") or ""
  if f then
    f:close()
  end
  local status, content_type = 502, "application/json"
  for line in text:gmatch("[^\r\n]+") do
    local code = line:match("^HTTP/%S+ (%d%d%d)")
    if code then
      status = tonumber(code) --[[@as integer]]
    end
    local ct = line:match("^[Cc]ontent%-[Tt]ype:%s*(.-)%s*$")
    if ct then
      content_type = ct
    end
  end
  return status, content_type
end

local credential_file = state_dir .. "/credential"
local oauth_beta ---@type string?
local header_seq = 0

---Send a model request on to the real API and record its reply. The reply's slot is taken when
---the request comes, so the fixture keeps the requests' order even when two of them are in
---flight. An error reply (or none) fails the recording: a take with one would replay it.
local function answer_record(client, req)
  local sig, sig_err = fixtures.signature(req.body)
  local err
  if sig and not oauth_beta then
    oauth_beta, err = write_credential(credential_file)
  end
  err = err or sig_err
  if err then
    fail(("%s: %s"):format(clip, err))
    client:write(json_response(400, fixtures.error_body("demo mock: " .. err)))
    return
  end
  ---@cast sig demo.Signature
  local n = #recorded.replies + 1
  local reply = {
    file = ("%03d.sse"):format(n),
    model = sig.model,
    tools = sig.tools,
    messages = sig.messages,
    status = 0,
    content_type = "",
    plan_file = fixtures.plan_file(req.body),
  }
  recorded.replies[n] = reply
  header_seq = header_seq + 1
  local header_file = ("%s/head-%d"):format(state_dir, header_seq)
  local args = curl_args(req, header_file, credential_file, oauth_beta --[[@as string]])
  vim.system(args, { stdin = req.body ~= "" and req.body or nil }, function(res)
    vim.schedule(function()
      local status, content_type = read_head(header_file)
      os.remove(header_file)
      local body = res.stdout or ""
      if res.code ~= 0 then
        status, content_type = 502, "application/json"
        body = fixtures.error_body("demo mock: curl failed: " .. (res.stderr or ""))
      end
      -- The credential never reaches the fixture, the logs or the take, even if a reply quoted it.
      body = (fixtures.scrub(body, { vim.env.ANTHROPIC_API_KEY or "", vim.env.CLAUDE_CODE_OAUTH_TOKEN or "" }))
      log("%s %s -> %d (%d bytes), reply %d", req.method, req.target, status, #body, n)
      local stream_error = fixtures.stream_error(body)
      if status < 200 or status > 299 or stream_error then
        fail(("%s: request %d: the API answered %d: %s"):format(clip, n, status, (stream_error or body):sub(1, 300)))
      else
        reply.status, reply.content_type = status, content_type
        write_file(fixture_dir .. "/" .. reply.file, body)
        -- Only the replies that came, in order: a slot still in flight ends the list.
        local done = vim.deepcopy(recorded)
        for i, r in ipairs(done.replies) do
          if r.status == 0 then
            done.replies = vim.list_slice(done.replies, 1, i - 1)
            break
          end
        end
        write_file(fixture_dir .. "/fixture.json", fixtures.encode(done))
      end
      if not client:is_closing() then
        client:write(http.response(status, { ["content-type"] = content_type }, body))
      end
    end)
  end)
end

-- --- the server ------------------------------------------------------------------------------

local function handle(client, req)
  local is_messages = req.method == "POST" and req.path == "/v1/messages"
  log("%s %s (%d bytes)", req.method, req.target, #req.body)
  if is_messages then
    if mode == "record" then
      answer_record(client, req)
    else
      answer_replay(client, req)
    end
  else
    -- Anything else Claude Code asks (token counts, …), in both modes alike: an error that uses
    -- up no reply. Never sent on to the API: no account detail reaches a take.
    client:write(json_response(404, fixtures.error_body("demo mock: not recorded: " .. req.path)))
  end
end

local server = assert(uv.new_tcp())
assert(server:bind("127.0.0.1", 0))
assert(server:listen(64, function(err)
  if err then
    log("listen: %s", err)
    return
  end
  local client = assert(uv.new_tcp())
  server:accept(client)
  local parser = http.parser()
  client:read_start(function(read_err, data)
    if read_err or not data then
      if not client:is_closing() then
        client:close()
      end
      return
    end
    local requests, parse_err = parser:feed(data)
    vim.schedule(function()
      if not requests then
        log("bad request: %s", parse_err)
        if not client:is_closing() then
          client:close()
        end
        return
      end
      for _, req in ipairs(requests) do
        handle(client, req)
      end
    end)
  end)
end))
write_file(state_dir .. "/port", tostring(server:getsockname().port))
log("%s %s on port %d", mode, clip, server:getsockname().port)

local started_by = uv.os_getppid()
vim.wait(2 ^ 31 - 1, function()
  return uv.fs_stat(state_dir .. "/stop") ~= nil or uv.os_getppid() ~= started_by
end, 200)
if replay then
  local left = replay:left()
  if #left > 0 and not replay.failed then
    log("replies not used: %s", table.concat(left, ", "))
  end
end
os.remove(credential_file)
log("stopped")
log_file:close()
vim.cmd.quit()
