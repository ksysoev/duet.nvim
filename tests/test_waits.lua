-- Guard against fixed sleeps and unscaled timeouts in the tests (#199): a wait that does not
-- poll a condition, or polls with a literal timeout, passes on a fast runner and flakes on a
-- slow one. Wait for the condition with `h.wait` (or `vim.wait(h.timeout(ms), fn)`); let time
-- pass for a check that nothing happens with `h.settle(ms)`. A line that must keep a plain
-- sleep (a hung editor a test simulates, the fake agent's own process) ends with the comment
-- `-- wait-ok: <why>`.
local MiniTest = require("mini.test")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local MARKER = "^%-%-%s*wait%-ok:"

-- A default above any exit code or byte value (`ms or 5000`) is taken for a timeout.
local MAX_PLAIN_DEFAULT = 255

-- This file and the tests directory, made absolute when the file loads, so the scan does not
-- depend on the current directory when it runs.
local SELF = vim.fs.normalize(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p"))
local TESTS = vim.fs.dirname(SELF)

local linecov = dofile(TESTS .. "/linecov.lua")

local SLEEP = "a sleep: wait for a condition with h.wait, or h.settle(ms) for a check that nothing happens"
local NO_CONDITION =
  "a wait with no condition: wait for one with h.wait, or h.settle(ms) for a check that nothing happens"
local UNSCALED = "an unscaled timeout: use h.timeout(ms) or h.wait"
local UNSCALED_DEFAULT = "an unscaled default timeout (`x or N`, N > 255): write h.timeout(x or N)"

-- Sleeps: luv's (vim.uv, vim.loop, a local uv or loop) and Ex :sleep run through vim.cmd,
-- child.cmd or cmd.sleep.
local SLEEPS = {
  "uv%.sleep%s*%(",
  "loop%.sleep%s*%(",
  "cmd%.sleep%f[^%w_]",
  "cmd%s*%(%s*[\"']%s*%d*sleep%f[^%w_]",
  "cmd%s*%(%s*%[=*%[%s*%d*sleep%f[^%w_]",
}

---The arguments of the call whose `(` is at `open` in `text`, as far as they end in `text`,
---and whether the call ends there. Commas and brackets in strings are not told apart.
---@param text string
---@param open integer
---@return string[] args
---@return boolean closed
---@return integer last the byte of its `)`, or the end of `text`
local function call_args(text, open)
  local args = {}
  local depth, from = 0, open + 1
  for i = open + 1, #text do
    local c = text:sub(i, i)
    if c == "(" or c == "{" or c == "[" then
      depth = depth + 1
    elseif c == ")" or c == "}" or c == "]" then
      if depth == 0 then
        local last = vim.trim(text:sub(from, i - 1))
        if last ~= "" then
          table.insert(args, last)
        end
        return args, true, i
      end
      depth = depth - 1
    elseif c == "," and depth == 0 then
      table.insert(args, vim.trim(text:sub(from, i - 1)))
      from = i + 1
    end
  end
  return args, false, #text
end

---The byte where the comment of `line` starts (its first `--` outside a string), or nil.
---A long string or comment left open on the line runs to its end.
---@param line string
---@return integer|nil
local function comment_start(line)
  local i, quote = 1, nil
  while i <= #line do
    local c = line:sub(i, i)
    if quote then
      if c == "\\" then
        i = i + 1
      elseif c == quote then
        quote = nil
      end
    elseif c == '"' or c == "'" then
      quote = c
    elseif c == "-" and line:sub(i + 1, i + 1) == "-" then
      return i
    elseif c == "[" then
      local eqs = line:match("^%[(=*)%[", i)
      if eqs then
        local close = line:find("]" .. eqs .. "]", i, true)
        if not close then
          return nil
        end
        i = close + #eqs + 1
      end
    end
    i = i + 1
  end
  return nil
end

---`line` without its comment.
---@param line string
---@return string
local function code_of(line)
  local c = comment_start(line)
  return c and line:sub(1, c - 1) or line
end

---Whether `arg` is a literal timeout, or a variable with a literal default (`ms or 5000`).
---@param arg string
---@return boolean
local function literal(arg)
  return arg:find("^%d") ~= nil or arg:find("^[%w_.]+%s+or%s+%d") ~= nil
end

---Why the `vim.wait` call whose `(` is at `open` in `line` waits in a way the tests must
---not, or nil. A call that StyLua wrapped after `vim.wait(` is read from `next_line`.
---@param line string
---@param open integer
---@param next_line string|false the next non-blank line, false at the end
---@return string|nil
local function bad_wait(line, open, next_line)
  local args, closed = call_args(line, open)
  if #args == 0 and not closed and next_line and vim.trim(line:sub(open + 1)) == "" then
    args, closed = call_args("(" .. next_line, 1)
  end
  if #args == 0 then
    return closed and NO_CONDITION or "a wait whose timeout can't be read: write vim.wait(h.timeout(ms), fn)"
  elseif #args == 1 and closed then
    return NO_CONDITION
  elseif literal(args[1]) then
    return UNSCALED
  end
  return nil
end

---Why a call to `pattern` (ending in its `(`) in `line` waits with an unscaled timeout (a
---literal above 0 as its argument number `nth`), or nil. A timeout of 0 only looks.
---@param line string
---@param pattern string
---@param nth integer
---@return string|nil
local function bad_timeout_arg(line, pattern, nth)
  local from = 1
  while true do
    local s, e = line:find(pattern, from)
    if not s then
      return nil
    end
    ---@cast e integer -- found with s
    local timeout = call_args(line, e)[nth]
    if timeout then
      local n = tonumber(timeout)
      if (n and n > 0) or (not n and literal(timeout)) then
        return UNSCALED
      end
    end
    from = e + 1
  end
end

---Why `code` has a literal default above MAX_PLAIN_DEFAULT (`ms or 5000`) outside an
---`h.timeout()` call, or nil.
---@param code string
---@return string|nil
local function bad_default(code)
  local scaled = {}
  local from = 1
  while true do
    local s, e = code:find("[hH]%.timeout%s*%(", from)
    if not s then
      break
    end
    ---@cast e integer -- found with s
    local _, _, last = call_args(code, e)
    table.insert(scaled, { e, last })
    from = e + 1
  end
  from = 1
  while true do
    local s, e, n = code:find("[%a_][%w_.]*%s+or%s+(%d+)%f[^%w_.]", from)
    if not s then
      return nil
    end
    if tonumber(n) > MAX_PLAIN_DEFAULT then
      local inside = false
      for _, range in ipairs(scaled) do
        inside = inside or (s > range[1] and e < range[2])
      end
      if not inside then
        return UNSCALED_DEFAULT
      end
    end
    from = e + 1
  end
end

---Why `line` waits in a way the tests must not, or nil. Pure.
---@param line string
---@param next_line string|false the next non-blank line (false at the end), for a call wrapped after its `(`
---@return string|nil
local function offence(line, next_line)
  local comment = comment_start(line)
  if comment and line:sub(comment):find(MARKER) then
    return nil
  end
  line = comment and line:sub(1, comment - 1) or line
  next_line = next_line and code_of(next_line)
  for _, pattern in ipairs(SLEEPS) do
    if line:find(pattern) then
      return SLEEP
    end
  end
  local timeout = bad_timeout_arg(line, ":wait%s*%(", 1) or bad_timeout_arg(line, "jobwait%s*%(", 2)
  if timeout then
    return timeout
  end
  local from = 1
  while true do
    local s, e = line:find("vim%.wait%s*%(", from)
    if not s then
      return bad_default(line)
    end
    ---@cast e integer -- found with s
    local why = bad_wait(line, e, next_line)
    if why then
      return why
    end
    from = e + 1
  end
end

T["offence()"] = MiniTest.new_set({
  parametrize = {
    { "a bare wait", "  vim.wait(50)", false, true },
    { "a scaled bare wait", "  vim.wait(h.timeout(100))", false, true },
    { "a bare wait in child code", [[  child.lua("_G.send('x'); vim.wait(300)")]], false, true },
    { "a bare wait with a space", "  vim.wait (50)", false, true },
    { "a sleep", "  vim.uv.sleep(100)", false, true },
    { "a luv sleep", "      uv.sleep(1)", false, true },
    { "a vim.loop sleep", "  vim.loop.sleep(100)", false, true },
    { "a local loop sleep", "  loop.sleep(100)", false, true },
    { "a sleep with a space", "  vim.uv.sleep (100)", false, true },
    { "an Ex sleep", [[  vim.cmd("sleep 100m")]], false, true },
    { "an Ex sleep with a count", [[  vim.cmd('50sleep')]], false, true },
    { "an Ex sleep in the child", [[  child.cmd("sleep 100m")]], false, true },
    { "an Ex sleep in a long string", "  vim.cmd([[sleep 100m]])", false, true },
    { "vim.cmd.sleep", [[  vim.cmd.sleep("100m")]], false, true },
    { "cmd.sleep", "  cmd.sleep('100m')", false, true },
    { "a shell sleep in a terminal", [[  vim.cmd("terminal printf x; sleep 5")]], false, false },
    { "a literal timeout", "  vim.wait(1000, function()", false, true },
    { "a literal timeout in child code", [[  child.lua("vim.wait(3000, function() return x end, 10)")]], false, true },
    { "a default timeout", "  vim.wait(ms or 5000, function()", false, true },
    { "a second wait on the line", "  vim.wait(h.timeout(10), f); vim.wait(20)", false, true },
    { "a scaled timeout", "  vim.wait(h.timeout(1000), function()", false, false },
    { "a scaled default timeout", "  vim.wait(h.timeout(ms or 5000), fn, 10)", false, false },
    { "a variable timeout", "  local ok = vim.wait(timeout_ms, function() return done end)", false, false },
    { "a wrapped scaled timeout", "  local ok = vim.wait(", "    h.timeout(1000),", false },
    { "a wrapped literal timeout", "  vim.wait(", "    1000,", true },
    { "a wrapped bare wait", "  vim.wait(", "    h.timeout(1000))", true },
    { "a timeout on the next line, unread", "  vim.wait(", false, true },
    { "a literal process wait", "    :wait(10000)", false, true },
    { "a scaled process wait", "    :wait(h.timeout(10000))", false, false },
    { "a process wait without a timeout", "  proc:wait()", false, false },
    { "a literal jobwait", "  vim.fn.jobwait({ job }, 5000)", false, true },
    { "a default jobwait", "  vim.fn.jobwait({ job }, ms or 5000)", false, true },
    { "a scaled jobwait", "  vim.fn.jobwait({ job }, h.timeout(5000))", false, false },
    { "a jobwait that only looks", "  return vim.fn.jobwait({ job }, 0)[1] == -1", false, false },
    { "h.wait", "  eq(child.lua_get('wait(function() return x end, 3000)'), true)", false, false },
    { "h.settle", "  h.settle(100)", false, false },
    { "a marked sleep", "  vim.uv.sleep(10000) -- wait-ok: a hung editor", false, false },
    { "a marked bare wait", '  child.lua("vim.wait(500)") -- wait-ok: calls are counted over it', false, false },
    { "a comment", "  -- vim.wait(50) used to be here", false, false },
    { "a wait in a trailing comment", "  x() -- vim.wait(50) used to be here", false, false },
    { "a marker in a string", [[  child.lua("vim.wait(500) -- wait-ok: no")]], false, true },
    { "a marker in a long string", "  child.lua([[vim.wait(500) -- wait-ok: no]])", false, true },
    { "a marker in a comment, not first", "  vim.wait(500) -- x -- wait-ok: no", false, true },
    { "a marker before more code", "  f('-- wait-ok:'); vim.wait(500)", false, true },
    { "a process wait that only looks", "  local code = proc:wait(0)", false, false },
    { "a process wait of a variable", "  proc:wait(ms)", false, false },
    { "a literal default", "  ms = ms or 5000", false, true },
    { "a literal local default", "  local x = y or 5000", false, true },
    { "a literal default of a field", "  local t = opts.timeout_ms or 2000", false, true },
    { "a scaled default", "  ms = h.timeout(ms or 5000)", false, false },
    { "a scaled default in the helpers", "  ms = H.timeout(ms or 5000)", false, false },
    { "a default past a scaled one", "  f(h.timeout(a or 100), b or 5000)", false, true },
    { "a small default", "  local code = exit_code or 129", false, false },
    { "a default of the default timeout", "  ms = ms or h.TIMEOUT", false, false },
  },
})

T["offence()"]["%s"] = function(_, line, next_line, bad)
  eq({ line, offence(line, next_line) ~= nil }, { line, bad })
end

---The first line after line `n` of `lines` with code (not blank, not only a comment), or
---false: where a call wrapped after its `(` goes on.
---@param lines string[]
---@param n integer
---@return string|false
local function next_code_line(lines, n)
  for m = n + 1, #lines do
    if vim.trim(code_of(lines[m])) ~= "" then
      return lines[m]
    end
  end
  return false
end

T["next_code_line()"] = MiniTest.new_set({
  parametrize = {
    { "the next line", { "vim.wait(", "  h.timeout(10),", "fn)" }, "  h.timeout(10)," },
    { "over a blank line", { "vim.wait(", "", "  h.timeout(10)," }, "  h.timeout(10)," },
    { "over a comment line", { "vim.wait(", "  -- 1000, the old timeout", "  1000," }, "  1000," },
    { "at the end", { "vim.wait(", "  -- nothing" }, false },
  },
})

T["next_code_line()"]["%s"] = function(_, lines, want)
  eq(next_code_line(lines, 1), want)
end

T["no test waits without a condition or with an unscaled timeout"] = function()
  local files = vim.fn.globpath(TESTS, "**/*.lua", true, true)
  local scanned = 0
  local found = {}
  -- The scan runs no counted file: off the coverage line hook, it takes seconds, not minutes.
  linecov.paused(function()
    for _, file in ipairs(files) do
      if vim.fs.normalize(file) ~= SELF then
        scanned = scanned + 1
        local lines = vim.fn.readfile(file)
        for n, line in ipairs(lines) do
          local why = offence(line, next_code_line(lines, n))
          if why then
            table.insert(found, ("%s:%d: %s (%s)"):format(file, n, vim.trim(line), why))
          end
        end
      end
    end
  end)
  eq(scanned > 0, true)
  eq(found, {})
end

return T
