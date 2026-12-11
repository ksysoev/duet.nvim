-- Tests of duet.review.walkthrough.diagram (issue #579): its pure helpers in process (the
-- description's placeholders, the float's content, title and geometry), draw_parts() with a
-- part's own group, and a walkthrough without a panel (its header) in a child Neovim: no user
-- entry point opens one, so the walkthrough's module opens it. The walkthrough as a user sees it
-- is in tests/e2e/test_walkthrough_diagrams.lua.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local diagram = require("duet.review.walkthrough.diagram")

local T = MiniTest.new_set()

---A ```mermaid fence of `lines`, as text.
---@param lines string[]
---@return string
local function fence(lines)
  return "```mermaid\n" .. table.concat(lines, "\n") .. "\n```"
end

local HINT = "DuetDiagramHint"

T["placeholders()"] = MiniTest.new_set({
  parametrize = {
    {
      "a part without diagrams is given as it is",
      { { text = "Title", markdown = false }, { text = "S\n" .. fence({ "graph LR" }), markdown = true } },
      "gm",
      { { text = "Title", markdown = false }, { text = "S\n" .. fence({ "graph LR" }), markdown = true } },
      {},
    },
    {
      "one fence between two lines",
      { { text = "Flow:\n" .. fence({ "  graph LR", "A-->B" }) .. "\nDone.", markdown = true, diagrams = true } },
      "gm",
      {
        { text = "Flow:", markdown = true },
        { text = "[diagram: graph LR] gm", markdown = false, hl = HINT },
        { text = "Done.", markdown = true },
      },
      { "  graph LR\nA-->B" },
    },
    {
      "two fences, the blank lines next to them kept",
      {
        {
          text = "One:\n\n" .. fence({ "graph LR" }) .. "\n\nTwo:\n" .. fence({ "", "graph TD" }) .. "\n",
          markdown = true,
          diagrams = true,
        },
      },
      "gm",
      {
        { text = "One:", markdown = true },
        { text = "", markdown = false },
        { text = "[diagram: graph LR] gm", markdown = false, hl = HINT },
        { text = "", markdown = false },
        { text = "Two:", markdown = true },
        { text = "[diagram: graph TD] gm", markdown = false, hl = HINT },
        { text = "", markdown = false },
      },
      { "graph LR", "\ngraph TD" },
    },
    {
      "a blank source, and no key",
      { { text = fence({ "  " }), markdown = false, diagrams = true } },
      false,
      { { text = "[diagram]", markdown = false, hl = HINT } },
      { "  " },
    },
    {
      "another fence stays as written",
      { { text = "```lua\nx()\n```", markdown = true, diagrams = true } },
      "gm",
      { { text = "```lua\nx()\n```", markdown = true, diagrams = true } },
      {},
    },
  },
})

-- `key` false: no key (a nil would end the case's arguments).
T["placeholders()"]["%s"] = function(_, parts, key, want_parts, want_sources)
  local got, sources = diagram.placeholders(parts, key or nil)
  eq(got, want_parts)
  eq(sources, want_sources)
end

T["content()"] = MiniTest.new_set({
  parametrize = {
    { "pending", { "graph LR" }, {}, { "rendering…" }, {} },
    { "rendered", { "graph LR" }, { { lines = { "+--+", "|A |" } } }, { "+--+", "|A |" }, {} },
    {
      "failed: the reason, then the source",
      { "graph LR\nA-->B" },
      { { err = "diagrams: no" } },
      { "diagrams: no", "graph LR", "A-->B" },
      { { 0, "DuetDiagramError" } },
    },
    {
      "two: a rule as wide as the widest line between them",
      { "a", "b" },
      { { lines = { "abc" } }, nil },
      { "abc", ("─"):rep(10), "rendering…" },
      { { 1, "FloatBorder" } },
    },
  },
})

T["content()"]["%s"] = function(_, sources, results, want_lines, want_hls)
  local lines, hls = diagram.content(sources, results)
  eq(lines, want_lines)
  eq(hls, want_hls)
end

T["title()"] = function()
  eq({ diagram.title(1), diagram.title(2), diagram.title(3) }, { "Diagram", "Diagrams (2)", "Diagrams (3)" })
end

T["geometry()"] = MiniTest.new_set({
  parametrize = {
    {
      "sized to the lines, at the area's top-left",
      { row = 2, col = 31, width = 89, height = 30 },
      { "abcdefghijklmnopqrst", "x" },
      "Diagram",
      { row = 2, col = 31, width = 20, height = 2 },
    },
    {
      "as wide as the title",
      { row = 0, col = 0, width = 89, height = 30 },
      { "ab" },
      "Diagrams (2)",
      { row = 0, col = 0, width = 14, height = 1 },
    },
    {
      "clamped to the area, its border inside",
      { row = 1, col = 10, width = 40, height = 6 },
      { ("x"):rep(100), "2", "3", "4", "5", "6", "7" },
      "Diagram",
      { row = 1, col = 10, width = 38, height = 4 },
    },
    {
      "at least one cell",
      { row = 0, col = 0, width = 2, height = 2 },
      {},
      "Diagram",
      { row = 0, col = 0, width = 1, height = 1 },
    },
  },
})

T["geometry()"]["%s"] = function(_, area, lines, title, want)
  local got = diagram.geometry(area, lines, title)
  eq({ row = got.row, col = got.col, width = got.width, height = got.height }, want)
  eq({ got.relative, got.title }, { "editor", " " .. title .. " " })
end

T["draw_parts(): a part with hl, each of its rows in that group"] = function()
  local lines, spans = require("duet.review.markdown").draw_parts(
    {
      { text = "**a**", markdown = true },
      { text = "[diagram: x y z] gm", markdown = false, hl = HINT },
    },
    30,
    function(line)
      return require("duet.buf").wrap(line, 12)
    end
  )
  eq(lines, { "a", "[diagram: x", "y z] gm" })
  eq(spans, { { 0, 0, 1, "DuetMarkdownStrong", 1 }, { 1, 0, 11, HINT, 1 }, { 2, 0, 7, HINT, 1 } })
end

-- A walkthrough without a panel: its header --------------------------------------------------

local child = h.new_child()

T["without a panel"] = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.setup()
    end,
    post_case = function()
      child.stop()
    end,
  },
})

T["without a panel"]["the header shows the placeholder, the float the diagram the same way"] = function()
  local root = h.git_repo({
    { files = { ["a.lua"] = { "one", "two" } }, message = "initial" },
    { files = { ["a.lua"] = { "ONE", "two" } } },
  })
  local bin = h.tmp_dir()
  h.write_file(bin, "render", "#!/bin/sh\nsed 's/^/R| /'\n")
  vim.uv.fs_chmod(vim.fs.joinpath(bin, "render"), tonumber("755", 8))
  child.lua(
    [[
    local root, cmd = ...
    require("duet").setup({ diagrams = { cmd = { cmd } } })
    vim.fn.chdir(root)
    require("duet.review.source").resolve({ cwd = root }, function(source, err)
      assert(source, err)
      local walk = assert(require("duet.review.walkthrough.model").parse({
        title = "T",
        overview = "Flow:\n```mermaid\ngraph LR\n```",
        groups = { { title = "G", steps = { { title = "All", body = "x", file = "a.lua" } } } },
      }))
      _G.session = assert(require("duet.review.walkthrough").open(walk, {
        source = source,
        panel = false,
        on_submit = function()
          return true
        end,
      }))
    end)
  ]],
    { root, vim.fs.joinpath(bin, "render") }
  )
  eq(
    h.wait(function()
      return child.lua([[
        local s = _G.session
        if not (s and s.view:header_window()) then
          return false
        end
        for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
          local buf = vim.api.nvim_win_get_buf(win)
          if vim.api.nvim_buf_get_name(buf):find("duet://diagram", 1, true) then
            return vim.deep_equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "R| graph LR" })
          end
        end
        return false
      ]])
    end),
    true
  )
  local header = child.lua([[
    local buf = vim.api.nvim_win_get_buf(_G.session.view:header_window())
    local ns = vim.api.nvim_get_namespaces()["duet.review.header"]
    local hints = {}
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
      if m[4].hl_group == "DuetDiagramHint" then
        hints[#hints + 1] = m[2]
      end
    end
    return { lines = vim.api.nvim_buf_get_lines(buf, 1, -1, false), hints = hints }
  ]])
  eq(header, { lines = { "T", "", "Flow:", "[diagram: graph LR] gm" }, hints = { 4 } })
  -- The float over the diff, below the header; the focus not in it.
  local float = child.lua([[
    local header = _G.session.view:header_window()
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(win)):find("duet://diagram", 1, true) then
        return {
          top = vim.api.nvim_win_get_position(win)[1],
          below = vim.api.nvim_win_get_height(header),
          current = vim.api.nvim_get_current_win() == win,
        }
      end
    end
  ]])
  eq({ float.top >= float.below, float.current }, { true, false })
end

return T
