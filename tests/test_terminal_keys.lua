local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local keys = require("duet.terminal.keys")
local config = require("duet.config")

local NAMES = '"normal_mode", "hide", "open_link", "open_link_mouse", "next_link", "prev_link" or false'

local T = MiniTest.new_set()

T["describe() lists the actions in order"] = function()
  eq(keys.describe(), NAMES)
end

T["defaults() are each action's default keys"] = function()
  eq(keys.defaults(), {
    ["<C-q>"] = "normal_mode",
    gf = "open_link",
    ["<CR>"] = "open_link",
    ["]l"] = "next_link",
    ["[l"] = "prev_link",
    ["<C-LeftMouse>"] = "open_link_mouse",
  })
  eq(config.defaults.terminal.keys, keys.defaults())
end

T["valid()"] = MiniTest.new_set({
  parametrize = {
    { "an action", "hide", true },
    { "false turns a key off", false, true },
    { "an unknown name", "hid", false },
    { "true", true, false },
    { "a number", 1, false },
  },
})

T["valid()"]["%s"] = function(_, value, want)
  eq(keys.valid(value), want)
end

T["an unknown action gives the error listing the valid names"] = function()
  local ok, err = config.validate({ terminal = { keys = { ["<C-x>"] = "nope" } } })
  eq(ok, false)
  eq(err, "terminal.keys.<C-x>: expected " .. NAMES .. ", got nope")
end

local child = h.new_child()

T["an action added to the table"] = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.setup()
      child.o.columns, child.o.lines = 200, 50
    end,
    post_once = child.stop,
  },
})

T["an action added to the table"]["is accepted, listed in the error and mapped in a new terminal"] = function()
  child.lua([[
    table.insert(require("duet.terminal.keys").actions, {
      name = "test_action",
      desc = "duet: a test action",
      modes = { "n" },
      fn = function(session, lhs)
        _G.ran = { id = session.id, lhs = lhs }
      end,
    })
    h.fake_agent({ name = "fake", cmd = { "sh", "-c", "cat" } })
  ]])
  local result = child.lua([[
    return { require("duet.config").validate({ terminal = { keys = { ["<C-x>"] = "nope" } } }) }
  ]])
  local listed = (NAMES:gsub(" or false$", ', "test_action" or false'))
  eq(result[1], false)
  eq(result[2], "terminal.keys.<C-x>: expected " .. listed .. ", got nope")
  child.lua([[require("duet").setup({ agent = "fake", terminal = { keys = { ["<F5>"] = "test_action" } } })]])
  eq(child.lua_get("_G.notes"), {})
  eq(child.lua_get([[require("duet.config").get().terminal.keys["<F5>"] ]]), "test_action")
  child.lua([[_G.s = assert(require("duet.terminal").open())]])
  child.type_keys([[<C-\><C-n>]])
  eq(
    child.lua_get([[vim.api.nvim_buf_call(s.buf, function() return vim.fn.maparg("<F5>", "n", false, true).desc end)]]),
    "duet: a test action"
  )
  child.lua("vim.api.nvim_set_current_win(s:window())")
  child.type_keys("<F5>")
  child.lua("wait(function() return _G.ran ~= nil end)")
  eq(child.lua_get("{ _G.ran.id == s.id, _G.ran.lhs }"), { true, "<F5>" })
end

return T
