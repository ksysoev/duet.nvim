-- The YAML subset of a Kiro Markdown agent's front matter (duet.agents.kiro.front_matter): each
-- construct it reads, each it refuses, and the split of a file into front matter and body.
local MiniTest = require("mini.test")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local function fm()
  return require("duet.agents.kiro.front_matter")
end

---The JSON duet would write for `value`, so empty objects and lists and nulls are compared too.
---@param value any
---@return string
local function json(value)
  return vim.json.encode(value)
end

-- The front matter of Kiro's docs' example Markdown agent, and every construct after it: the
-- YAML, then the value as JSON (decoded, so the key order does not matter).
local parse_cases = {
  {
    name = "the docs' example agent",
    yaml = table.concat({
      "name: code-reviewer",
      "description: Reviews code for quality and security",
      'tools: ["read", "@git"]',
      "model: claude-sonnet-4",
      "mcpServers:",
      "  git:",
      "    command: git-mcp-server",
      "    args: []",
      "resources:",
      "  - file://README.md",
      "  - skill://.kiro/skills/**/SKILL.md",
    }, "\n"),
    want = {
      name = "code-reviewer",
      description = "Reviews code for quality and security",
      tools = { "read", "@git" },
      model = "claude-sonnet-4",
      mcpServers = { git = { command = "git-mcp-server", args = {} } },
      resources = { "file://README.md", "skill://.kiro/skills/**/SKILL.md" },
    },
  },
  { name = "nothing: an empty mapping", yaml = "", want = vim.empty_dict() },
  { name = "only comments", yaml = "# a comment\n\n  # another", want = vim.empty_dict() },
  {
    name = "scalars: strings, booleans, null, numbers",
    yaml = table.concat({
      "s: plain text here",
      "t: true",
      "f: False",
      "n1: null",
      "n2: ~",
      "n3:",
      "i: -42",
      "x: 1.5",
      "e: 2e3",
      "v: 1.2.3",
      "url: http://example.com:8080/a#b",
    }, "\n"),
    want = {
      s = "plain text here",
      t = true,
      f = false,
      n1 = vim.NIL,
      n2 = vim.NIL,
      n3 = vim.NIL,
      i = -42,
      x = 1.5,
      e = 2000,
      v = "1.2.3",
      url = "http://example.com:8080/a#b",
    },
  },
  {
    name = "comments after a value",
    yaml = 'a: b # why\nc: "d" # why\ne: [1] # why\nf: # nothing',
    want = { a = "b", c = "d", e = { 1 }, f = vim.NIL },
  },
  {
    name = "quoted strings and their escapes",
    yaml = table.concat({
      [[d: "a \"q\" \\ \/ \n\t \u00e9 \U0001F600 \x41"]],
      [[s: 'it''s "raw" \n']],
      [["quoted key": 1]],
      [['single key': 2]],
      [[t: "true"]],
    }, "\n"),
    want = {
      d = 'a "q" \\ / \n\t é 😀 A',
      s = 'it\'s "raw" \\n',
      ["quoted key"] = 1,
      ["single key"] = 2,
      t = "true",
    },
  },
  {
    name = "flow collections, nested",
    yaml = [[a: [x, "y, z", 'w', 1, true, [n], {k: v}, ]
b: {k: v, "q": [1, 2], e: {}, l: [], n: }]],
    want = {
      a = { "x", "y, z", "w", 1, true, { "n" }, { k = "v" } },
      b = { k = "v", q = { 1, 2 }, e = vim.empty_dict(), l = {}, n = vim.NIL },
    },
  },
  {
    name = "block sequences: of scalars, of mappings, nested, at the key's indentation",
    yaml = table.concat({
      "a:",
      "  - one",
      "  - two",
      "b:",
      "- three",
      "c:",
      "  - command: x",
      "    timeout_ms: 5",
      "  - command: y",
      "d:",
      "  - - n1",
      "    - n2",
      "  -",
      "    k: v",
    }, "\n"),
    want = {
      a = { "one", "two" },
      b = { "three" },
      c = { { command = "x", timeout_ms = 5 }, { command = "y" } },
      d = { { "n1", "n2" }, { k = "v" } },
    },
  },
  {
    name = "nested mappings",
    yaml = "a:\n  b:\n    c: 1\n  d: 2\ne: 3",
    want = { a = { b = { c = 1 }, d = 2 }, e = 3 },
  },
  {
    name = "a literal block scalar keeps its lines",
    yaml = "p: |\n  line one\n    indented\n\n  last\nnext: 1",
    want = { p = "line one\n  indented\n\nlast\n", next = 1 },
  },
  {
    name = "block scalars' chomping",
    yaml = "strip: |-\n  a\n\nkeep: |+\n  a\n\nclip: |\n  a\n\n",
    want = { strip = "a", keep = "a\n\n", clip = "a\n" },
  },
  {
    name = "a folded block scalar",
    yaml = "p: >\n  one\n  two\n\n  three\n    more\n  four\n",
    want = { p = "one two\nthree\n  more\nfour\n" },
  },
  {
    name = "a block scalar with an indentation digit",
    yaml = "p: |2\n    two more\n  base\n",
    want = { p = "  two more\nbase\n" },
  },
  {
    name = "a block scalar of a sequence item",
    yaml = "a:\n  - |\n    text\n  - b",
    want = { a = { "text\n", "b" } },
  },
  {
    name = "a block scalar keeps a # line",
    yaml = "p: |\n  # heading\n  text",
    -- Its last line ends with a line break: in a file, the closing `---` is on the next line.
    want = { p = "# heading\ntext\n" },
  },
}

T["parse()"] = MiniTest.new_set()

for _, case in ipairs(parse_cases) do
  T["parse()"][case.name] = function()
    local value, err = fm().parse(case.yaml)
    eq(err, nil)
    eq(vim.json.decode(json(value)), vim.json.decode(json(case.want)))
    -- An empty object is written as an object.
    eq(json(value):find("[]", 1, true) ~= nil, json(case.want):find("[]", 1, true) ~= nil)
    eq(json(value):find("{}", 1, true) ~= nil, json(case.want):find("{}", 1, true) ~= nil)
  end
end

-- What the subset refuses, and the error: `line N: <why>`.
local error_cases = {
  { name = "an anchor", yaml = "a: &x 1", err = "line 1: anchors, aliases and tags are not supported" },
  { name = "an alias", yaml = "a: 1\nb: *x", err = "line 2: anchors, aliases and tags are not supported" },
  { name = "a tag", yaml = "a: !!str 1", err = "line 1: anchors, aliases and tags are not supported" },
  { name = "a complex key", yaml = "? a\n: b", err = "line 1: complex keys ('? ') are not supported" },
  { name = "a duplicate key", yaml = "a: 1\nb: 2\na: 3", err = "line 3: a duplicate key 'a'" },
  { name = "a duplicate flow key", yaml = "a: {k: 1, k: 2}", err = "line 1: a duplicate key 'k'" },
  { name = "a tab in indentation", yaml = "a:\n\tb: 1", err = "line 2: a tab in indentation" },
  { name = "a second document", yaml = "a: 1\n---\nb: 2", err = "line 2: a second document is not supported" },
  { name = "a top-level sequence", yaml = "- a", err = "line 1: the front matter must be a mapping of keys to values" },
  { name = "a top-level scalar", yaml = "text", err = "line 1: the front matter must be a mapping of keys to values" },
  { name = "a mapping in a plain value", yaml = "a: b: c", err = "line 1: a mapping value is not allowed here" },
  { name = "a multi-line plain value", yaml = "a: one\n  two", err = "line 2: unexpected indentation" },
  { name = "a multi-line flow", yaml = "a: [1,\n  2]", err = "line 1: a flow collection is not closed on its line" },
  { name = "an unclosed string", yaml = 'a: "b', err = "line 1: a double-quoted string is not closed on its line" },
  {
    name = "an unclosed single-quoted string",
    yaml = "a: 'b",
    err = "line 1: a single-quoted string is not closed on its line",
  },
  { name = "an unknown escape", yaml = [[a: "\q"]], err = "line 1: an unknown escape \\q" },
  { name = "a bad unicode escape", yaml = [[a: "\uD800"]], err = "line 1: a bad escape \\uD800" },
  { name = "text after a quoted value", yaml = 'a: "b" c', err = "line 1: unexpected text after a value: c" },
  { name = "an empty flow entry", yaml = "a: [1, , 2]", err = "line 1: an empty entry in a flow collection" },
  { name = "a sequence item among keys", yaml = "a: 1\n- b", err = "line 2: a sequence item where a key was expected" },
  { name = "a line that is no entry", yaml = "a: 1\nb", err = "line 2: expected 'key: value'" },
  { name = "a sequence as an inline value", yaml = "a: - b", err = "line 1: a sequence is not allowed here" },
  { name = "a reserved character", yaml = "a: @b", err = "line 1: a plain value cannot start with '@'" },
  { name = "an indented line after the top level", yaml = "  a: 1\nb: 2", err = "line 2: unexpected indentation" },
}

T["parse()"]["refuses"] = MiniTest.new_set()

for _, case in ipairs(error_cases) do
  T["parse()"]["refuses"][case.name] = function()
    eq({ fm().parse(case.yaml) }, { nil, case.err })
  end
end

T["parse()"]["numbers its lines from the offset"] = function()
  eq({ fm().parse("a: 1\nb: &x 2", 1) }, { nil, "line 3: anchors, aliases and tags are not supported" })
end

T["split()"] = MiniTest.new_set({
  parametrize = {
    { "front matter and body", "---\nname: a\n---\nBody.\n", { "name: a", "Body.\n" } },
    { "closed by ...", "---\nname: a\n...\nBody.", { "name: a", "Body." } },
    { "an empty front matter", "---\n---\nBody.", { "", "Body." } },
    { "CRLF line ends", "---\r\nname: a\r\n---\r\nBody.\r\n", { "name: a", "Body.\n" } },
    { "a byte order mark", "\239\187\191---\nname: a\n---\n", { "name: a", "" } },
    { "no front matter: all body", "Body.\n---\n", { nil, "Body.\n---\n" } },
    { "not closed: an error", "---\nname: a\n", { nil, nil, "line 1: the front matter has no closing '---'" } },
  },
})

T["split()"]["works"] = function(_, text, want)
  eq({ fm().split(text) }, want)
end

return T
