-- Unit tests of duet.ask.place: the question popup's window config over the terminal window or
-- the editor.

local MiniTest = require("mini.test")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local place = require("duet.ask.place")

local cases = {
  {
    name = "over the terminal window: its bottom rows, as wide as it",
    anchor = { win = 1000, width = 60, height = 30 },
    height = 10,
    want = { relative = "win", win = 1000, width = 58, height = 10, row = 18, col = 0 },
  },
  {
    name = "over a short terminal window: the height clamped to the window",
    anchor = { win = 1000, width = 60, height = 8 },
    height = 20,
    want = { relative = "win", win = 1000, width = 58, height = 6, row = 0, col = 0 },
  },
  {
    name = "centred in the editor, at most 80 columns",
    anchor = { columns = 200, lines = 50 },
    height = 10,
    want = { relative = "editor", width = 80, height = 10, row = 19, col = 59 },
  },
  {
    name = "centred in a small editor: its width less a margin",
    anchor = { columns = 60, lines = 20 },
    height = 30,
    want = { relative = "editor", width = 56, height = 16, row = 1, col = 1 },
  },
  {
    name = "a tiny editor: at least one cell",
    anchor = { columns = 3, lines = 3 },
    height = 5,
    want = { relative = "editor", width = 1, height = 1, row = 0, col = 0 },
  },
}

for _, case in ipairs(cases) do
  T["config()"] = T["config()"] or MiniTest.new_set()
  T["config()"][case.name] = function()
    local config = place.config(case.anchor, case.height)
    eq({ config.border, config.style }, { "rounded", "minimal" })
    config.border, config.style = nil, nil
    eq(config, case.want)
    eq(place.width(case.anchor), case.want.width)
  end
end

return T
