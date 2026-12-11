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

---Write an executable shell script `name` into the bin dir; `$DIR` in it is the bin dir.
---@param name string
---@param body string
---@return string path
local function script(name, body)
  h.write_file(bin, name, ("#!/bin/sh\nDIR='%s'\n%s\n"):format(bin, body))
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

---Start a render of `source` in the child; its result in `_G.result` (result()).
---@param source string
local function start(source)
  child.lua(
    [[
    _G.result = nil
    require("duet.diagrams").render(..., function(lines, err)
      _G.result = { lines = lines, err = err }
    end)
  ]],
    { source }
  )
end

---Wait for the callback of the render started last, and give its result.
---@return { lines?: string[], err?: string }
local function result()
  h.wait(function()
    return child.lua_get("_G.result ~= nil")
  end, 10000)
  return child.lua_get("_G.result")
end

---Render `source` in the child and wait for the callback.
---@param source string
---@return { lines?: string[], err?: string }
local function render(source)
  start(source)
  return result()
end

---A file of the bin dir: its text, or nil.
---@param name string
---@return string|nil
local function read(name)
  local f = io.open(vim.fs.joinpath(bin, name), "rb")
  if not f then
    return nil
  end
  local text = f:read("*a")
  f:close()
  return text
end

---Wait until the bin dir has the file `name` (a script wrote it); fail naming it if not.
---@param name string
---@return string text
local function wait_file(name)
  if not h.wait(function()
    return read(name) ~= nil
  end, 10000) then
    error(("the renderer did not write %s: it did not start"):format(name), 2)
  end
  return assert(read(name))
end

---How many times a script that appends a line to `calls` ran.
---@return integer
local function calls()
  return select(2, (read("calls") or ""):gsub("\n", ""))
end

---Whether the child's duet.log has `reason` at `level` ("INFO", "WARN").
---@param level string
---@param reason string
---@return boolean
local function logged(level, reason)
  local f = io.open(vim.fs.joinpath(child.log_dir, "duet.log"), "rb")
  local text = f and f:read("*a") or ""
  if f then
    f:close()
  end
  return text:find(level .. "%s+%[[^%]]*%] " .. vim.pesc(reason)) ~= nil
end

-- A diagrams.timeout_ms no renderer of these cases reaches, scaled.
local LONG = h.timeout(20000)

set["diagrams.cmd: its command renders, a renderer on PATH not run; :checkhealth duet names it"] = function()
  use_bin()
  script("mmdflux", "echo mmdflux")
  local path = script("render", [[printf '%s\n' "$*"; cat]])
  e.setup(child, { diagrams = { cmd = { path, "--ascii" } } })
  eq(render("graph TD\n  A --> B"), { lines = { "--ascii", "graph TD", "  A --> B" } })
  expect_report(checkhealth(), { ("OK `%s --ascii` (diagrams.cmd): %s"):format(path, path) })
  eq(e.notes(child), {})
end

set["a render gives the renderer's stdout as lines; it sees the source on stdin and NO_COLOR=1"] = function()
  use_bin()
  script("mmdflux", [[cat > "$DIR/stdin"; printf '%s' "$NO_COLOR" > "$DIR/no_color"; printf 'A --> B\n  [box]\n']])
  e.setup(child, { diagrams = { timeout_ms = LONG } })
  eq(render("graph TD\n  A --> B"), { lines = { "A --> B", "  [box]" } })
  eq({ read("stdin"), read("no_color") }, { "graph TD\n  A --> B", "1" })
  eq(e.notes(child), {})
end

set["a render with diagrams.cmd unset runs"] = MiniTest.new_set({
  parametrize = {
    { "mmdflux before mermaid-ascii", { "mermaid-ascii", "mmdflux" }, "mmdflux" },
    { "mermaid-ascii when it alone is on PATH", { "mermaid-ascii" }, "mermaid-ascii" },
  },
})

---@param on_path string[] the renderers on PATH
---@param want string the one that runs
set["a render with diagrams.cmd unset runs"]["%s"] = function(_, on_path, want)
  use_bin()
  for _, name in ipairs(on_path) do
    script(name, "echo " .. name)
  end
  e.setup(child, { diagrams = { timeout_ms = LONG } })
  eq(render("graph TD"), { lines = { want } })
end

-- Each failure: nil and why, no notification, a log line (off and none found at info, a command
-- that fails at warn).
set["a render fails"] = MiniTest.new_set({
  parametrize = {
    {
      "no renderer on PATH",
      {},
      false,
      "diagrams: no renderer: neither mmdflux nor mermaid-ascii is on PATH (see :checkhealth duet)",
      "INFO",
    },
    { "rendering off", { cmd = false }, "echo never", "diagrams: rendering is off (diagrams.cmd = false)", "INFO" },
    {
      "a non-zero exit: stderr's first line",
      {},
      [[printf '\n  Parse error on line 2  \nmore\n' >&2; exit 3]],
      "diagrams: mmdflux exited with code 3: Parse error on line 2",
      "WARN",
    },
    { "empty output", {}, [[printf '\n  \n']], "diagrams: mmdflux printed nothing", "WARN" },
  },
})

---@param diagrams table the diagrams options
---@param body string|false the script mmdflux runs; false: none
---@param want string the reason
---@param level string the log level of its line
set["a render fails"]["%s"] = function(_, diagrams, body, want, level)
  use_bin()
  if body then
    script("mmdflux", body)
  end
  e.setup(child, { log_level = "info", diagrams = vim.tbl_extend("keep", diagrams, { timeout_ms = LONG }) })
  eq(render("graph TD"), { err = want })
  eq(e.notes(child), {})
  eq(logged(level, want), true)
end

set["diagrams.timeout_ms: a renderer that takes longer is stopped, nil and why, no notification"] = function()
  use_bin()
  script("mmdflux", [[echo $$ > "$DIR/pid"; exec sleep 30]])
  -- Long enough for the script to start: macOS checks a new script before its first run.
  local timeout_ms = h.timeout(4000)
  e.setup(child, { diagrams = { timeout_ms = timeout_ms } })
  start("graph TD")
  local pid = assert(tonumber(vim.trim(wait_file("pid"))))
  local want = ("diagrams: mmdflux timed out after %d ms"):format(timeout_ms)
  eq(result(), { err = want })
  eq(e.notes(child), {})
  eq(logged("WARN", want), true)
  -- The process is gone, once the system reaped it.
  eq(
    h.wait(function()
      return vim.uv.kill(pid, 0) ~= 0
    end),
    true
  )
end

set["a render again: the same source from the cache, after a failure the renderer runs again"] = function()
  use_bin()
  script("mmdflux", [[echo x >> "$DIR/calls"; if [ -e "$DIR/fail" ]; then exit 2; fi; cat]])
  e.setup(child, { diagrams = { timeout_ms = LONG } })
  eq(render("graph TD"), { lines = { "graph TD" } })
  eq(render("graph TD"), { lines = { "graph TD" } })
  eq(calls(), 1)
  h.write_file(bin, "fail", "")
  eq(render("graph LR"), { err = "diagrams: mmdflux exited with code 2" })
  os.remove(vim.fs.joinpath(bin, "fail"))
  eq(render("graph LR"), { lines = { "graph LR" } })
  eq(calls(), 3)
end

set["a render never blocks: the editor answers while the renderer runs"] = function()
  use_bin()
  h.run({ "mkfifo", vim.fs.joinpath(bin, "gate") })
  script("mmdflux", [[echo x >> "$DIR/calls"; read x < "$DIR/gate"; echo done]])
  e.setup(child, { diagrams = { timeout_ms = LONG } })
  start("graph TD")
  eq(
    h.wait(function()
      return calls() == 1
    end),
    true
  )
  -- The renderer waits for the gate: the editor takes a command, and no callback has come.
  e.cmd(child, "enew | call setline(1, 'typed')")
  eq(child.api.nvim_buf_get_lines(0, 0, -1, false), { "typed" })
  eq(child.lua_get("_G.result"), vim.NIL)
  h.run({ "sh", "-c", 'echo go > "$1"', "sh", vim.fs.joinpath(bin, "gate") })
  eq(result(), { lines = { "done" } })
end

return T
