-- Unit tests of duet.review.explain.model (issue #339): the explain tool's arguments
-- parsed and checked against the diff, and the panel's outline, the description of each
-- position, the note of a step on code (issue #545) and the heading of a group (issue #546).
-- The tool and its view are in tests/test_tools_explain.lua and tests/e2e/test_explain.lua.

local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local model = require("duet.review.explain.model")

local T = MiniTest.new_set()

---A valid explanation's arguments: two groups (the second on zeta.lua before alpha.lua, not in
---alphabetical order) and a text step, with `patch` merged over the first step.
---@param patch? table
---@return table
local function args(patch)
  return {
    title = "Rename b",
    overview = "Renamed b to B.",
    groups = {
      {
        title = "Core",
        attention = "focus",
        summary = "The rename itself.",
        steps = {
          vim.tbl_extend(
            "force",
            { title = "The new name", body = "B now.", file = "zeta.lua", line = 2 },
            patch or {}
          ),
          { title = "Why", body = "" },
        },
      },
      {
        title = "Callers",
        steps = {
          { title = "A caller", body = "Uses B.", file = "./alpha.lua", line = 1, end_line = 3, attention = "skim" },
        },
      },
    },
  }
end

T["parse"] = MiniTest.new_set()

T["parse"]["a valid explanation: its steps in order, ./ dropped, sides and positions"] = function()
  local walk = assert(model.parse(args()))
  eq(walk.title, "Rename b")
  eq(#walk.groups, 2)
  eq(walk.groups[1].summary, "The rename itself.")
  local steps = model.steps(walk)
  eq(
    vim.tbl_map(function(s)
      return { s.title, s.file or "", s.side, s.line or 0, s.end_line or 0, s.group, s.index }
    end, steps),
    {
      { "The new name", "zeta.lua", "+", 2, 0, 1, 1 },
      { "Why", "", "+", 0, 0, 1, 2 },
      { "A caller", "alpha.lua", "+", 1, 3, 2, 1 },
    }
  )
  eq(model.files(walk), { "zeta.lua", "alpha.lua" })
end

T["parse"]["titles of several lines are one line: the panel shows one row each"] = function()
  local input = args({ title = "The new\r\n  name" })
  input.title = "Rename\nb"
  input.groups[1].title = "Core\n\nchanges"
  local walk = assert(model.parse(input))
  eq({ walk.title, walk.groups[1].title, model.steps(walk)[1].title }, { "Rename b", "Core changes", "The new name" })
  local entries = model.outline(walk, {})
  eq({ entries[2].label, entries[3].label }, { "1. Core changes [focus]", "1.1 The new name" })
end

-- Issue #547: the protocol asks for short notes in plain prose, but that is guidance only.
T["parse"]["a long markdown body, a long summary and a vague title are accepted as given"] = function()
  local body = "# Heading\n\n```\na --> b\n```\n\n" .. string.rep("A sentence that goes on. ", 40)
  local input = args({ title = "Fix", body = body })
  input.groups[1].summary = string.rep("A summary line.\n", 6)
  input.overview = string.rep("An overview line.\n", 30)
  local walk = assert(model.parse(input))
  local step = model.steps(walk)[1]
  eq(
    { step.title, step.body, walk.groups[1].summary, walk.overview },
    { "Fix", body, input.groups[1].summary, input.overview }
  )
end

T["parse"]["side old is the old side; JSON null is as missing"] = function()
  local walk = assert(model.parse(args({ side = "old", end_line = vim.NIL })))
  local step = model.steps(walk)[1]
  eq({ step.side, step.end_line }, { "-", nil })
end

T["parse"]["errors"] = MiniTest.new_set({
  parametrize = {
    { "no arguments", vim.NIL, "explain: missing title; missing overview; no groups" },
    {
      "a missing title",
      { overview = "", groups = args().groups },
      "explain: missing title",
    },
    {
      "a step without a title",
      args({ title = vim.NIL }),
      "explain: group 1 step 1: missing title",
    },
    { "a blank step title", args({ title = "  " }), "explain: group 1 step 1: missing title" },
    { "a step without a body", args({ body = vim.NIL }), "explain: group 1 step 1: missing body" },
    {
      "a bad attention",
      args({ attention = "skip" }),
      'explain: group 1 step 1: attention must be "focus" or "skim"',
    },
    { "a number reason", args({ reason = 3 }), "explain: group 1 step 1: reason must be a string" },
    { "a blank reason", args({ reason = " \n " }), "explain: group 1 step 1: reason must not be blank" },
    { "an empty reason", args({ reason = "" }), "explain: group 1 step 1: reason must not be blank" },
    {
      "a reason of 41 characters",
      args({ reason = string.rep("x", 41) }),
      "explain: group 1 step 1: reason is longer than 40 characters",
    },
    {
      "a bad group reason",
      {
        title = "t",
        overview = "",
        groups = { { title = "g", reason = { "x" }, steps = { { title = "s", body = "" } } } },
      },
      "explain: group 1: reason must be a string",
    },
    {
      "end_line before line",
      args({ line = 9, end_line = 5 }),
      "explain: group 1 step 1: end_line 5 is before line 9",
    },
    { "line zero", args({ line = 0 }), "explain: group 1 step 1: line must be an integer of at least 1" },
    {
      "a fractional line",
      args({ line = 1.5 }),
      "explain: group 1 step 1: line must be an integer of at least 1",
    },
    { "a number file", args({ file = 3 }), "explain: group 1 step 1: file must be a non-empty string" },
    { "a bad side", args({ side = "left" }), 'explain: group 1 step 1: side must be "new" or "old"' },
    {
      "line without file",
      args({ file = vim.NIL, line = 2 }),
      "explain: group 1 step 1: line needs file",
    },
    {
      "end_line without line",
      args({ line = vim.NIL, end_line = 2 }),
      "explain: group 1 step 1: end_line needs line",
    },
    { "a table body", args({ body = { "x" } }), "explain: group 1 step 1: body must be a string" },
    {
      "an empty group",
      { title = "t", overview = "", groups = { { title = "Empty", steps = {} } } },
      "explain: group 1: no steps",
    },
    {
      "a group without a title",
      { title = "t", overview = "", groups = { { steps = { { title = "s", body = "" } } } } },
      "explain: group 1: missing title",
    },
    {
      "a bad group attention",
      {
        title = "t",
        overview = "",
        groups = { { title = "g", attention = 1, steps = { { title = "s", body = "" } } } },
      },
      'explain: group 1: attention must be "focus" or "skim"',
    },
    {
      "groups not an array",
      { title = "t", overview = "", groups = { a = 1 } },
      "explain: groups must be an array",
    },
    {
      "a step that is not an object",
      { title = "t", overview = "", groups = { { title = "g", steps = { "s" } } } },
      "explain: group 1 step 1: must be an object",
    },
    {
      "several problems, each named",
      {
        title = "t",
        overview = "",
        groups = {
          { title = "g", steps = { { body = "" }, { title = "s", body = "", attention = "x" } } },
          { title = "h", steps = {} },
        },
      },
      'explain: group 1 step 1: missing title; group 1 step 2: attention must be "focus" or "skim"; '
        .. "group 2: no steps",
    },
  },
})

T["parse"]["errors"]["%s"] = function(_, input, want)
  local walk, err = model.parse(input)
  eq({ walk, err }, { nil, want })
end

T["parse"]["reasons"] = MiniTest.new_set({
  parametrize = {
    { "none", vim.NIL, nil },
    { "trimmed", "  concurrency  ", "concurrency" },
    { "a line break: a space", "error\n  path", "error path" },
    { "a tab: a space", "error\tpath", "error path" },
    { "40 characters", string.rep("x", 40), string.rep("x", 40) },
    -- Characters, not bytes: 40 of "é" are 80 bytes.
    { "40 multibyte characters", string.rep("é", 40), string.rep("é", 40) },
  },
})

T["parse"]["reasons"]["%s"] = function(_, reason, want)
  local walk = assert(model.parse(args({ reason = reason })))
  eq(walk.groups[1].steps[1].reason, want)
end

T["check"] = MiniTest.new_set({
  parametrize = {
    { "every step fits", {}, { ["zeta.lua"] = { new = 3 }, ["alpha.lua"] = { new = 3 } }, {} },
    {
      "a file not in the diff",
      {},
      { ["zeta.lua"] = { new = 3 } },
      { "group 2 step 1: alpha.lua is not in the diff" },
    },
    {
      "a range past the end of the new side",
      {},
      { ["zeta.lua"] = { new = 3 }, ["alpha.lua"] = { new = 2 } },
      { "group 2 step 1: alpha.lua:1-3 is past the end (2 lines)" },
    },
    {
      "a line past the end of the old side",
      { side = "old", line = 4 },
      { ["zeta.lua"] = { old = 1, new = 9 }, ["alpha.lua"] = { new = 3 } },
      { "group 1 step 1: zeta.lua:4 (old side) is past the end (1 line)" },
    },
    {
      "the old side of an added file has no lines",
      { side = "old", line = 1 },
      { ["zeta.lua"] = { old = 0, new = 9 }, ["alpha.lua"] = { new = 3 } },
      { "group 1 step 1: zeta.lua:1 (old side) is past the end (0 lines)" },
    },
    {
      "a step on a file without a line needs the file only",
      { line = vim.NIL },
      { ["zeta.lua"] = {}, ["alpha.lua"] = { new = 3 } },
      {},
    },
  },
})

T["check"]["%s"] = function(_, patch, files, want)
  eq(model.check(assert(model.parse(args(patch))), files), want)
end

-- Hunks are { old_start, old_count, new_start, new_count }. args() has a step on zeta.lua:2 and
-- one on alpha.lua:1-3, both on the new side.
T["uncovered"] = MiniTest.new_set({
  parametrize = {
    {
      "every hunk overlaps a step's range: none",
      {},
      { { "zeta.lua", { { 2, 1, 2, 1 } } }, { "alpha.lua", { { 1, 1, 3, 3 } } } },
      {},
    },
    {
      "a hunk past the step's range on the same side",
      {},
      { { "zeta.lua", { { 2, 1, 2, 1 }, { 5, 0, 6, 2 } } }, { "alpha.lua", { { 4, 1, 4, 1 } } } },
      { { "zeta.lua:6-7", "zeta.lua", "+", 6, 7 }, { "alpha.lua:4", "alpha.lua", "+", 4, 0 } },
    },
    {
      "a step on the old side does not cover lines added at its line",
      { side = "old", line = 2 },
      { { "zeta.lua", { { 1, 0, 2, 2 } } }, { "alpha.lua", {} } },
      { { "zeta.lua:2-3", "zeta.lua", "+", 2, 3 } },
    },
    {
      "a step on the new side does not cover removed lines: they are on the old side",
      {},
      { { "zeta.lua", { { 2, 1, 2, 1 }, { 5, 2, 4, 0 } } }, { "alpha.lua", {} } },
      { { "zeta.lua:5-6 (old side)", "zeta.lua", "-", 5, 6 } },
    },
    {
      "a step on the old side covers removed lines it overlaps",
      { side = "old", line = 6, end_line = 9 },
      { { "zeta.lua", { { 5, 2, 4, 0 } } }, { "alpha.lua", {} } },
      {},
    },
    {
      "a deleted file and an added file no step names, in the order of the files",
      {},
      {
        { "gone.lua", { { 1, 3, 0, 0 } } },
        { "zeta.lua", { { 2, 1, 2, 1 } } },
        { "new.lua", { { 0, 0, 1, 2 } } },
        { "alpha.lua", {} },
      },
      { { "gone.lua:1-3 (old side)", "gone.lua", "-", 1, 3 }, { "new.lua:1-2", "new.lua", "+", 1, 2 } },
    },
    {
      "a binary file no step names: the file, on no line",
      {},
      { { "zeta.lua", { { 2, 1, 2, 1 } } }, { "alpha.lua", {} }, { "img.png", {} } },
      { { "img.png", "img.png", "+", 0, 0 } },
    },
    {
      "a binary file a step names is covered",
      { file = "img.png", line = vim.NIL },
      { { "zeta.lua", { { 2, 1, 2, 1 } } }, { "alpha.lua", {} }, { "img.png", {} } },
      { { "zeta.lua:2", "zeta.lua", "+", 2, 0 } },
    },
    {
      "a step on a file without a line covers all of it",
      { line = vim.NIL },
      { { "zeta.lua", { { 2, 1, 2, 1 }, { 8, 1, 8, 1 } } }, { "alpha.lua", {} } },
      {},
    },
  },
})

T["uncovered"]["%s"] = function(_, patch, files, want)
  local walk = assert(model.parse(args(patch)))
  local got = model.uncovered(
    walk,
    vim.tbl_map(function(f)
      return { path = f[1], hunks = f[2] }
    end, files)
  )
  eq(
    vim.tbl_map(function(s)
      return { s.title, s.file, s.side, s.line or 0, s.end_line or 0 }
    end, got),
    want
  )
  for _, step in ipairs(got) do
    eq(step.body, "")
  end
end

T["uncovered"]["description_parts(): the agent's text as markdown, duet's lines not; joined, description()"] = function()
  local walk = assert(model.parse(args()))
  model.add_uncovered(walk, {})
  local parts = model.description_parts(walk, 0)
  eq(parts, {
    { text = "Rename b", markdown = false },
    { text = "", markdown = false },
    { text = "Renamed b to B.", markdown = true, diagrams = true },
  })
  for pos = 0, #model.steps(walk) do
    local texts = vim.tbl_map(function(part)
      return part.text
    end, model.description_parts(walk, pos))
    eq({ pos, table.concat(texts, "\n") }, { pos, model.description(walk, pos) })
  end
end

T["uncovered"]["description_parts(): diagrams in the overview and a text step's body only"] = function()
  local walk = assert(model.parse({
    title = "T",
    overview = "O",
    groups = {
      {
        title = "G",
        summary = "S",
        steps = {
          { title = "Text", body = "B1" },
          { title = "Whole", body = "B2", file = "a.lua" },
        },
      },
    },
  }))
  local function flagged(pos)
    local out = {}
    for _, part in ipairs(model.description_parts(walk, pos)) do
      if part.diagrams then
        out[#out + 1] = part.text
      end
    end
    return out
  end
  eq({ flagged(0), flagged(1), flagged(2) }, { { "O" }, { "B1" }, {} })
end

T["uncovered"]["the group: last, in the outline and the steps, the count in the overview's header"] = function()
  local walk = assert(model.parse(args()))
  model.add_uncovered(walk, {})
  eq({ #walk.groups, walk.uncovered }, { 2, nil })
  eq(model.description(walk, 0), "Rename b\n\nRenamed b to B.")

  local files = {
    { path = "zeta.lua", hunks = { { 2, 1, 2, 1 }, { 5, 0, 6, 2 } } },
    { path = "alpha.lua", hunks = {} },
    { path = "img.png", hunks = {} },
  }
  model.add_uncovered(walk, model.uncovered(walk, files))
  eq(walk.uncovered, 2)
  eq(model.description(walk, 0), "Rename b\n2 changes not covered\n\nRenamed b to B.")
  local entries = model.outline(walk, {})
  eq(
    vim.tbl_map(function(entry)
      return { entry.label, entry.file or "", entry.line or 0 }
    end, vim.list_slice(entries, 7)),
    {
      { "3. Not covered by the explanation", "", 0 },
      { "3.1 zeta.lua:6-7", "zeta.lua", 0 },
      { "3.2 img.png", "img.png", 0 },
    }
  )
  local steps = model.steps(walk)
  eq(#steps, 5)
  eq({ steps[4].group, steps[4].index, steps[5].index }, { 3, 1, 2 })
  -- A step on lines: nothing in the description, a note with no lines; one on a whole file: the
  -- description.
  eq(model.description(walk, 4), "")
  eq(model.note(walk, 4), { suffix = "", lines = {} })
  eq(model.description(walk, 5), "Group 3/3 · Step 2/2\nNot covered by the explanation › img.png")
  eq(model.note(walk, 5), nil)

  local one = assert(model.parse(args()))
  model.add_uncovered(one, model.uncovered(one, { files[1] }))
  eq(model.description(one, 0), "Rename b\n1 change not covered\n\nRenamed b to B.")
end

T["outline"] = MiniTest.new_set()

T["outline"]["the overview, the groups and the steps in the order given, with reviewed marks"] = function()
  local walk = assert(model.parse(args()))
  local entries, kinds = model.outline(walk, { [3] = true })
  eq(
    vim.tbl_map(function(entry)
      return { entry.label, entry.indent or 0, entry.marks or "", entry.file or "", entry.line or 0 }
    end, entries),
    {
      { "Overview", 0, "", "", 0 },
      { "1. Core [focus]", 0, "", "", 0 },
      { "1.1 The new name", 1, "", "zeta.lua", 0 },
      { "1.2 Why", 1, "", "", 0 },
      { "2. Callers", 0, h.glyph(0xEAB2), "", 0 },
      { "2.1 A caller [skim]", 1, h.glyph(0xEAB2), "alpha.lua", 0 },
    }
  )
  eq(kinds, {
    { kind = "overview" },
    { kind = "group", group = 1 },
    { kind = "step", step = 1, group = 1 },
    { kind = "step", step = 2, group = 1 },
    { kind = "group", group = 2 },
    { kind = "step", step = 3, group = 2 },
  })
  -- The attention's highlight is on its suffix.
  eq(entries[2].highlights, { { 0, 7, "DuetExplainGroup" }, { 8, 15, "DuetExplainFocus" } })
  eq(entries[6].line_hl, "DuetReviewReviewed")
  -- Group 2's only step is reviewed: so is the group.
  eq(entries[5].line_hl, "DuetReviewReviewed")
end

---args() with reasons: on group 1 (focus), on its first step (no attention) and on group 2's
---step (skim); group 1's second step has none of its own.
---@return table
local function reason_args()
  local input = args({ reason = "public API" })
  input.groups[1].reason = "concurrency"
  input.groups[2].steps[1].reason = "generated"
  return input
end

T["outline"]["reasons: in the attention's mark, or alone, highlighted as the attention"] = function()
  local entries = model.outline(assert(model.parse(reason_args())), {})
  eq(
    vim.tbl_map(function(entry)
      return entry.label
    end, entries),
    {
      "Overview",
      "1. Core [focus: concurrency]",
      "1.1 The new name [public API]",
      "1.2 Why",
      "2. Callers",
      "2.1 A caller [skim: generated]",
    }
  )
  eq(entries[2].highlights, { { 0, 7, "DuetExplainGroup" }, { 8, 28, "DuetExplainFocus" } })
  -- A reason alone has no attention to be highlighted as.
  eq(entries[3].highlights, nil)
  eq(entries[6].highlights, { { 13, 30, "DuetExplainSkim" } })
end

T["outline"]["a group's reviewed mark"] = MiniTest.new_set({
  parametrize = {
    { "no step reviewed", {}, { false, false } },
    { "one of group 1's two steps", { [1] = true }, { false, false } },
    { "both of group 1's steps", { [1] = true, [2] = true }, { true, false } },
    { "group 2's step only", { [3] = true }, { false, true } },
    { "every step", { [1] = true, [2] = true, [3] = true }, { true, true } },
  },
})

T["outline"]["a group's reviewed mark"]["%s"] = function(_, reviewed, want)
  local walk = assert(model.parse(args()))
  local entries = model.outline(walk, reviewed)
  local got = {}
  for _, index in ipairs({ 2, 5 }) do
    local entry = entries[index]
    local done = entry.marks == h.glyph(0xEAB2) and entry.line_hl == "DuetReviewReviewed"
    -- Either both or neither.
    eq(done or (entry.marks == nil and entry.line_hl == nil), true)
    got[#got + 1] = done
  end
  eq(got, want)
end

T["outline"]["group_steps: the first and the last step of each group"] = MiniTest.new_set({
  parametrize = {
    { "the first group", 1, { 1, 2 } },
    { "the second group", 2, { 3, 3 } },
  },
})

T["outline"]["group_steps: the first and the last step of each group"]["%s"] = function(_, g, want)
  local walk = assert(model.parse(args()))
  eq({ model.group_steps(walk, g) }, want)
end

T["outline"]["positions and entries"] = MiniTest.new_set({
  parametrize = {
    { "the overview", 1, 0 },
    { "a group: its first step", 2, 1 },
    { "a step", 4, 2 },
    { "the second group: its first step", 5, 3 },
  },
})

T["outline"]["positions and entries"]["%s"] = function(_, index, pos)
  local walk = assert(model.parse(args()))
  local _, kinds = model.outline(walk, {})
  eq(model.position_of(walk, kinds[index]), pos)
  eq(model.entry_of(kinds, 0), 1)
  eq(model.entry_of(kinds, 3), 6)
end

T["description"] = MiniTest.new_set({
  parametrize = {
    { "the overview", 0, "Rename b\n\nRenamed b to B." },
    { "a step on code: nothing (its note is in the diff)", 1, "" },
    {
      "a text step: where it is, its group's attention and summary",
      2,
      "Group 1/2 · Step 2/2\nCore › Why [focus]\nThe rename itself.",
    },
    { "a step on code with its own attention: nothing", 3, "" },
  },
})

T["description"]["%s"] = function(_, pos, want)
  eq(model.description(assert(model.parse(args())), pos), want)
end

T["description"]["an empty overview: the title only"] = function()
  local input = args()
  input.overview = ""
  eq(model.description(assert(model.parse(input)), 0), "Rename b")
end

T["description"]["a text step: its own attention, its body after a blank line"] = function()
  local input = args()
  input.groups[1].steps[2] = { title = "Why", body = "Because.\nReally.", attention = "skim" }
  eq(
    model.description(assert(model.parse(input)), 2),
    "Group 1/2 · Step 2/2\nCore › Why [skim]\nThe rename itself.\n\nBecause.\nReally."
  )
end

T["description"]["a step on a whole file (no line, no marker in the diff): as a text step"] = function()
  local walk = assert(model.parse(args({ line = vim.NIL })))
  eq(model.description(walk, 1), "Group 1/2 · Step 1/2\nCore › The new name [focus]\nThe rename itself.\n\nB now.")
  eq(model.note(walk, 1), nil)
end

-- #745: the overview and a text step are shown on a page, with their parts.
T["page_parts"] = MiniTest.new_set({
  parametrize = {
    { "the overview", function(_) end, 0, true },
    {
      "an empty overview: no page",
      function(input)
        input.overview = ""
      end,
      0,
      false,
    },
    {
      "an overview of white space: no page",
      function(input)
        input.overview = "  \n "
      end,
      0,
      false,
    },
    { "a text step", function(_) end, 2, true },
    { "a step on code: no page", function(_) end, 1, false },
    {
      "a step on a whole file: no page (its description is the view's)",
      function(input)
        input.groups[1].steps[1].line = nil
      end,
      1,
      false,
    },
  },
})

T["page_parts"]["%s"] = function(_, patch, pos, paged)
  local input = args()
  patch(input)
  local walk = assert(model.parse(input))
  local parts = model.page_parts(walk, pos)
  eq(parts ~= nil, paged)
end

---A text step's explanation: one group of `group` with the step `step`, after a step on code.
---@param group table
---@param step table
---@return duet.explain.Explanation
local function text_step(group, step)
  return assert(model.parse({
    title = "T",
    overview = "O",
    groups = {
      vim.tbl_extend("force", {
        title = "Core",
        steps = {
          { title = "Code", body = "", file = "a.lua", line = 1 },
          vim.tbl_extend("force", { title = "Why it works", body = "" }, step),
        },
      }, group),
      { title = "Rest", steps = { { title = "R", body = "", file = "b.lua", line = 1 } } },
    },
  }))
end

---The parts of `walk`'s page at `pos`, each `<m|·><d|·>|<text>` (markdown, diagrams).
---@param walk duet.explain.Explanation
---@param pos integer
---@return string[]
local function page_of(walk, pos)
  return vim.tbl_map(function(part)
    return ("%s%s|%s"):format(part.markdown and "m" or "·", part.diagrams and "d" or "·", part.text)
  end, assert(model.page_parts(walk, pos)))
end

T["page_parts: the head, in markdown"] = MiniTest.new_set({
  parametrize = {
    {
      "a text step: its title a heading, where it is under it, then its body",
      {},
      { body = "Because **it** does." },
      { "m·|# Why it works\n\nGroup 1/2 · Step 2/2 · Core", "··|", "md|Because **it** does." },
    },
    {
      "no body: the head alone",
      {},
      {},
      { "m·|# Why it works\n\nGroup 1/2 · Step 2/2 · Core" },
    },
    {
      "the group's summary under the head, before the body",
      { summary = "The *core*." },
      { body = "B" },
      { "m·|# Why it works\n\nGroup 1/2 · Step 2/2 · Core", "··|", "m·|The *core*.", "··|", "md|B" },
    },
    {
      "the step's attention and reason",
      {},
      { attention = "focus", reason = "concurrency" },
      { "m·|# Why it works\n\nGroup 1/2 · Step 2/2 · Core · **focus**: concurrency" },
    },
    {
      "the group's attention and reason",
      { attention = "skim", reason = "generated" },
      {},
      { "m·|# Why it works\n\nGroup 1/2 · Step 2/2 · Core · **skim**: generated" },
    },
    {
      "an attention alone",
      { attention = "focus" },
      {},
      { "m·|# Why it works\n\nGroup 1/2 · Step 2/2 · Core · **focus**" },
    },
    {
      "a reason alone",
      {},
      { reason = "subtle" },
      { "m·|# Why it works\n\nGroup 1/2 · Step 2/2 · Core · subtle" },
    },
    {
      "titles of two lines: on one",
      { title = "Core\npart" },
      { title = "Why\nit works" },
      { "m·|# Why it works\n\nGroup 1/2 · Step 2/2 · Core part" },
    },
  },
})

T["page_parts: the head, in markdown"]["%s"] = function(_, group, step, want)
  eq(page_of(text_step(group, step), 2), want)
end

T["page_parts: the head, in markdown"]["a context step: the position says so, the context note under it"] = function()
  local walk = text_step({}, {})
  local step = model.steps(walk)[2]
  step.context = true
  eq(page_of(walk, 2), { "m·|# Why it works\n\nGroup 1/2 · Step 2/2 · context · Core\n" .. model.CONTEXT_NOTE })
end

T["page_parts: the head, in markdown"]["the overview: `# Overview`, the title and the count under it"] = function()
  local walk = assert(model.parse(args()))
  eq(page_of(walk, 0), { "m·|# Overview\n\nRename b", "··|", "md|Renamed b to B." })
  walk.uncovered = 2
  eq(page_of(walk, 0)[1], "m·|# Overview\n\nRename b\n2 changes not covered")
  walk.uncovered = 1
  eq(page_of(walk, 0)[1], "m·|# Overview\n\nRename b\n1 change not covered")
  walk.title = "Two\nlines"
  eq(page_of(walk, 0)[1], "m·|# Overview\n\nTwo lines\n1 change not covered")
  walk.title = ""
  eq(page_of(walk, 0)[1], "m·|# Overview\n\n1 change not covered")
  walk.uncovered = nil
  eq(page_of(walk, 0)[1], "m·|# Overview")
end

T["subject"] = MiniTest.new_set({
  parametrize = {
    {
      "the overview",
      { kind = "overview" },
      {},
      { label = "overview", name = "the overview of the explanation", lines = { "Rename b", "", "Renamed b to B." } },
    },
    {
      "a group",
      { kind = "group", group = 1 },
      {},
      { label = "group 1", name = 'group 1 of the explanation, "Core"', lines = { "The rename itself." } },
    },
    {
      "a group without a summary",
      { kind = "group", group = 2 },
      {},
      { label = "group 2", name = 'group 2 of the explanation, "Callers"', lines = {} },
    },
    {
      "a step on code, its lines moved by edits",
      { kind = "step", step = 3, group = 2 },
      { line = 4, end_line = 6 },
      {
        label = "step 2.1",
        name = 'step 2.1 of the explanation, "A caller" (alpha.lua:4-6), in the group "Callers"',
        lines = { "Uses B." },
      },
    },
    {
      "a text step without a note",
      { kind = "step", step = 2, group = 1 },
      {},
      { label = "step 1.2", name = 'step 1.2 of the explanation, "Why", in the group "Core"', lines = {} },
    },
  },
})

T["subject"]["%s"] = function(_, kind, at, want)
  eq(model.subject(assert(model.parse(args())), kind, at), want)
end

T["subject of a step on a whole file, on removed lines"] = MiniTest.new_set({
  parametrize = { { { line = vim.NIL }, "zeta.lua" }, { { side = "old" }, "zeta.lua:2 (old side)" } },
})

T["subject of a step on a whole file, on removed lines"]["names its place"] = function(patch, place)
  local given = args(patch)
  if patch.line == vim.NIL then
    given.groups[1].steps[1].line = nil
  end
  eq(
    model.subject(assert(model.parse(given)), { kind = "step", step = 1, group = 1 }).name,
    ('step 1.1 of the explanation, "The new name" (%s), in the group "Core"'):format(place)
  )
end

T["note"] = MiniTest.new_set()

T["note"]["of each position"] = MiniTest.new_set({
  parametrize = {
    { "the overview: none", {}, 0, nil },
    { "a text step: none", {}, 2, nil },
    {
      "a step on code: its group's attention, its body",
      {},
      1,
      { suffix = " [focus]", suffix_hl = "DuetExplainFocus", lines = { "B now." } },
    },
    {
      "a step's own attention",
      {},
      3,
      { suffix = " [skim]", suffix_hl = "DuetExplainSkim", lines = { "Uses B." } },
    },
    {
      "an empty body: no lines",
      { body = "" },
      1,
      { suffix = " [focus]", suffix_hl = "DuetExplainFocus", lines = {} },
    },
    {
      "a body of several lines: its line breaks kept, an empty line too, none after the last",
      { body = "One.\n\nTwo words.\n" },
      1,
      { suffix = " [focus]", suffix_hl = "DuetExplainFocus", lines = { "One.", "", "Two words." } },
    },
    {
      "blank lines at the end (of white space only): dropped, those inside kept",
      { body = "One.\n \t\nTwo.\n\n  \n\t\n" },
      1,
      { suffix = " [focus]", suffix_hl = "DuetExplainFocus", lines = { "One.", " \t", "Two." } },
    },
    {
      "a body of white space only: no lines",
      { body = "  \n\t\n " },
      1,
      { suffix = " [focus]", suffix_hl = "DuetExplainFocus", lines = {} },
    },
    {
      "a body of one blank line: no lines",
      { body = " " },
      1,
      { suffix = " [focus]", suffix_hl = "DuetExplainFocus", lines = {} },
    },
    {
      "white space at the start of the body and of its lines: kept",
      { body = "\n  One.\n    Two." },
      1,
      { suffix = " [focus]", suffix_hl = "DuetExplainFocus", lines = { "", "  One.", "    Two." } },
    },
    {
      "a long line: not wrapped",
      { body = ("word "):rep(40) .. "end" },
      1,
      { suffix = " [focus]", suffix_hl = "DuetExplainFocus", lines = { ("word "):rep(40) .. "end" } },
    },
  },
})

T["note"]["of each position"]["%s"] = function(_, patch, pos, want)
  eq(model.note(assert(model.parse(args(patch))), pos), want)
end

T["note"]["no attention anywhere: no suffix"] = function()
  local input = args()
  input.groups[1].attention = nil
  eq(model.note(assert(model.parse(input)), 1), { suffix = "", lines = { "B now." } })
end

-- The heading of a group in the diff (issue #546).
T["heading"] = MiniTest.new_set()

-- The heading of group 1 of args(), its summary as given.
---@param summary string[]
---@return table
local function core(summary)
  return { name = "Group 1/2: Core", suffix = " [focus]", suffix_hl = "DuetExplainFocus", summary = summary }
end

local CODE = { title = "Also", body = "", file = "zeta.lua", line = 3 }
local TEXT = { title = "Why", body = "" }
local WHOLE = { title = "Whole", body = "", file = "zeta.lua" }

T["heading"]["of each step"] = MiniTest.new_set({
  parametrize = {
    -- { name, the change to args() (false: none), the steps k to ask about, pos, the headings of those steps }
    {
      "the first step on code, current: its group's name, attention and summary",
      false,
      { 1 },
      1,
      { core({ "The rename itself." }) },
    },
    { "the first step on code at the overview: no summary", false, { 1 }, 0, { core({}) } },
    { "the first step on code while another step is current: no summary", false, { 1 }, 3, { core({}) } },
    { "a text step: none", false, { 2 }, 2, { vim.NIL } },
    {
      "a later step on code of the group: none, the first keeps it",
      function(input)
        input.groups[1].steps[2] = CODE
      end,
      { 1, 2 },
      2,
      { core({}), vim.NIL },
    },
    {
      "a text step first: the heading on the first step with a file and a line",
      function(input)
        table.insert(input.groups[1].steps, 1, TEXT)
      end,
      { 1, 2 },
      2,
      { vim.NIL, core({ "The rename itself." }) },
    },
    {
      "a step on a whole file first (no marker): skipped",
      function(input)
        table.insert(input.groups[1].steps, 1, WHOLE)
      end,
      { 1, 2 },
      1,
      { vim.NIL, core({}) },
    },
    {
      "no step on code in the group: none for any of its steps",
      function(input)
        input.groups[1].steps = { TEXT, WHOLE }
      end,
      { 1, 2 },
      1,
      { vim.NIL, vim.NIL },
    },
    {
      "a summary of several lines: its line breaks kept, the blank lines at its end dropped",
      function(input)
        input.groups[1].summary = "One.\n\n  Two.\n \t\n\n"
      end,
      { 1 },
      1,
      { core({ "One.", "", "  Two." }) },
    },
    {
      "a group without a summary or attention: an empty summary, no suffix",
      false,
      { 3 },
      3,
      { { name = "Group 2/2: Callers", suffix = "", summary = {} } },
    },
    {
      "a group's attention and reason",
      function(input)
        input.groups[1].reason = "concurrency"
      end,
      { 1 },
      0,
      {
        {
          name = "Group 1/2: Core",
          suffix = " [focus: concurrency]",
          suffix_hl = "DuetExplainFocus",
          summary = {},
        },
      },
    },
    {
      "a group's reason alone: no highlight of an attention",
      function(input)
        input.groups[2].reason = "generated"
      end,
      { 3 },
      0,
      { { name = "Group 2/2: Callers", suffix = " [generated]", summary = {} } },
    },
    { "a position past the last step: none", false, { 4 }, 4, { vim.NIL } },
  },
})

T["heading"]["of each step"]["%s"] = function(_, change, ks, pos, want)
  local input = args()
  if change then
    change(input)
  end
  local walk = assert(model.parse(input))
  local got = {}
  for i, k in ipairs(ks) do
    got[i] = model.heading(walk, k, pos) or vim.NIL
  end
  eq(got, want)
end

T["description reasons"] = MiniTest.new_set()

T["description reasons"]["each the step's, else its group's"] = MiniTest.new_set({
  parametrize = {
    { "the step's own reason, its group's attention", 1, " [focus: public API]", "DuetExplainFocus" },
    { "its own of both", 3, " [skim: generated]", "DuetExplainSkim" },
  },
})

T["description reasons"]["each the step's, else its group's"]["%s"] = function(_, pos, suffix, hl)
  local walk = assert(model.parse(reason_args()))
  -- A step on code: on its title line in the diff (the note), nothing in the description.
  local note = assert(model.note(walk, pos))
  eq({ note.suffix, note.suffix_hl }, { suffix, hl })
  eq(model.description(walk, pos), "")
end

T["description reasons"]["a text step: its group's reason"] = function()
  eq(
    model.description(assert(model.parse(reason_args())), 2),
    "Group 1/2 · Step 2/2\nCore › Why [focus: concurrency]\nThe rename itself."
  )
end

T["description reasons"]["a step on code: the group's reason only with the group's attention"] = MiniTest.new_set({
  parametrize = {
    {
      "no attention of its own: the group's reason",
      vim.NIL,
      vim.NIL,
      " [focus: concurrency]",
      "DuetExplainFocus",
    },
    { "the step's other attention: no reason", "skim", vim.NIL, " [skim]", "DuetExplainSkim" },
    {
      "the step's same attention: the group's reason",
      "focus",
      vim.NIL,
      " [focus: concurrency]",
      "DuetExplainFocus",
    },
    { "the step's own reason wins", "focus", "public API", " [focus: public API]", "DuetExplainFocus" },
  },
})

T["description reasons"]["a step on code: the group's reason only with the group's attention"]["%s"] = function(
  _,
  attention,
  reason,
  suffix,
  hl
)
  local input = args({ attention = attention, reason = reason })
  input.groups[1].reason = "concurrency"
  local note = assert(model.note(assert(model.parse(input)), 1))
  eq({ note.suffix, note.suffix_hl }, { suffix, hl })
end

T["description reasons"]["a reason without an attention: no highlight of its own"] = function()
  local input = args()
  input.groups[1].attention = nil
  input.groups[1].reason = "migration"
  local note = assert(model.note(assert(model.parse(input)), 1))
  eq({ note.suffix, note.suffix_hl }, { " [migration]", nil })
end

T["description reasons"]["the group's reason only with the group's attention"] = MiniTest.new_set({
  parametrize = {
    { "the step's other attention: no reason", "skim", "Core › Why [skim]" },
    { "the step's same attention: the group's reason", "focus", "Core › Why [focus: concurrency]" },
  },
})

T["description reasons"]["the group's reason only with the group's attention"]["%s"] = function(_, attention, want)
  local input = reason_args()
  input.groups[1].steps[2].attention = attention
  local text = model.description(assert(model.parse(input)), 2)
  eq(vim.split(text, "\n")[2], want)
end

T["description reasons"]["a reason without an attention"] = function()
  local input = args()
  input.groups[1].attention = nil
  input.groups[1].reason = "migration"
  eq(
    model.description(assert(model.parse(input)), 2),
    "Group 1/2 · Step 2/2\nCore › Why [migration]\nThe rename itself."
  )
end

-- Context steps: the tool marks a step on a file not in the diff (step.context); args()'s first
-- step, on zeta.lua:2, is one here.
---@param patch? table
---@return duet.explain.Explanation
local function context_walk(patch)
  local walk = assert(model.parse(args(patch)))
  model.steps(walk)[1].context = true
  return walk
end

T["context"] = MiniTest.new_set()

T["context"]["check"] = MiniTest.new_set({
  parametrize = {
    { "a context file long enough", {}, { context = true, new = 5 }, {} },
    {
      "a context file the reviewed version does not have",
      {},
      { context = true, missing = true },
      { "group 1 step 1: zeta.lua is in neither the diff nor the reviewed version" },
    },
    {
      "a range past the end of a context file",
      { end_line = 9 },
      { context = true, new = 4 },
      { "group 1 step 1: zeta.lua:2-9 is past the end (4 lines)" },
    },
    {
      "the old side of a context file",
      { side = "old" },
      { context = true, new = 4 },
      { "group 1 step 1: zeta.lua is not in the diff: a context step shows its new side only" },
    },
    {
      "a context file that could not be read: with why",
      {},
      { context = true, missing = true, error = "read zeta.lua: ENOENT" },
      { "group 1 step 1: zeta.lua is in neither the diff nor the reviewed version (read zeta.lua: ENOENT)" },
    },
    {
      "a path in the repository's .git directory",
      {},
      { git = true },
      { "group 1 step 1: zeta.lua is in the repository's .git directory" },
    },
    {
      "a path outside the repository",
      {},
      { outside = true },
      { "group 1 step 1: zeta.lua is not in the repository" },
    },
  },
})

T["context"]["check"]["%s"] = function(_, patch, counts, want)
  local files = { ["zeta.lua"] = counts, ["alpha.lua"] = { new = 3 } }
  eq(model.check(context_walk(patch), files), want)
end

T["context"]["uncovered: a context step covers nothing, even on a path of the diff"] = function()
  -- The step's range overlaps the hunk: a step on the diff would cover it.
  local got = model.uncovered(context_walk(), {
    { path = "zeta.lua", hunks = { { 2, 1, 2, 1 } } },
    { path = "alpha.lua", hunks = { { 1, 1, 1, 3 } } },
  })
  eq(
    vim.tbl_map(function(step)
      return { step.file, step.line }
    end, got),
    { { "zeta.lua", 2 } }
  )
  -- Nor does a context step on a whole file.
  eq(#model.uncovered(context_walk({ line = vim.NIL }), { { path = "zeta.lua", hunks = {} } }), 1)
end

T["context"]["outline: [context] after the attention, highlighted"] = function()
  local entries = model.outline(context_walk({ attention = "skim" }), {})
  eq({ entries[3].label, entries[3].file, entries[3].side }, {
    "1.1 The new name [skim] [context]",
    "zeta.lua",
    "+",
  })
  -- No line: the explanation's on_select puts the cursor on the step's line (#517).
  eq(entries[3].line, nil)
  eq(entries[3].highlights, { { 17, 23, "DuetExplainSkim" }, { 24, 33, "DuetExplainContext" } })
  entries = model.outline(context_walk(), {})
  eq({ entries[3].label, entries[3].highlights }, {
    "1.1 The new name [context]",
    { { 17, 26, "DuetExplainContext" } },
  })
  -- Other steps are not marked.
  eq(entries[6].label, "2.1 A caller [skim]")
end

T["context"]["note: a line that says so first, then the body; nothing in the description"] = function()
  eq(model.note(context_walk(), 1), {
    suffix = " [focus]",
    suffix_hl = "DuetExplainFocus",
    lines = { "Not in the diff, shown for context.", "B now." },
  })
  eq(model.description(context_walk(), 1), "")
  -- An empty body: that line alone.
  eq(assert(model.note(context_walk({ body = "" }), 1)).lines, { "Not in the diff, shown for context." })
end

T["context"]["description of a context step on a whole file: says context, then a line that says so"] = function()
  local walk = context_walk({ line = vim.NIL })
  eq(
    model.description(walk, 1),
    "Group 1/2 · Step 1/2 · context\nCore › The new name [focus]\nThe rename itself.\n"
      .. "Not in the diff, shown for context.\n\nB now."
  )
  eq(model.note(walk, 1), nil)
end

return T
