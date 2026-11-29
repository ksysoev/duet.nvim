-- A fake bridge for the broker's acceptance tests: an RPC client of the editor, run with
-- `nvim --clean -l tests/e2e/fixtures/fake_bridge.lua <address>`, that calls duet's broker the
-- way bridge/mcp.lua does (#12): over the editor's socket, with its own channel id.
--
-- It reads one JSON command per line on stdin and writes one JSON answer per line on stdout:
--   {"op":"submit","tool":"x","args":{…}}  -> {"id":1} or {"err":"…","kind":"…"}  (with its channel)
--   {"op":"poll","id":1}                   -> {"state":"…","result":"…"}
--   {"op":"cancel","id":1}                 -> {"cancelled":true}
--   {"op":"tools"}                         -> {"tools":[…]}            (list_tools)
--   {"op":"prompts"}                       -> {"prompts":[…]}          (list_prompts)
--   {"op":"prompt","name":"x","args":{…}}  -> {"prompt":…} or {"err":"…","kind"?:"…"}  (get_prompt)
--   {"op":"exit"}                          -> exits at once, closing its channel
-- At start it writes {"chan":N}, its channel id as the editor sees it. A command that fails
-- answers {"err":"…"}.

local address = assert(arg[1], "usage: fake_bridge.lua <address>")
local chan = vim.fn.sockconnect("pipe", address, { rpc = true })
local own = vim.rpcrequest(chan, "nvim_get_api_info")[1]

local function answer(value)
  io.write(vim.json.encode(value) .. "\n")
  io.flush()
end

local function call(code, ...)
  return vim.rpcrequest(chan, "nvim_exec_lua", code, { ... })
end

local ops = {
  submit = function(cmd)
    return call(
      [[local id, err, kind = require("duet.broker").submit("fake-session", ...)
        return { id = id, err = err, kind = kind }]],
      cmd.tool,
      cmd.args or vim.empty_dict(),
      { chan = own }
    )
  end,
  poll = function(cmd)
    return call('return require("duet.broker").poll(...)', cmd.id)
  end,
  cancel = function(cmd)
    return { cancelled = call('return require("duet.broker").cancel(...)', cmd.id) }
  end,
  tools = function()
    return { tools = call('return require("duet.broker").list_tools()') }
  end,
  prompts = function()
    return { prompts = call('return require("duet.broker").list_prompts()') }
  end,
  prompt = function(cmd)
    return call(
      [[local prompt, err, kind = require("duet.broker").get_prompt(...)
        return { prompt = prompt, err = err, kind = kind }]],
      cmd.name,
      cmd.args or vim.empty_dict()
    )
  end,
}

answer({ chan = own })
while true do
  local line = io.read("*l")
  if not line then
    break
  end
  local cmd = vim.json.decode(line)
  if cmd.op == "exit" then
    os.exit(0)
  end
  local ok, result = pcall(ops[cmd.op], cmd)
  answer(ok and result or { err = tostring(result) })
end
