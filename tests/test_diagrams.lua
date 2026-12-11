-- Unit tests of duet.diagrams (#578): the ```mermaid fences of a text, and a render through a
-- fake renderer, a shell script the case writes into a bin dir that is the child's PATH (with
-- /usr/bin and /bin for the shell's tools), so a real mmdflux or mermaid-ascii on this machine
-- changes nothing.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

-- fences() ---------------------------------------------------------------------------------

T["fences()"] = MiniTest.new_set({
  parametrize = {
    {
      "one fence",
      { "# Title", "```mermaid", "graph TD", "  A --> B", "```", "after" },
      { { source = "graph TD\n  A --> B", first = 2, last = 5 } },
    },
    {
      "two fences",
      { "```mermaid", "graph TD", "```", "text", "```mermaid", "sequenceDiagram", "A->>B: hi", "```" },
      {
        { source = "graph TD", first = 1, last = 3 },
        { source = "sequenceDiagram\nA->>B: hi", first = 5, last = 8 },
      },
    },
    {
      "leading spaces: up to the fence's indent dropped from each line",
      { "  ```mermaid", "  graph TD", "    A --> B", " C", "  ```" },
      { { source = "graph TD\n  A --> B\nC", first = 1, last = 5 } },
    },
    {
      "```Mermaid, with more in the info string",
      { "```Mermaid title", "graph LR", "```" },
      { { source = "graph LR", first = 1, last = 3 } },
    },
    {
      "~~~mermaid",
      { "~~~mermaid", "graph TD", "```", "~~~" },
      { { source = "graph TD\n```", first = 1, last = 4 } },
    },
    {
      "another language left out",
      { "```lua", "print(1)", "```", "```", "graph TD", "```" },
      {},
    },
    {
      "a ```mermaid line inside another block is that block's text",
      { "````markdown", "```mermaid", "graph TD", "```", "````" },
      {},
    },
    {
      "unclosed left out",
      { "```mermaid", "graph TD", "A --> B" },
      {},
    },
    {
      "a shorter fence does not close it, a longer one does",
      { "````mermaid", "graph TD", "```", "`````" },
      { { source = "graph TD\n```", first = 1, last = 4 } },
    },
    {
      "a fence inside a list item: its bullet counts as indent",
      { "- see:", "- ```mermaid", "  graph TD", "  A --> B", "  ```", "- next" },
      { { source = "graph TD\nA --> B", first = 2, last = 5 } },
    },
    {
      "an empty fence",
      { "```mermaid", "```" },
      { { source = "", first = 1, last = 2 } },
    },
    {
      "a backtick in the info string: not a fence",
      { "```mermaid`", "graph TD", "```" },
      {},
    },
  },
})

T["fences()"]["%s"] = function(_, lines, want)
  eq(require("duet.diagrams").fences(table.concat(lines, "\n")), want)
end

-- fence_open() of duet.review.markdown, which fences() and render() share ------------------

T["markdown.fence_open()"] = MiniTest.new_set({
  parametrize = {
    { "backticks with an info string", "```lua  ", { "`", 3, "lua", 0 } },
    { "tildes, indented", "  ~~~~ Mermaid x", { "~", 4, "Mermaid x", 2 } },
    { "after a bullet", "  - ```mermaid", { "`", 3, "mermaid", 4 } },
    { "after a number", "10. ~~~", { "~", 3, "", 4 } },
    { "a backtick in the info string", "```a`b", {} },
    { "two backticks", "``x", {} },
    { "text", "graph TD", {} },
  },
})

T["markdown.fence_open()"]["%s"] = function(_, line, want)
  eq({ require("duet.review.markdown").fence_open(line) }, want)
end

-- render() in a child ------------------------------------------------------------------------

local child = h.new_child()

-- The bin dir of the case: the child's PATH, with the system dirs for the scripts' tools.
local bin

T["render()"] = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.setup()
      bin = h.tmp_dir()
      child.lua(
        [[
        vim.env.PATH = ... .. ":/usr/bin:/bin"
        _G.render = function(source)
          _G.result = nil
          require("duet.diagrams").render(source, function(lines, err)
            _G.result = { lines = lines or vim.NIL, err = err or vim.NIL }
          end)
        end
      ]],
        { bin }
      )
    end,
    post_case = function()
      child.stop()
    end,
  },
})

---Write an executable shell script `name` into the bin dir; `$DIR` in it is the bin dir.
---@param name string
---@param body string
---@return string path
local function script(name, body)
  local path = vim.fs.joinpath(bin, name)
  h.write_file(bin, name, ("#!/bin/sh\nDIR='%s'\n%s\n"):format(bin, body))
  vim.uv.fs_chmod(path, tonumber("755", 8))
  return path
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

---How many times a script that appends a line to `calls` ran.
---@return integer
local function calls()
  local text = read("calls") or ""
  return select(2, text:gsub("\n", ""))
end

---Set duet up in the child with `opts`, log level info.
---@param opts? table
local function setup(opts)
  child.lua("require('duet.config').setup(...)", { vim.tbl_extend("force", { log_level = "info" }, opts or {}) })
end

---Render `source` in the child and wait for the callback.
---@param source string
---@return { lines: string[]|nil, err: string|nil }
local function render(source)
  child.lua("_G.render(...)", { source })
  h.wait(function()
    return child.lua_get("_G.result ~= nil")
  end, 10000)
  local result = child.lua_get("_G.result")
  assert(result, "no render result")
  return {
    lines = result.lines ~= vim.NIL and result.lines or nil,
    err = result.err ~= vim.NIL and result.err or nil,
  }
end

---The child's duet.log.
---@return string
local function log()
  local f = io.open(child.lua_get("require('duet.log').path()"), "rb")
  if not f then
    return ""
  end
  local text = f:read("*a")
  f:close()
  return text
end

T["render()"]["gives the renderer's stdout as lines; it sees the source on stdin and NO_COLOR=1"] = function()
  script("mmdflux", [[cat > "$DIR/stdin"; printf '%s' "$NO_COLOR" > "$DIR/no_color"; printf 'A --> B\n  [box]\n']])
  setup()
  eq(render("graph TD\n  A --> B"), { lines = { "A --> B", "  [box]" } })
  eq(read("stdin"), "graph TD\n  A --> B")
  eq(read("no_color"), "1")
  eq(child.lua_get("_G.notes"), {})
end

T["render()"]["runs diagrams.cmd with its arguments"] = function()
  local path = script("render", [[printf '%s|' "$@"; echo; cat]])
  setup({ diagrams = { cmd = { path, "--ascii", "-x" } } })
  eq(render("graph TD"), { lines = { "--ascii|-x|", "graph TD" } })
end

T["render()"]["unset cmd: mmdflux before mermaid-ascii, else mermaid-ascii"] = function()
  script("mermaid-ascii", "echo mermaid-ascii")
  setup()
  eq(child.lua_get("require('duet.diagrams').resolve()"), { "mermaid-ascii" })
  eq(render("graph TD"), { lines = { "mermaid-ascii" } })
  script("mmdflux", "echo mmdflux")
  eq(child.lua_get("require('duet.diagrams').resolve()"), { "mmdflux" })
  eq(render("graph TD"), { lines = { "mmdflux" } })
end

T["render()"]["the output: escape sequences, carriage returns and blank lines at the end dropped, UTF-8 repaired"] = function()
  script(
    "mmdflux",
    [[printf '\033[1;31mA\033[0m ─ B\r\n\033]0;title\007\033]8;;http://x\033\\C\033]8;;\033\\ \377\n\n  \n\n']]
  )
  setup()
  eq(render("graph TD"), { lines = { "A ─ B", "C \239\191\189" } })
end

-- Each failure: nil and why, no notification, a log line.
T["render()"]["fails"] = MiniTest.new_set({
  parametrize = {
    {
      "no renderer on PATH",
      {},
      false,
      "diagrams: no renderer: neither mmdflux nor mermaid-ascii is on PATH (see :checkhealth duet)",
    },
    { "cmd = false", { cmd = false }, "echo never", "diagrams: rendering is off (diagrams.cmd = false)" },
    {
      "cmd not executable",
      { cmd = { "duet-no-such-renderer" } },
      false,
      "diagrams: duet-no-such-renderer (diagrams.cmd) is not executable",
    },
    {
      "a non-zero exit: stderr's first line",
      {},
      [[printf '\n  Parse error on line 2  \nmore\n' >&2; exit 3]],
      "diagrams: mmdflux exited with code 3: Parse error on line 2",
    },
    { "a non-zero exit without stderr", {}, "exit 1", "diagrams: mmdflux exited with code 1" },
    { "empty output", {}, [[printf '\n  \n']], "diagrams: mmdflux printed nothing" },
  },
})

---@param diagrams table the diagrams options
---@param body string|false the script mmdflux runs; false: none
---@param want string the reason
T["render()"]["fails"]["%s"] = function(_, diagrams, body, want)
  if body then
    script("mmdflux", body)
  end
  setup({ diagrams = diagrams })
  eq(render("graph TD"), { err = want })
  eq(child.lua_get("_G.notes"), {})
  eq(log():find(want, 1, true) ~= nil, true)
end

T["render()"]["a timeout: nil and why, the process gone"] = function()
  script("mmdflux", [[echo $$ > "$DIR/pid"; exec sleep 30]])
  -- Long enough for the script to write its pid: macOS checks a new script before its first run.
  local timeout_ms = h.timeout(2000)
  setup({ diagrams = { timeout_ms = timeout_ms } })
  local result = render("graph TD")
  eq(result, { err = ("diagrams: mmdflux timed out after %d ms"):format(timeout_ms) })
  eq(child.lua_get("_G.notes"), {})
  eq(log():find(result.err, 1, true) ~= nil, true)
  local pid = assert(tonumber(vim.trim(assert(read("pid")))))
  -- The process got SIGTERM: gone, once the system reaped it.
  eq(
    h.wait(function()
      return vim.uv.kill(pid, 0) ~= 0
    end),
    true
  )
end

T["render()"]["the same source and command again: the lines again, the command not run"] = function()
  script("mmdflux", [[echo x >> "$DIR/calls"; cat]])
  setup()
  eq(render("graph TD"), { lines = { "graph TD" } })
  eq(render("graph TD"), { lines = { "graph TD" } })
  eq(calls(), 1)
  -- Another source runs it, and so does another command.
  eq(render("graph LR"), { lines = { "graph LR" } })
  eq(calls(), 2)
  setup({ diagrams = { cmd = { "mmdflux", "-v" } } })
  eq(render("graph TD"), { lines = { "graph TD" } })
  eq(calls(), 3)
end

T["render()"]["after a failure, the same source runs the command again"] = function()
  script("mmdflux", [[echo x >> "$DIR/calls"; if [ -e "$DIR/fail" ]; then exit 2; fi; cat]])
  h.write_file(bin, "fail", "")
  setup()
  eq(render("graph TD"), { err = "diagrams: mmdflux exited with code 2" })
  eq(render("graph TD"), { err = "diagrams: mmdflux exited with code 2" })
  eq(calls(), 2)
  os.remove(vim.fs.joinpath(bin, "fail"))
  eq(render("graph TD"), { lines = { "graph TD" } })
  eq(render("graph TD"), { lines = { "graph TD" } })
  eq(calls(), 3)
end

T["render()"]["the callback always comes on a later turn, also from the cache"] = function()
  script("mmdflux", "cat")
  setup()
  render("graph TD")
  eq(
    child.lua([[
      local called = false
      require("duet.diagrams").render("graph TD", function() called = true end)
      return called
    ]]),
    false
  )
end

T["render()"]["two renders of one source while it runs: one run, both callbacks"] = function()
  h.run({ "mkfifo", vim.fs.joinpath(bin, "gate") })
  script("mmdflux", [[echo x >> "$DIR/calls"; read x < "$DIR/gate"; cat]])
  setup()
  child.lua([[
    _G.got = {}
    for i = 1, 2 do
      require("duet.diagrams").render("graph TD", function(lines) _G.got[i] = lines end)
    end
  ]])
  h.wait(function()
    return calls() == 1
  end)
  h.run({ "sh", "-c", 'echo go > "$1"', "sh", vim.fs.joinpath(bin, "gate") })
  h.wait(function()
    return child.lua_get("#_G.got") == 2
  end)
  eq(child.lua_get("_G.got"), { { "graph TD" }, { "graph TD" } })
  eq(calls(), 1)
end

T["render()"]["never blocks: the editor answers while the renderer runs"] = function()
  h.run({ "mkfifo", vim.fs.joinpath(bin, "gate") })
  script("mmdflux", [[echo x >> "$DIR/calls"; read x < "$DIR/gate"; echo done]])
  setup({ diagrams = { timeout_ms = h.timeout(20000) } })
  child.lua("_G.render('graph TD')")
  h.wait(function()
    return calls() == 1
  end)
  -- The renderer runs, waiting for the gate: the editor answers, and no callback has come.
  eq(child.lua_get("1 + 1"), 2)
  child.lua("vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'typed' })")
  eq(child.lua_get("vim.api.nvim_buf_get_lines(0, 0, -1, false)"), { "typed" })
  eq(child.lua_get("_G.result"), vim.NIL)
  h.run({ "sh", "-c", 'echo go > "$1"', "sh", vim.fs.joinpath(bin, "gate") })
  h.wait(function()
    return child.lua_get("_G.result ~= nil")
  end)
  eq(child.lua_get("_G.result"), { lines = { "done" }, err = vim.NIL })
end

return T
