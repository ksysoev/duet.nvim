-- Acceptance tests of the tools open_file and get_context (issue #14), through the real bridge
-- (`nvim -l bridge/mcp.lua`) started for the session, as the agent does: the case is the
-- agent and writes MCP requests to the bridge. The user edits a file, selects lines and runs
-- `:Duet`; the agent reads the selection with get_context and shows the user another file
-- with open_file, while the focus stays in the agent's terminal.
--
-- Criterion 3 (Claude Code calls open_file when asked to "open the function that handles X")
-- needs the real CLI: see "Manual E2E" in the PR.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local e = dofile("tests/e2e/helpers.lua")
local eq = MiniTest.expect.equality

---@type duet.e2e.Bridge|nil
local current

local T, child = e.new_set({
  hooks = {
    post_case = function()
      if current then
        local bridge = current
        current = nil
        bridge:assert_clean()
      end
    end,
  },
})

---Run `:Duet` and wait for the agent, in Terminal mode; then start the bridge for its
---session and initialize it.
---@return duet.e2e.Bridge
local function open_and_connect()
  e.cmd(child, "Duet")
  e.wait_for_event(child, "ready")
  e.wait_for_mode(child, "t")
  current = e.start_bridge(child, { session = e.session(child).id })
  current:initialize()
  return current
end

local next_id = 10

---Call `tool` through the bridge and return `{ text, is_error }`.
---@param bridge duet.e2e.Bridge
---@param tool string
---@param args? table
---@return table
local function call(bridge, tool, args)
  next_id = next_id + 1
  bridge:request(next_id, "tools/call", { name = tool, arguments = args or vim.empty_dict() })
  local response = bridge:wait_response(next_id)
  assert(response.result, "not a result: " .. vim.inspect(response))
  return { response.result.content[1].text, response.result.isError }
end

-- Criteria 2 and 7
T["get_context returns the selection made before :Duet focused the terminal"] = function()
  e.edit(child, "src/main.lua", e.numbered(20))
  e.type(child, "5G", "V", "2j", "<Esc>", "12G")
  local bridge = open_and_connect()

  bridge:request(1, "tools/list")
  local tools = {}
  for _, tool in ipairs(bridge:wait_response(1).result.tools) do
    tools[tool.name] = tool
  end
  eq(tools.open_file.inputSchema.required, { "path" })
  eq(tools.get_context.inputSchema.properties.include.type, "array")
  -- The description names every built-in provider (no user one is registered here), so the
  -- agent knows what it can ask for.
  local description = tools.get_context.inputSchema.properties.include.description
  local unnamed = vim.tbl_filter(function(name)
    return not description:find("%f[%w_]" .. name .. "%f[^%w_]")
  end, child.lua_get('require("duet.context").names()'))
  eq(unnamed, {})

  eq(call(bridge, "get_context"), {
    table.concat({
      "this:\nsrc/main.lua:L12\n```lua\nline 12\n```",
      "selection:\nsrc/main.lua:L5-L7\n```lua\nline 5\nline 6\nline 7\n```",
      "diagnostics: (none)",
    }, "\n\n"),
    false,
  })
  eq(call(bridge, "get_context", { include = { "selection" } })[1]:find("line 6", 1, true) ~= nil, true)
  -- The user stays in the agent's terminal.
  eq(e.where(child).terminal, true)
  e.wait_for_mode(child, "t")
end

-- Issue #188
T["get_context on a buffer with invalid UTF-8 returns valid JSON"] = function()
  -- A file opened as binary keeps its bytes (else Neovim reads it as latin1): \xe9 (é in
  -- latin1), \xff and a truncated 3-byte sequence.
  e.write_file(child, "latin1.txt", { "caf\233", "a\255b", "c\226\130", "ok ❯" })
  e.cmd(child, "edit ++bin latin1.txt")
  e.type(child, "1G", "V", "3j", "<Esc>")
  local bridge = open_and_connect()

  bridge:request(1, "tools/call", { name = "get_context", arguments = { include = { "selection" } } })
  bridge:wait_response(1)
  local line
  for i, msg in ipairs(bridge.messages) do
    if msg.id == 1 then
      line = bridge.lines[i]
    end
  end
  eq(h.is_utf8(line), true)
  local fffd = "\239\191\189"
  eq(
    vim.json.decode(line).result.content[1].text,
    table.concat({
      "selection:\nlatin1.txt:L1-L4\n```text",
      "caf" .. fffd,
      "a" .. fffd .. "b",
      "c" .. fffd,
      "ok ❯",
      "```",
    }, "\n")
  )
end

-- Criteria 1, 4 and 5
T["open_file shows the file at the line, highlighted, and the focus stays in the terminal"] = function()
  e.edit(child, "src/main.lua", e.numbered(5))
  e.write_file(child, "lib/util.lua", e.numbered(30))
  local bridge = open_and_connect()

  eq(call(bridge, "open_file", { path = "lib/util.lua", line = 12, end_line = 14 }), {
    "opened lib/util.lua:12-14",
    false,
  })
  local shown = child.lua(
    [[
    local buf = vim.fn.bufnr(...)
    local win = vim.fn.win_findbuf(buf)[1]
    local ns = vim.api.nvim_create_namespace("duet.open_file")
    local marks = vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })
    return {
      cursor = win and vim.api.nvim_win_get_cursor(win),
      highlight = marks[1] and { marks[1][2], marks[1][4].end_row },
    }
  ]],
    { vim.fs.joinpath(child.project, "lib/util.lua") }
  )
  eq(shown, { cursor = { 12, 0 }, highlight = { 11, 14 } })
  eq(e.where(child).terminal, true)
  e.wait_for_mode(child, "t")

  -- A missing file is an error result, and nothing moves.
  local missing = call(bridge, "open_file", { path = "lib/nope.lua", line = 1 })
  eq(missing, { "open_file: no such file: " .. vim.fs.joinpath(child.project, "lib/nope.lua"), true })
  eq(e.where(child).terminal, true)
end

-- Criterion 5
T["open_file with focus = true moves the focus to the file"] = function()
  e.edit(child, "src/main.lua", e.numbered(5))
  e.write_file(child, "lib/util.lua", e.numbered(30))
  local bridge = open_and_connect()

  eq(call(bridge, "open_file", { path = "lib/util.lua", line = 20, focus = true }), {
    "opened lib/util.lua:20",
    false,
  })
  local where = e.where(child)
  eq({ where.name, where.line, where.terminal }, { vim.fs.joinpath(child.project, "lib/util.lua"), 20, false })
end

-- Issue #190
T["open_file opens in the code window get_context reads, past a quickfix window"] = function()
  -- Code windows A (top) and B (bottom); the user works in B, opens the quickfix list and
  -- goes to the agent's terminal, so neither the current nor the previous window shows code.
  e.edit(child, "src/a.lua", e.numbered(5))
  e.write_file(child, "src/b.lua", e.numbered(9))
  e.write_file(child, "lib/util.lua", e.numbered(30))
  local bridge = open_and_connect()
  -- Back to A, then B below it; the session runs, so duet tracks the last code window.
  e.normal_mode(child)
  e.type(child, "<C-w>p")
  e.cmd(child, "belowright split src/b.lua")
  e.type(child, "7G")
  local wins = child.lua([[
    local function win_of(name)
      return vim.fn.bufwinid(vim.fn.bufnr(name))
    end
    return { a = win_of("src/a.lua"), b = win_of("src/b.lua") }
  ]])
  e.cmd(child, "copen")
  eq(child.bo.buftype, "quickfix")
  e.cmd(child, "Duet open")
  e.wait_for_mode(child, "t")

  eq(call(bridge, "get_context", { include = { "this" } }), { "this:\nsrc/b.lua:L7\n```lua\nline 7\n```", false })
  eq(call(bridge, "open_file", { path = "lib/util.lua", line = 3 }), { "opened lib/util.lua:3", false })
  local shown = child.lua(
    [[
    local a, b = ...
    local function name(win)
      return vim.fn.fnamemodify(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(win)), ":.")
    end
    return { a = name(a), b = name(b) }
  ]],
    { wins.a, wins.b }
  )
  eq(shown, { a = "src/a.lua", b = "lib/util.lua" })
  -- get_context reads the window open_file used.
  eq(call(bridge, "get_context", { include = { "this" } }), { "this:\nlib/util.lua:L3\n```lua\nline 3\n```", false })
  eq(e.where(child).terminal, true)
end

---The file each of `wins` (name → window) shows, relative to the project.
---@param wins table<string, integer>
---@return table<string, string>
local function shown_in(wins)
  return child.lua(
    [[
    local out = {}
    for name, win in pairs(...) do
      out[name] = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(win)), ":.")
    end
    return out
  ]],
    { wins }
  )
end

-- Issue #209
T["open_file from a floating terminal opens in the code window get_context reads"] = function()
  -- Code windows A (top) and B (bottom); the user works in B, then goes to the floating
  -- terminal from a scratch window, which is closed meanwhile. Closing the float then
  -- enters the tab's first window, A, which must not take the file.
  e.setup_terminal(child, { layout = "float" })
  e.edit(child, "src/a.lua", e.numbered(5))
  e.write_file(child, "src/b.lua", e.numbered(9))
  e.write_file(child, "lib/util.lua", e.numbered(30))
  local bridge = open_and_connect()
  e.normal_mode(child)
  e.cmd(child, "Duet toggle")
  e.cmd(child, "belowright split src/b.lua")
  e.type(child, "7G")
  e.cmd(child, "belowright new")
  e.cmd(child, "setlocal buftype=nofile")
  local wins = child.lua([[
    local function win_of(name)
      return vim.fn.bufwinid(vim.fn.bufnr(name))
    end
    return { a = win_of("src/a.lua"), b = win_of("src/b.lua"), scratch = vim.api.nvim_get_current_win() }
  ]])
  e.cmd(child, "Duet open")
  e.wait_for_mode(child, "t")
  eq(#e.layout(child).floats, 1)
  child.lua("vim.api.nvim_win_close(..., true)", { wins.scratch })
  wins.scratch = nil

  eq(call(bridge, "get_context", { include = { "this" } }), { "this:\nsrc/b.lua:L7\n```lua\nline 7\n```", false })
  eq(call(bridge, "open_file", { path = "lib/util.lua", line = 3 }), { "opened lib/util.lua:3", false })
  eq(shown_in(wins), { a = "src/a.lua", b = "lib/util.lua" })
  eq(e.layout(child).floats, {})
  -- The focus goes to the file (the float is hidden); get_context reads it.
  eq(e.where(child).name, vim.fs.joinpath(child.project, "lib/util.lua"))
  eq(call(bridge, "get_context", { include = { "this" } }), { "this:\nlib/util.lua:L3\n```lua\nline 3\n```", false })
end

-- Issue #209: the documented difference (see duet.context.editor()).
T["get_context reads a floating code window; open_file opens under it"] = function()
  e.edit(child, "src/a.lua", e.numbered(5))
  e.write_file(child, "src/b.lua", e.numbered(9))
  e.write_file(child, "lib/util.lua", e.numbered(30))
  local bridge = open_and_connect()
  e.normal_mode(child)
  local wins = child.lua([[
    local a = vim.fn.bufwinid(vim.fn.bufnr("src/a.lua"))
    local float = vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), true,
      { relative = "editor", row = 2, col = 2, width = 40, height = 10 })
    vim.cmd("edit src/b.lua")
    return { a = a, float = float }
  ]])
  e.type(child, "4G")

  eq(call(bridge, "get_context", { include = { "this" } }), { "this:\nsrc/b.lua:L4\n```lua\nline 4\n```", false })
  eq(call(bridge, "open_file", { path = "lib/util.lua", line = 3 }), { "opened lib/util.lua:3", false })
  eq(shown_in(wins), { a = "lib/util.lua", float = "src/b.lua" })
  -- The focus goes back to the float.
  eq(e.where(child).name, vim.fs.joinpath(child.project, "src/b.lua"))
end

return T
