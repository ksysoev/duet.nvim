-- Guard against fixed sleeps and unscaled timeouts in the tests (#199): a wait that does not
-- poll a condition, or polls with a literal timeout, passes on a fast runner and flakes on a
-- slow one. Wait for the condition with `h.wait` (or `vim.wait(h.timeout(ms), fn)`); let time
-- pass for a check that nothing happens with `h.settle(ms)`. A line that must keep a plain
-- sleep (a hung editor a test simulates, the fake agent's own process) ends with
-- `-- wait-ok: <why>`.
local MiniTest = require("mini.test")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local MARKER = "%-%-%s*wait%-ok:"

---The first argument of the call whose `(` is at `open` in `line`, and whether the call has a
---second one. The argument is nil when it does not end on this line.
---@param line string
---@param open integer
---@return string|nil first
---@return boolean more
local function first_arg(line, open)
  local depth = 0
  for i = open + 1, #line do
    local c = line:sub(i, i)
    if c == "(" or c == "{" or c == "[" then
      depth = depth + 1
    elseif c == ")" or c == "}" or c == "]" then
      if depth == 0 then
        return vim.trim(line:sub(open + 1, i - 1)), false
      end
      depth = depth - 1
    elseif c == "," and depth == 0 then
      return vim.trim(line:sub(open + 1, i - 1)), true
    end
  end
  return nil, false
end

---Why `line` waits in a way the tests must not, or nil. Pure.
---@param line string
---@return string|nil
local function offence(line)
  if line:find(MARKER) or vim.trim(line):find("^%-%-") then
    return nil
  end
  if line:find("uv%.sleep%(") then
    return "a sleep: wait for a condition with h.wait, or h.settle(ms) for a check that nothing happens"
  end
  local from = 1
  while true do
    local s, e = line:find("vim%.wait%(", from)
    if not s then
      return nil
    end
    local arg, more = first_arg(line, e)
    if not arg then
      return "a wait whose timeout is not on its line: write vim.wait(h.timeout(ms), fn) on one line"
    elseif not more then
      return "a wait with no condition: wait for one with h.wait, or h.settle(ms) for a check that nothing happens"
    elseif arg:find("^%d") or arg:find("^[%w_.]+%s+or%s+%d") then
      return "an unscaled timeout: use h.timeout(ms) or h.wait"
    end
    from = e + 1
  end
end

T["offence()"] = MiniTest.new_set({
  parametrize = {
    { "a bare wait", "  vim.wait(50)", true },
    { "a scaled bare wait", "  vim.wait(h.timeout(100))", true },
    { "a bare wait in child code", [[  child.lua("_G.send('x'); vim.wait(300)")]], true },
    { "a sleep", "  vim.uv.sleep(100)", true },
    { "a luv sleep", "      uv.sleep(1)", true },
    { "a literal timeout", "  vim.wait(1000, function()", true },
    { "a literal timeout in child code", [[  child.lua("vim.wait(3000, function() return x end, 10)")]], true },
    { "a default timeout", "  vim.wait(ms or 5000, function()", true },
    { "a timeout on the next line", "  vim.wait(", true },
    { "a second wait on the line", "  vim.wait(h.timeout(10), f); vim.wait(20)", true },
    { "a scaled timeout", "  vim.wait(h.timeout(1000), function()", false },
    { "a scaled default timeout", "  vim.wait(h.timeout(ms or 5000), fn, 10)", false },
    { "a variable timeout", "  local ok = vim.wait(timeout_ms, function() return done end)", false },
    { "h.wait", "  eq(child.lua_get('wait(function() return x end, 3000)'), true)", false },
    { "h.settle", "  h.settle(100)", false },
    { "a marked sleep", "  vim.uv.sleep(10000) -- wait-ok: a hung editor", false },
    { "a marked bare wait", '  child.lua("vim.wait(500)") -- wait-ok: calls are counted over it', false },
    { "a comment", "  -- vim.wait(50) used to be here", false },
  },
})

T["offence()"]["%s"] = function(_, line, bad)
  eq({ line, offence(line) ~= nil }, { line, bad })
end

T["no test waits without a condition or with an unscaled timeout"] = function()
  local self = "tests/test_waits.lua"
  local found = {}
  for _, file in ipairs(vim.fn.globpath("tests", "**/*.lua", true, true)) do
    if file ~= self then
      for n, line in ipairs(vim.fn.readfile(file)) do
        local why = offence(line)
        if why then
          table.insert(found, ("%s:%d: %s (%s)"):format(file, n, vim.trim(line), why))
        end
      end
    end
  end
  eq(found, {})
end

return T
