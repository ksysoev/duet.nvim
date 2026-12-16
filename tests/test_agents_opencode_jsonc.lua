-- opencode's config files are JSONC (duet.agents.opencode.jsonc): comments and trailing commas
-- stripped outside strings, then decoded.
local MiniTest = require("mini.test")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local function jsonc()
  return require("duet.agents.opencode.jsonc")
end

T["strip()"] = MiniTest.new_set()

local strip_cases = {
  { name = "plain JSON stays", text = '{"a": [1, 2], "b": "x"}', want = '{"a": [1, 2], "b": "x"}' },
  { name = "a line comment", text = '{"a": 1} // note', want = '{"a": 1} ' },
  { name = "a line comment keeps its line break", text = '// top\n{"a": 1}', want = '\n{"a": 1}' },
  { name = "a block comment", text = '{/* c */"a": 1}', want = '{ "a": 1}' },
  { name = "a block comment keeps its line breaks", text = '{/* a\nb */"a": 1}', want = '{ \n"a": 1}' },
  { name = "an unterminated block comment", text = '{"a": 1} /* open', want = '{"a": 1}  ' },
  { name = "// in a string, a URL", text = '{"u": "https://x/y"}', want = '{"u": "https://x/y"}' },
  { name = "/* in a string", text = '{"u": "a/*b*/c"}', want = '{"u": "a/*b*/c"}' },
  { name = "an escaped quote in a string", text = '{"q": "a\\"//b"} // c', want = '{"q": "a\\"//b"} ' },
  { name = "an escaped backslash ends no string", text = '{"q": "a\\\\"} // c', want = '{"q": "a\\\\"} ' },
  { name = "a trailing comma before }", text = '{"a": 1,}', want = '{"a": 1}' },
  { name = "a trailing comma before ]", text = "[1, 2,]", want = "[1, 2]" },
  { name = "a trailing comma before whitespace", text = "[1,\n  ]", want = "[1\n  ]" },
  { name = "a trailing comma before a comment", text = "[1, // x\n]", want = "[1 \n]" },
  { name = "a comma in a string stays", text = '["a,"]', want = '["a,"]' },
  { name = "a comma between values stays", text = "[1, 2]", want = "[1, 2]" },
}

for _, case in ipairs(strip_cases) do
  T["strip()"][case.name] = function()
    eq(jsonc().strip(case.text), case.want)
  end
end

T["decode()"] = MiniTest.new_set()

T["decode()"]["reads a config with comments and trailing commas"] = function()
  local text = table.concat({
    "\239\187\191// opencode.jsonc",
    "{",
    '  "$schema": "https://opencode.ai/config.json", // the schema',
    '  /* skills */ "skills": { "paths": ["~/a", "~/b",], },',
    "}",
  }, "\n")
  local value, err = jsonc().decode(text)
  eq(err, nil)
  eq(value, { ["$schema"] = "https://opencode.ai/config.json", skills = { paths = { "~/a", "~/b" } } })
end

T["decode()"]["reads an empty text, or one of comments only, as an empty object"] = function()
  for _, text in ipairs({ "", "  \n", "// nothing\n/* yet */" }) do
    local value, err = jsonc().decode(text)
    eq({ value, err }, { vim.empty_dict(), nil })
  end
end

T["decode()"]["says why a text does not parse"] = function()
  local value, err = jsonc().decode('{"skills": ')
  eq(value, nil)
  eq(type(err), "string")
end

return T
