-- The demo's fake gh (demo/gh.lua): which gh commands it lets through, and its recorded calls (pure).
--
-- The PR review clip has Claude read a pull request with `gh`. A take never reaches GitHub: on
-- record the fake runs the real gh for a read and saves what it printed, on replay it prints the
-- saved output again. Only reads it knows (M.check) go through, in both modes; anything else, a
-- write above all (a review, a comment, a POST), is refused and fails the take.
--
-- A clip's calls are demo/fixtures/<clip>/gh.json: { calls = { call... } }, a call
-- { args, stdout, stderr, code }: gh's arguments, what it printed and its exit code.

---@class demo.gh.Calls
local M = {}

---@class demo.gh.Call
---@field args string[]   gh's arguments, without `gh`
---@field stdout string
---@field stderr string
---@field code integer    its exit code

-- The reads the fake lets through, by command and subcommand.
local READS = {
  pr = { view = true, diff = true, list = true, checks = true, status = true },
  issue = { view = true, list = true },
  repo = { view = true },
  release = { view = true, list = true },
  run = { view = true, list = true },
}

-- gh api's options that give the request a body: with one, gh sends a POST unless told otherwise.
local BODY_FLAGS = { ["-f"] = true, ["-F"] = true, ["--field"] = true, ["--raw-field"] = true, ["--input"] = true }

---gh api's method: -X/--method's value (upper case), else POST when a body option is given, else GET.
---@param args string[]
---@return string
local function api_method(args)
  local method
  local body = false
  for i, a in ipairs(args) do
    if a == "-X" or a == "--method" then
      method = args[i + 1]
    elseif a:match("^%-%-method=") then
      method = a:sub(#"--method=" + 1)
    elseif a:match("^%-X.") then
      method = a:sub(3)
    else
      local flag = a:match("^(%-%-?[%a-]+)=") or a
      if BODY_FLAGS[flag] or BODY_FLAGS[a:sub(1, 2)] then
        body = true
      end
    end
  end
  if method then
    return method:upper()
  end
  return body and "POST" or "GET"
end

---Why the fake refuses a gh command, or nil for a read it lets through.
---@param args string[] gh's arguments
---@return string|nil why
function M.check(args)
  local cmd = "gh " .. table.concat(args, " ")
  if #args == 1 and (args[1] == "--version" or args[1] == "version") then
    return nil
  end
  for _, a in ipairs(args) do
    -- Opens a browser.
    if a == "--web" or a == "-w" then
      return ("`%s` opens a browser"):format(cmd)
    end
  end
  local group, sub = args[1], args[2]
  if group == "api" then
    if vim.list_contains(args, "graphql") then
      for _, a in ipairs(args) do
        if a:find("mutation", 1, true) then
          return ("`%s` is a GraphQL mutation, a write"):format(cmd)
        end
      end
      return nil
    end
    local method = api_method(args)
    if method ~= "GET" and method ~= "HEAD" then
      return ("`%s` is a %s, a write"):format(cmd, method)
    end
    return nil
  end
  if READS[group] and READS[group][sub] then
    return nil
  end
  return (
    "`%s` is not a read the demo knows (gh pr view, diff, list, checks or status; issue, repo, release or run"
    .. " view or list; gh api with GET)"
  ):format(cmd)
end

---The recorded call for `args`: the first not used yet, else the last of them (Claude may run a
---command twice), or nil.
---@param calls demo.gh.Call[]
---@param args string[]
---@param used table<integer, boolean>
---@return integer|nil index
function M.find(calls, args, used)
  local last
  for i, call in ipairs(calls) do
    if vim.deep_equal(call.args, args) then
      if not used[i] then
        return i
      end
      last = i
    end
  end
  return last
end

---The calls in a gh.json's text, or nil and why.
---@param text string
---@return demo.gh.Call[]|nil
---@return string|nil err
function M.parse(text)
  local ok, data = pcall(vim.json.decode, text, { luanil = { object = true, array = true } })
  if not ok or type(data) ~= "table" or type(data.calls) ~= "table" then
    return nil, "gh.json: not an object with a list `calls`"
  end
  for i, call in ipairs(data.calls) do
    local bad = type(call) ~= "table"
      or type(call.args) ~= "table"
      or type(call.stdout) ~= "string"
      or type(call.stderr) ~= "string"
      or type(call.code) ~= "number"
    if not bad then
      for _, a in ipairs(call.args) do
        bad = bad or type(a) ~= "string"
      end
    end
    if bad then
      return nil, ("gh.json: call %d: not { args, stdout, stderr, code }"):format(i)
    end
  end
  return data.calls
end

---A gh.json's text: one call per line, so a fixture's diff reads call by call.
---@param calls demo.gh.Call[]
---@return string
function M.encode(calls)
  local lines = {}
  for i, call in ipairs(calls) do
    local line = vim.json.encode({ args = call.args, stdout = call.stdout, stderr = call.stderr, code = call.code })
    lines[#lines + 1] = "    " .. line .. (i < #calls and "," or "")
  end
  if #lines == 0 then
    return '{\n  "calls": []\n}\n'
  end
  return '{\n  "calls": [\n' .. table.concat(lines, "\n") .. "\n  ]\n}\n"
end

---A call as a one-line description, for messages.
---@param args string[]
---@return string
function M.describe(args)
  return "gh " .. table.concat(args, " ")
end

return M
