local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local function format()
  return require("duet.review.format")
end

-- Record builders.
local function line(file, side, start_line, text, end_line)
  return { file = file, file_level = false, side = side, start_line = start_line, end_line = end_line, text = text }
end

local function file_level(file, text)
  return { file = file, file_level = true, text = text }
end

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      h.reset_modules()
    end,
  },
})

-- format() -------------------------------------------------------------------

T["format()"] = MiniTest.new_set()

local format_cases = {
  { name = "no annotations", records = {}, want = "" },
  { name = "file-level", records = { file_level("a.go", "note") }, want = "## a.go (file-level)\nnote\n" },
  { name = "added line", records = { line("a.go", "+", 43, "note") }, want = "## a.go:43 (+)\nnote\n" },
  { name = "removed line", records = { line("a.go", "-", 18, "note") }, want = "## a.go:18 (-)\nnote\n" },
  { name = "context line", records = { line("a.go", " ", 3, "note") }, want = "## a.go:3 ( )\nnote\n" },
  { name = "range", records = { line("a.go", "+", 43, "note", 67) }, want = "## a.go:43-67 (+)\nnote\n" },
  { name = "multi-line body", records = { line("a.go", "+", 1, "one\n\ntwo") }, want = "## a.go:1 (+)\none\n\ntwo\n" },
  {
    name = "body lines that read as headers are escaped",
    records = { line("a.go", "+", 1, "## x\n ## y\n### z\nnot ## this") },
    want = "## a.go:1 (+)\n ## x\n  ## y\n### z\nnot ## this\n",
  },
  {
    name = "records separated by a blank line",
    records = { line("a.go", "+", 1, "one"), line("a.go", "+", 2, "two") },
    want = "## a.go:1 (+)\none\n\n## a.go:2 (+)\ntwo\n",
  },
  {
    name = "sorted: files in byte order, file-level first, then lines, sides, ranges",
    records = {
      line("b.go", "+", 1, "b"),
      line("a.go", "+", 10, "range", 12),
      line("a.go", "+", 10, "add"),
      line("a.go", " ", 10, "ctx"),
      line("a.go", "-", 10, "del"),
      line("a.go", "+", 2, "two"),
      file_level("a.go", "file"),
      line("B.go", "+", 1, "upper"),
    },
    want = table.concat({
      "## B.go:1 (+)\nupper\n",
      "## a.go (file-level)\nfile\n",
      "## a.go:2 (+)\ntwo\n",
      "## a.go:10 (-)\ndel\n",
      "## a.go:10 ( )\nctx\n",
      "## a.go:10 (+)\nadd\n",
      "## a.go:10-12 (+)\nrange\n",
      "## b.go:1 (+)\nb\n",
    }, "\n"),
  },
  {
    name = "header and footer",
    records = { line("a.go", "+", 1, "note") },
    opts = { header = "Review:", footer = "End." },
    want = "Review:\n\n## a.go:1 (+)\nnote\n\nEnd.",
  },
  {
    name = "a missing file_level is false",
    records = { { file = "a.go", side = "+", start_line = 1, text = "line" }, file_level("a.go", "file") },
    want = "## a.go (file-level)\nfile\n\n## a.go:1 (+)\nline\n",
  },
  { name = "one-line range", records = { line("a.go", "+", 3, "note", 3) }, want = "## a.go:3-3 (+)\nnote\n" },
}

for _, case in ipairs(format_cases) do
  T["format()"][case.name] = function()
    eq(format().format(case.records, case.opts), case.want)
  end
end

T["format()"]["does not change its argument"] = function()
  local records = { line("b.go", "+", 1, "b"), line("a.go", "+", 1, "a") }
  local copy = vim.deepcopy(records)
  format().format(records)
  eq(records, copy)
end

local bad_cases = {
  { name = "not a table", record = "x", err = "must be a table" },
  { name = "no file", record = { file_level = true, text = "x" }, err = "needs a file" },
  { name = "no text", record = { file = "a", file_level = true }, err = "text must be a string" },
  { name = "bad side", record = line("a", "?", 1, "x"), err = "bad side" },
  { name = "no start line", record = line("a", "+", nil, "x"), err = "bad start line" },
  { name = "line zero", record = line("a", "+", 0, "x"), err = "bad start line" },
  { name = "fractional line", record = line("a", "+", 1.5, "x"), err = "bad start line" },
  { name = "end line not a number", record = line("a", "+", 1, "x", "2"), err = "bad end line" },
  { name = "range ending before it starts", record = line("a", "+", 5, "x", 3), err = "bad end line" },
  { name = "newline in file", record = line("a\nb", "+", 1, "x"), err = "line break" },
  { name = "carriage return in file", record = file_level("a\rb", "x"), err = "line break" },
}

for _, case in ipairs(bad_cases) do
  T["format()"]["throws on a malformed annotation: " .. case.name] = function()
    -- With other records, so a sort would meet it before the check if it came first.
    local records = { line("a", "+", 2, "ok"), case.record, line("b", "-", 1, "ok") }
    local ok, err = pcall(format().format, records)
    eq(ok, false)
    eq(tostring(err):find("format: ", 1, true) ~= nil, true)
    eq(tostring(err):find(case.err, 1, true) ~= nil, true)
  end
end

-- Golden: revdiff's README "Output Format" example ---------------------------

-- https://github.com/umputun/revdiff/blob/2f56b21b03602a9a902aa0d2eed70cd61ed5d2ee/README.md#output-format
local GOLDEN = table.concat({
  "## handler.go (file-level)",
  "consider splitting this file into smaller modules",
  "",
  "## handler.go:43 (+)",
  "use errors.Is() instead of direct comparison",
  "",
  "## handler.go:43-67 (+)",
  "refactor this hunk to reduce nesting",
  "",
  "## store.go:18 (-)",
  "don't remove this validation",
  "",
}, "\n")

local GOLDEN_RECORDS = {
  file_level("handler.go", "consider splitting this file into smaller modules"),
  line("handler.go", "+", 43, "use errors.Is() instead of direct comparison"),
  line("handler.go", "+", 43, "refactor this hunk to reduce nesting", 67),
  line("store.go", "-", 18, "don't remove this validation"),
}

T["golden"] = MiniTest.new_set()

T["golden"]["format() gives revdiff's example byte for byte"] = function()
  local shuffled = { GOLDEN_RECORDS[4], GOLDEN_RECORDS[3], GOLDEN_RECORDS[1], GOLDEN_RECORDS[2] }
  eq(format().format(shuffled), GOLDEN)
end

T["golden"]["parse() reads revdiff's example"] = function()
  eq(format().parse(GOLDEN), GOLDEN_RECORDS)
end

-- Round trip -------------------------------------------------------------------

T["round trip"] = MiniTest.new_set()

local round_trip_cases = {
  { name = "line", records = { line("a.go", "+", 43, "note") } },
  { name = "range", records = { line("a.go", "+", 43, "note", 67) } },
  { name = "file-level", records = { file_level("a.go", "note") } },
  { name = "removed side", records = { line("a.go", "-", 18, "note") } },
  { name = "context side", records = { line("plan.md", " ", 3, "note") } },
  { name = "body with a ## line", records = { line("a.go", "+", 1, "before\n## heading\nafter") } },
  { name = "body that is a ## line", records = { line("a.go", "+", 1, "## zero indent") } },
  { name = "body with indented ## lines", records = { line("a.go", "+", 1, " ## one\n  ## two\n### three") } },
  {
    name = "body with blank lines",
    records = { line("a.go", "+", 1, "one\n\n\ntwo\n") },
    last = line("z", "+", 1, "z"),
  },
  { name = "empty body", records = { line("a.go", "+", 1, "") } },
  { name = "file-level path ending in :N", records = { file_level("weird:12", "note") } },
  { name = "file-level path ending in :N-M", records = { file_level("weird:12-34", "note") } },
  { name = "path with a colon", records = { line("a:b.go", "+", 7, "note"), line("c:1.go", "-", 2, "x", 3) } },
  { name = "path with spaces and parens", records = { line("my dir/a (1).go", "+", 5, "note") } },
  {
    name = "several files and records",
    records = {
      file_level("a.go", "file-level\nwith ## inside"),
      line("a.go", "+", 10, "add note"),
      line("a.go", "-", 20, "del range", 25),
      line("b.go", " ", 5, "context\nmulti\n## escaped\nbottom"),
    },
  },
}

for _, case in ipairs(round_trip_cases) do
  T["round trip"][case.name] = function()
    -- A trailing newline survives only on a record that is not the last one (as in
    -- revdiff): `last` sorts after the records.
    local records = vim.list_extend(vim.deepcopy(case.records), { case.last })
    eq(format().parse(format().format(records)), format().sorted(records))
  end
end

T["round trip"]["with header and footer"] = function()
  local opts = { header = "# Review\n\nSome text", footer = "Thanks" }
  local records = { line("a.go", "+", 1, "note"), file_level("b.go", "x") }
  eq(format().parse(format().format(records, opts), opts), records)
end

T["round trip"]["with a header and no records"] = function()
  local opts = { header = "H", footer = "F" }
  eq(format().parse(format().format({}, opts), opts), {})
end

-- parse() ----------------------------------------------------------------------

T["parse()"] = MiniTest.new_set()

local parse_cases = {
  { name = "empty", text = "", want = {} },
  { name = "only whitespace", text = "\n\n  \n", want = {} },
  {
    name = "single add",
    text = "## handler.go:43 (+)\nuse errors.Is()\n",
    want = { line("handler.go", "+", 43, "use errors.Is()") },
  },
  { name = "single del", text = "## store.go:18 (-)\nremoved\n", want = { line("store.go", "-", 18, "removed") } },
  {
    name = "single context",
    text = "## plan.md:3 ( )\ncontext note\n",
    want = { line("plan.md", " ", 3, "context note") },
  },
  {
    name = "file-level",
    text = "## handler.go (file-level)\nneeds refactor\n",
    want = { file_level("handler.go", "needs refactor") },
  },
  {
    name = "range",
    text = "## handler.go:43-67 (+)\nrefactor hunk\n",
    want = { line("handler.go", "+", 43, "refactor hunk", 67) },
  },
  {
    name = "multi-line body",
    text = "## a.go:1 (+)\nline one\nline two\n",
    want = { line("a.go", "+", 1, "line one\nline two") },
  },
  { name = "no final newline", text = "## a.go:1 (+)\nnote", want = { line("a.go", "+", 1, "note") } },
  { name = "CRLF line ends", text = "## a.go:1 (+)\r\none\r\ntwo\r\n", want = { line("a.go", "+", 1, "one\ntwo") } },
  {
    name = "blank lines before the first header",
    text = "\n  \n## a.go:1 (+)\nnote\n",
    want = { line("a.go", "+", 1, "note") },
  },
  {
    name = "escaped header in body",
    text = "## a.go:1 (+)\n ## x\n  ## y\n",
    want = { line("a.go", "+", 1, "## x\n ## y") },
  },
  {
    name = "unescaped ## line in a body",
    text = "## a.go:1 (+)\nbody before\n## not actually a header\nbody after\n",
    want = { line("a.go", "+", 1, "body before\n## not actually a header\nbody after") },
  },
  {
    name = "mixed records",
    text = "## a.go (file-level)\nfile note\n\n## a.go:10 (+)\nline note\n\n## b.go:5 (-)\nb note\n",
    want = { file_level("a.go", "file note"), line("a.go", "+", 10, "line note"), line("b.go", "-", 5, "b note") },
  },
  {
    name = "source order, duplicates kept",
    text = "## h.go:43 (+)\nold\n\n## a.go:1 (+)\na\n\n## h.go:43 (+)\nnew\n",
    want = { line("h.go", "+", 43, "old"), line("a.go", "+", 1, "a"), line("h.go", "+", 43, "new") },
  },
  {
    name = "file-level path ending in :N",
    text = "## foo:12 (file-level)\nnote\n",
    want = { file_level("foo:12", "note") },
  },
  {
    name = "file-level path ending in :N-M",
    text = "## weird:12-34 (file-level)\nnote\n",
    want = { file_level("weird:12-34", "note") },
  },
  { name = "shortest path takes the line", text = "## a:1:2 (+)\nx\n", want = { line("a:1", "+", 2, "x") } },
  { name = "path ending in a colon", text = "## a::1 (+)\nx\n", want = { line("a:", "+", 1, "x") } },
  { name = "path with a type-like part", text = "## a (+):3 (-)\nx\n", want = { line("a (+)", "-", 3, "x") } },
  { name = "line 0 is file-level", text = "## f.go:0 (+)\nx\n", want = { file_level("f.go", "x") } },
  { name = "range from line 0 is file-level", text = "## f.go:0-5 (-)\nx\n", want = { file_level("f.go", "x") } },
  { name = "one-line range", text = "## f.go:3-3 (+)\nx\n", want = { line("f.go", "+", 3, "x", 3) } },
  {
    name = "range ending before it starts is a line",
    text = "## f.go:5-3 (+)\nx\n",
    want = { line("f.go", "+", 5, "x") },
  },
  { name = "range ending at 0 is a line", text = "## f.go:5-0 (-)\nx\n", want = { line("f.go", "-", 5, "x") } },
  {
    name = "a backwards range is a record, not body",
    text = "## a.go:1 (+)\none\n\n## a.go:9-2 (+)\ntwo\n",
    want = { line("a.go", "+", 1, "one"), line("a.go", "+", 9, "two") },
  },
  {
    name = "one trailing blank line dropped",
    text = "## a.go:1 (+)\nnote\n\n\n## b.go:1 (+)\nb\n",
    want = { line("a.go", "+", 1, "note\n"), line("b.go", "+", 1, "b") },
  },
}

for _, case in ipairs(parse_cases) do
  T["parse()"][case.name] = function()
    local records, err = format().parse(case.text)
    eq(err, nil)
    eq(records, case.want)
  end
end

local parse_error_cases = {
  { name = "not a header", text = "## not a real header\nbody\n", err = "malformed annotation header" },
  { name = "line not a number", text = "## file.go:abc (+)\nbody\n", err = "malformed annotation header line number" },
  { name = "unknown type", text = "## file.go:10 (?)\nbody\n", err = "malformed annotation header" },
  { name = "no type", text = "## file.go:10\nbody\n", err = "malformed annotation header" },
  { name = "no line number", text = "## file.go (+)\nbody\n", err = "malformed annotation header line number" },
  { name = "no path", text = "##  (+)\nbody\n", err = "malformed annotation header" },
  { name = "no path before the line", text = "## :5 (+)\nbody\n", err = "malformed annotation header line number" },
  { name = "content before any header", text = "garbage\n## file.go:1 (+)\nbody\n", err = "content before any header" },
  { name = "content and no header", text = "just text\n", err = "content before any header" },
  {
    name = "missing header",
    text = "## a.go:1 (+)\nx\n\nF",
    opts = { header = "H", footer = "F" },
    err = "expected header",
  },
  {
    name = "missing footer",
    text = "H\n\n## a.go:1 (+)\nx\n",
    opts = { header = "H", footer = "F" },
    err = "expected footer",
  },
}

for _, case in ipairs(parse_error_cases) do
  T["parse()"]["error: " .. case.name] = function()
    local records, err = format().parse(case.text, case.opts)
    eq(records, nil)
    ---@cast err string
    eq(vim.startswith(err, "format: "), true)
    eq(err:find(case.err, 1, true) ~= nil, true)
  end
end

-- is_question() --------------------------------------------------------------

T["is_question()"] = MiniTest.new_set()

-- revdiff's rules, as review.questions' defaults.
local REVDIFF = {
  contains = { "??" },
  starts_with = { "explain", "remind", "describe", "what is", "what are", "how does", "how do", "clarify" },
}

local question_cases = {
  { name = "?? anywhere", text = "rename this?? it reads oddly", want = true },
  { name = "?? at the end", text = "why this??", want = true },
  { name = "three question marks", text = "really???", want = true },
  { name = "one question mark is a change request", text = "can you rename this?", want = false },
  { name = "?? on a later line", text = "rename it\nwhy not before??", want = true },
  { name = "starts with explain", text = "Explain this loop", want = true },
  { name = "blanks before the word", text = "  \n what is x", want = true },
  { name = "any case", text = "WHAT ARE these", want = true },
  { name = "how do", text = "how do i call it", want = true },
  { name = "how does", text = "How does this work", want = true },
  { name = "followed by punctuation", text = "clarify: the order", want = true },
  { name = "the word alone", text = "describe", want = true },
  { name = "remind", text = "remind me why", want = true },
  { name = "a longer word is not the word", text = "explaining comment needed", want = false },
  { name = "the word later in the text", text = "please explain this", want = false },
  { name = "followed by an underscore", text = "explain_it here", want = false },
  { name = "followed by a non-ASCII letter", text = "explainé this", want = false },
  { name = "followed by a non-ASCII punctuation", text = "explain… this", want = false },
  { name = "a phrase followed by more of a word", text = "what isn't here", want = false },
  { name = "a phrase split differently", text = "whatis this", want = false },
  { name = "empty text", text = "", want = false },
  { name = "a change request", text = "rename to fooBar", want = false },
  {
    name = "custom rules",
    text = "Q: why",
    rules = { contains = { "q:" }, starts_with = {} },
    want = true,
  },
  {
    name = "custom rules replace revdiff's",
    text = "explain this??",
    rules = { contains = { "!?" }, starts_with = { "why" } },
    want = false,
  },
  { name = "custom starts_with, any case", text = "why so", rules = { starts_with = { "WHY" } }, want = true },
  { name = "no rules: never", text = "explain this??", rules = {}, want = false },
  {
    name = "empty entries are ignored",
    text = "rename",
    rules = { contains = { "" }, starts_with = { "" } },
    want = false,
  },
}

for _, case in ipairs(question_cases) do
  T["is_question()"][case.name] = function()
    eq(format().is_question(case.text, case.rules or REVDIFF), case.want)
  end
end

T["has_questions()"] = MiniTest.new_set()

local has_questions_cases = {
  { name = "none", annotations = {}, want = false },
  { name = "change requests only", annotations = { { text = "rename" }, { text = "drop it" } }, want = false },
  { name = "one question among them", annotations = { { text = "rename" }, { text = "why??" } }, want = true },
}

for _, case in ipairs(has_questions_cases) do
  T["has_questions()"][case.name] = function()
    eq(format().has_questions(case.annotations, REVDIFF), case.want)
  end
end

return T
