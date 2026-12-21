-- Unit tests of duet.terminal.passes (#800): the throttled passes over a terminal buffer.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

---The autocommands of the augroup of `key` on `buf`, or nil when there is none.
---@param key string
---@param buf integer
---@return integer?
local function autocmds(key, buf)
  local ok, list = pcall(vim.api.nvim_get_autocmds, { group = ("duet.%s.buf%d"):format(key, buf) })
  return ok and #list or nil
end

T["attach() runs the pass once, and again on a change"] = function()
  local passes = require("duet.terminal.passes")
  local buf = vim.api.nvim_create_buf(false, true)
  local runs = 0
  passes.attach(buf, "test", "count", function()
    runs = runs + 1
  end)
  eq(
    h.wait(function()
      return runs == 1
    end),
    true
  )
  vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
  eq(
    h.wait(function()
      return runs == 2
    end),
    true
  )
  vim.api.nvim_buf_delete(buf, { force = true })
  eq(autocmds("test", buf), nil)
end

-- No timer (e.g. out of handles): the terminal goes on without the pass, and a later attach
-- tries again.
T["attach() without a timer attaches nothing, and a later attach does"] = function()
  local passes = require("duet.terminal.passes")
  local buf = vim.api.nvim_create_buf(false, true)
  local real = vim.uv.new_timer
  -- selene: allow(incorrect_standard_library_use) -- a stub, restored after the call
  ---@diagnostic disable-next-line: duplicate-set-field -- a stub, restored below
  vim.uv.new_timer = function()
    return nil, "EMFILE: too many open files"
  end
  local ok, err = pcall(passes.attach, buf, "test", "count", function() end)
  -- selene: allow(incorrect_standard_library_use) -- a stub, restored after the call
  vim.uv.new_timer = real
  eq({ ok, err }, { true, nil })
  eq(autocmds("test", buf), nil)
  local runs = 0
  passes.attach(buf, "test", "count", function()
    runs = runs + 1
  end)
  eq(autocmds("test", buf), 5)
  eq(
    h.wait(function()
      return runs == 1
    end),
    true
  )
  vim.api.nvim_buf_delete(buf, { force = true })
end

return T
