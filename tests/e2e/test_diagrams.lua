-- Acceptance tests of the `diagrams` section of :checkhealth duet: whether rubric.nvim, the plugin
-- recommended to draw an explanation's diagrams, is installed. The child has no plugin but duet,
-- so rubric.nvim is a stub in package.loaded. An explanation's page with diagrams is in
-- tests/e2e/test_explain_diagrams.lua.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local set, child = e.new_set()
T["diagrams"] = set

---Run `:checkhealth duet` and return the lines of its `diagrams` section, without the heading.
---@return string
local function section()
  e.cmd(child, "checkhealth duet")
  local out ---@type string[]|nil
  for _, line in ipairs(child.api.nvim_buf_get_lines(0, 0, -1, false)) do
    if line:find("^diagrams%s") then
      out = {}
    elseif out and line == "" then
      break
    elseif out then
      out[#out + 1] = line
    end
  end
  return table.concat(assert(out, "no diagrams section"), "\n")
end

---Check that `text` has each of `needles`, and neither a warning nor an error.
---@param text string
---@param needles string[]
local function expect_section(text, needles)
  for _, needle in ipairs(needles) do
    eq({ needle, text, text:find(needle, 1, true) ~= nil }, { needle, text, true })
  end
  eq({ text, text:find("WARNING", 1, true), text:find("ERROR", 1, true) }, { text, nil, nil })
end

local ABSENT = {
  "rubric.nvim not found: an explanation's diagrams show as Mermaid source",
  "https://github.com/ksysoev/rubric.nvim",
  "v0.3.0 or later",
}

set[":checkhealth duet: no rubric.nvim, an info line that recommends it, no warning"] = function()
  local text = section()
  expect_section(text, ABSENT)
  eq(text:find("OK", 1, true), nil)
end

-- What the line says when the version is not known.
local UNKNOWN = " (it draws an explanation's diagrams from v0.3.0 on)"

set[":checkhealth duet: rubric.nvim installed"] = MiniTest.new_set({
  parametrize = {
    { "its version", "return { setup = print, version = function() return '0.3.0' end }", ": version 0.3.0" },
    { "a later one", "return { setup = print, version = function() return '0.10.1' end }", ": version 0.10.1" },
    {
      "a git install, its version not known",
      "return { setup = print, version = function() return 'dev' end }",
      ": version dev" .. UNKNOWN,
    },
    { "without version()", "return { setup = print }", UNKNOWN },
    { "a version() that throws", "return { setup = print, version = function() error('no') end }", UNKNOWN },
    { "a version() that gives no string", "return { setup = print, version = function() return {} end }", UNKNOWN },
  },
})

---@param stub string Lua that gives the stub module
---@param version string what the line says after `rubric.nvim found`
set[":checkhealth duet: rubric.nvim installed"]["%s"] = function(_, stub, version)
  child.lua("package.loaded.rubric = assert(loadstring(...))()", { stub })
  local text = section()
  expect_section(text, { "OK rubric.nvim found" .. version, "mermaid-text.lua", ":checkhealth rubric" })
  eq(text:match("rubric%.nvim found([^\n]*)"), version)
  eq(text:find("not found", 1, true), nil)
end

set[":checkhealth duet: a rubric.nvim too old to draw on the page, an info line, no warning"] = function()
  child.lua("package.loaded.rubric = { setup = print, version = function() return '0.2.0' end }")
  local text = section()
  expect_section(text, {
    "rubric.nvim 0.2.0 is too old to draw an explanation's diagrams",
    "Update it to v0.3.0 or later",
  })
  eq(text:find("OK", 1, true), nil)
end

set[":checkhealth duet: another module named rubric is not rubric.nvim"] = function()
  child.lua("package.loaded.rubric = { score = 1 }")
  expect_section(section(), ABSENT)
end

return T
