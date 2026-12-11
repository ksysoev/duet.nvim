-- Acceptance tests of Mermaid diagrams rendered to text (#578): the `diagrams` section of
-- :checkhealth duet in each case, and a render with diagrams.cmd and diagrams.timeout_ms. No UI
-- renders a diagram yet, so the render cases call require("duet.diagrams").render(), its API.
-- The renderers are shell scripts the case writes into a bin dir that is the child's PATH (with
-- /usr/bin and /bin for the scripts' tools), so a real mmdflux or mermaid-ascii on this machine
-- changes nothing.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local set, child = e.new_set()
T["diagrams"] = set

-- The case's bin dir, the child's PATH (use_bin()).
local bin

---Make a new bin dir the child's PATH, with /usr/bin and /bin.
local function use_bin()
  bin = h.tmp_dir()
  child.lua("vim.env.PATH = ... .. ':/usr/bin:/bin'", { bin })
end

---Write an executable shell script `name` into the bin dir.
---@param name string
---@param body string
---@return string path
local function script(name, body)
  h.write_file(bin, name, ("#!/bin/sh\n%s\n"):format(body))
  local path = vim.fs.joinpath(bin, name)
  vim.uv.fs_chmod(path, tonumber("755", 8))
  return path
end

---Run `:checkhealth duet` and return the report's text.
---@return string
local function checkhealth()
  e.cmd(child, "checkhealth duet")
  return table.concat(child.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
end

---Check that `report` has each of `needles` and none of `absent`; fails with the report if not.
---@param report string
---@param needles string[]
---@param absent? string[]
local function expect_report(report, needles, absent)
  for _, needle in ipairs(needles) do
    if not report:find(needle, 1, true) then
      error(("the report does not have %q:\n%s"):format(needle, report), 2)
    end
  end
  for _, needle in ipairs(absent or {}) do
    if report:find(needle, 1, true) then
      error(("the report has %q:\n%s"):format(needle, report), 2)
    end
  end
end

set[":checkhealth duet: the renderer found on PATH, mmdflux first"] = function()
  use_bin()
  script("mermaid-ascii", "cat")
  local mmdflux = script("mmdflux", "cat")
  expect_report(checkhealth(), { "diagrams", "OK mmdflux: " .. mmdflux }, { "WARNING neither mmdflux" })
end

set[":checkhealth duet: mermaid-ascii when it alone is on PATH"] = function()
  use_bin()
  local path = script("mermaid-ascii", "cat")
  expect_report(checkhealth(), { "OK mermaid-ascii: " .. path })
end

set[":checkhealth duet: no renderer, a warning with how to install one"] = function()
  use_bin()
  expect_report(checkhealth(), {
    "WARNING neither mmdflux nor mermaid-ascii is on PATH, so diagrams are shown as Mermaid source",
    "cargo install mmdflux",
    "go install github.com/AlexanderGrooff/mermaid-ascii@latest",
  })
end

set[":checkhealth duet: rendering off"] = function()
  use_bin()
  script("mmdflux", "cat")
  e.setup(child, { diagrams = { cmd = false } })
  expect_report(
    checkhealth(),
    { "rendering is off (diagrams.cmd = false): diagrams are shown as Mermaid source" },
    { "OK mmdflux" }
  )
end

set[":checkhealth duet: a configured command that is not executable"] = function()
  use_bin()
  script("mmdflux", "cat")
  e.setup(child, { diagrams = { cmd = { "duet-no-such-renderer", "--ascii" } } })
  expect_report(checkhealth(), {
    "WARNING `duet-no-such-renderer --ascii` (diagrams.cmd): duet-no-such-renderer is not executable",
  }, { "OK mmdflux" })
end

---Render `source` in the child and wait for the callback.
---@param source string
---@return { lines?: string[], err?: string }
local function render(source)
  child.lua(
    [[
    _G.result = nil
    require("duet.diagrams").render(..., function(lines, err)
      _G.result = { lines = lines, err = err }
    end)
  ]],
    { source }
  )
  h.wait(function()
    return child.lua_get("_G.result ~= nil")
  end, 10000)
  return child.lua_get("_G.result")
end

set["diagrams.cmd: its command renders, a renderer on PATH not run; :checkhealth duet names it"] = function()
  use_bin()
  script("mmdflux", "echo mmdflux")
  local path = script("render", [[printf '%s\n' "$*"; cat]])
  e.setup(child, { diagrams = { cmd = { path, "--ascii" } } })
  eq(render("graph TD\n  A --> B"), { lines = { "--ascii", "graph TD", "  A --> B" } })
  expect_report(checkhealth(), { ("OK `%s --ascii` (diagrams.cmd): %s"):format(path, path) })
  eq(e.notes(child), {})
end

set["diagrams.timeout_ms: a renderer that takes longer is stopped, nil and why, no notification"] = function()
  use_bin()
  script("mmdflux", "exec sleep 30")
  -- Long enough for the script to start: macOS checks a new script before its first run.
  local timeout_ms = h.timeout(2000)
  e.setup(child, { diagrams = { timeout_ms = timeout_ms } })
  eq(render("graph TD"), { err = ("diagrams: mmdflux timed out after %d ms"):format(timeout_ms) })
  eq(e.notes(child), {})
end

return T
