-- The demo's fake gh, run with `nvim -l` (no other dependency): a take's Claude Code runs it as
-- `gh`, so the PR review clip reads its pull request without reaching GitHub, and never writes to
-- it. demo/render.sh sets it up in a directory of its own (<dir>: its `gh` script and
-- config.json), which the clip's scene puts first on the PATH of Claude's commands.
--
--   nvim -l demo/gh.lua run <dir> <gh args...>   -- the `gh` Claude runs
--   nvim -l demo/gh.lua save <dir> <gh.json>     -- record: write the calls recorded into gh.json
--   nvim -l demo/gh.lua check <dir>              -- replay: exit 1, naming them, when recorded calls
--                                                   were not replayed (the take ran another gh)
--
-- <dir>/config.json: { mode = "record"|"replay", calls = <gh.json> (replay), gh = <the real gh>
-- (record), repo = <owner/name> (record: the PR's repository, GH_REPO), error = <file> }.
-- Only the reads demo/gh/calls.lua lets through run, in both modes: on record the real gh runs
-- (with the maintainer's own gh login) and its output is saved, on replay the saved output is
-- printed again, with its exit code. Anything else (a write above all: a review, a comment, a
-- POST), and on replay a read that was not recorded, fails: the fake prints why on stderr, exits
-- 1, and appends the reason to the error file, which render.sh watches to stop the take.

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
local calls = dofile(here .. "/gh/calls.lua")

-- Exit with code: cquit, so Neovim removes the server socket `nvim -l` listens on.
local function exit(code)
  vim.cmd("cquit " .. code)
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

local function append(path, text)
  local f = io.open(path, "ab")
  if f then
    f:write(text)
    f:close()
  end
end

local cmd, dir = arg[1], arg[2]
if not (cmd == "run" or cmd == "save" or cmd == "check") or not dir then
  -- selene: allow(incorrect_standard_library_use)
  io.stderr:write("usage: nvim -l demo/gh.lua run|save|check <dir> ...\n")
  exit(2)
end
local ok, config = pcall(vim.json.decode, read(dir .. "/config.json") or "")
if not ok or type(config) ~= "table" then
  -- selene: allow(incorrect_standard_library_use)
  io.stderr:write("demo gh: no config.json in " .. dir .. "\n")
  exit(2)
end

---The recorded calls of a replay (none without a gh.json: every gh call then fails the take).
---@return demo.gh.Call[]
local function replayed_calls()
  local text = config.calls and read(config.calls)
  if not text then
    return {}
  end
  local list, err = calls.parse(text)
  if not list then
    -- selene: allow(incorrect_standard_library_use)
    io.stderr:write("demo gh: " .. err .. "\n")
    exit(2)
  end
  return list
end

-- The indexes of the calls replayed so far (one per line of <dir>/used: Claude may run gh
-- commands side by side, and each run appends its own line).
local function used()
  local set = {}
  for n in (read(dir .. "/used") or ""):gmatch("%d+") do
    set[tonumber(n)] = true
  end
  return set
end

if cmd == "save" then
  local out = assert(arg[3], "usage: nvim -l demo/gh.lua save <dir> <gh.json>")
  local list = {}
  local names = vim.fn.readdir(dir .. "/record")
  table.sort(names)
  for _, name in ipairs(names) do
    local call = vim.json.decode(assert(read(dir .. "/record/" .. name)))
    list[#list + 1] = call
    if call.code ~= 0 then
      -- Saved as it came (the take saw it), but worth a look: gh not logged in, a PR not found.
      -- selene: allow(incorrect_standard_library_use)
      io.stderr:write(
        ("demo gh: warning: `%s` exited %d: %s"):format(calls.describe(call.args), call.code, call.stderr)
      )
    end
  end
  local f = assert(io.open(out, "wb"))
  f:write(calls.encode(list))
  f:close()
  -- selene: allow(incorrect_standard_library_use)
  io.stdout:write(#list .. "\n")
  exit(0)
end

if cmd == "check" then
  local list = replayed_calls()
  local done = used()
  -- A call counts as replayed when one with its arguments was: two identical commands run side by
  -- side may both take the same recorded call.
  local replayed = {}
  for i in pairs(done) do
    if list[i] then
      replayed[vim.json.encode(list[i].args)] = true
    end
  end
  local left = {}
  for _, call in ipairs(list) do
    if not replayed[vim.json.encode(call.args)] then
      left[#left + 1] = calls.describe(call.args)
    end
  end
  if #left > 0 then
    -- selene: allow(incorrect_standard_library_use)
    io.stderr:write(("%d recorded gh calls were not replayed: %s\n"):format(#left, table.concat(left, "; ")))
    exit(1)
  end
  exit(0)
end

-- run: the `gh` Claude runs.
local args = {}
for i = 3, #arg do
  args[#args + 1] = arg[i]
end

---Refuse the call: why on stderr, and into the error file, which fails the take.
---@param why string
local function fail(why)
  local msg = "demo gh: " .. why
  -- selene: allow(incorrect_standard_library_use)
  io.stderr:write(msg .. "\n")
  if config.error then
    append(config.error, msg .. "\n")
  end
  exit(1)
end

local why = calls.check(args)
if why then
  fail("refused: " .. why .. " (the demo replays reads only, and never writes to GitHub)")
end

if config.mode == "record" then
  if type(config.gh) ~= "string" or config.gh == "" then
    fail("record needs the real gh: none on the PATH")
  end
  local env = {
    GH_REPO = config.repo,
    GH_NO_UPDATE_NOTIFIER = "1",
    GH_PROMPT_DISABLED = "1",
    GH_PAGER = "cat",
    NO_COLOR = "1",
  }
  local cmdline = { config.gh }
  vim.list_extend(cmdline, args)
  -- convention-ok: sync-wait: a gh process run on its own, never in the editor
  local result = vim.system(cmdline, { env = env, text = false }):wait()
  -- No email address in what Claude sees and the fixture keeps.
  local call = {
    args = args,
    stdout = calls.redact(result.stdout or ""),
    stderr = calls.redact(result.stderr or ""),
    code = result.code,
  }
  vim.fn.mkdir(dir .. "/record", "p")
  local name = ("%s/record/%020d-%d.json"):format(dir, vim.uv.hrtime(), vim.uv.os_getpid())
  local f = assert(io.open(name, "wb"))
  f:write(vim.json.encode(call))
  f:close()
  -- selene: allow(incorrect_standard_library_use)
  io.stdout:write(call.stdout)
  -- selene: allow(incorrect_standard_library_use)
  io.stderr:write(call.stderr)
  exit(call.code)
end

local list = replayed_calls()
local i = calls.find(list, args, used())
if not i then
  fail(("`%s` was not recorded: record the clip again with `mise run demo:record <clip>`"):format(calls.describe(args)))
  return
end
append(dir .. "/used", i .. "\n")
-- selene: allow(incorrect_standard_library_use)
io.stdout:write(list[i].stdout)
-- selene: allow(incorrect_standard_library_use)
io.stderr:write(list[i].stderr)
exit(list[i].code)
