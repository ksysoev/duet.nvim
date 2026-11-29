-- Unit tests of duet.broker's built-in tools: the broker as it loads, in a fresh child Neovim
-- per case. tests/test_broker.lua takes them out to start from an empty broker.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local child = h.new_child()

local T = MiniTest.new_set({ hooks = { pre_case = child.setup, post_case = child.stop } })

T["duet_ping is listed and returns pong with the Neovim version"] = function()
  local got = child.lua([[
    local broker = require("duet.broker")
    local names = vim.tbl_map(function(tool) return tool.name end, broker.list_tools())
    local id = broker.submit("s", "duet_ping", vim.NIL)
    local poll
    _G.wait(function()
      poll = broker.poll(id)
      return poll.state ~= "pending"
    end)
    return { names = names, poll = poll, version = tostring(vim.version()) }
  ]])
  eq(got.names, { "duet_ping" })
  eq(got.poll, { state = "done", result = "pong (Neovim " .. got.version .. ")" })
end

return T
