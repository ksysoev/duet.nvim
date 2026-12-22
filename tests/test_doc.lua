local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

---Build the help tags of doc/duet.txt (on a copy, so the repo's doc/ gets no tags file).
---@return table<string, boolean>
local function help_tags()
  local dir = h.tmp_dir()
  vim.fn.writefile(vim.fn.readfile("doc/duet.txt"), dir .. "/duet.txt")
  vim.cmd("helptags " .. vim.fn.fnameescape(dir))
  local tags = {}
  for _, line in ipairs(vim.fn.readfile(dir .. "/tags")) do
    tags[line:match("^([^\t]+)")] = true
  end
  return tags
end

---The Lua value of the `Defaults: >lua` block in doc/duet.txt.
---@param lines string[] lines of doc/duet.txt
---@return any|nil value
---@return string|nil err
local function doc_defaults(lines)
  local start
  for i, line in ipairs(lines) do
    if line == "Defaults: >lua" then
      start = i + 1
      break
    end
  end
  if not start then
    return nil, "no 'Defaults: >lua' line"
  end
  -- The block is the indented (or blank) lines after it; the first other line ends it.
  local block = {}
  for i = start, #lines do
    if not lines[i]:match("^%s") and lines[i] ~= "" then
      break
    end
    block[#block + 1] = lines[i]
  end
  local chunk, err = loadstring("return " .. table.concat(block, "\n"), "Defaults block")
  if not chunk then
    return nil, err
  end
  local ok, value = pcall(chunk)
  if not ok then
    return nil, value
  end
  return value
end

---The size budgets of the root AGENTS.md and of a nested one, in bytes.
local ROOT_BUDGET = 16384
local NESTED_BUDGET = 12288

---Whether a path (or glob) exists, from the repo root.
---@param path string
---@return boolean
local function path_exists(path)
  return #vim.fn.glob(path, false, true) > 0
end

---Paths in an AGENTS.md module map that do not exist and are not marked planned, or that are
---marked planned but exist. Top-level lines (no indent) name a path from `dir`, the AGENTS.md's
---directory ("" for the root, "bridge/" for bridge/AGENTS.md); a top-level directory
---(`lua/duet/`, `tests/`) is the base of the indented lines below it. A file without a
---`## Module map` has no paths.
---@param lines string[] the AGENTS.md's lines
---@param dir string its directory, "" or ending in "/"
---@param exists? fun(path: string): boolean default: the path exists in the repo
---@return string[] wrong each path, with "missing" or "exists but marked planned"
---@return integer checked number of paths checked
local function module_map_gaps(lines, dir, exists)
  exists = exists or path_exists
  local i = 1
  while lines[i] and lines[i] ~= "## Module map" do
    i = i + 1
  end
  i = i + 1
  -- The map is the section's first fenced block: a fence after the next heading is not its.
  while lines[i] and lines[i] ~= "```" and not vim.startswith(lines[i], "## ") do
    i = i + 1
  end
  if lines[i] ~= "```" then
    i = #lines + 1
  end
  local wrong, checked = {}, 0
  if not lines[i] then
    return wrong, checked
  end
  local base = ""
  for j = i + 1, #lines do
    local line = lines[j]
    if line == "```" then
      break
    end
    local indent, paths = line:match("^(%s*)(.-)%s*%-%-")
    if not indent then
      indent, paths = line:match("^(%s*)(.-)%s*$")
    end
    local planned = line:find("%-%- planned %(") ~= nil
    for path in paths:gmatch("%S+") do
      local full = dir .. (indent == "" and "" or base) .. path
      if indent == "" and path:sub(-1) == "/" then
        base = path
      end
      checked = checked + 1
      local found = exists(full)
      if planned and found then
        wrong[#wrong + 1] = full .. ": exists but marked planned"
      elseif not planned and not found then
        wrong[#wrong + 1] = full .. ": missing"
      end
    end
  end
  return wrong, checked
end

---Every AGENTS.md of the repo, relative to its root and sorted; dot-directories (`.git`,
---`.tests`, `.claude`, …) and `node_modules` are skipped.
---@return string[]
local function agents_files()
  local found = {}
  for name, kind in
    vim.fs.dir(".", {
      depth = math.huge,
      skip = function(dir)
        local base = vim.fs.basename(dir)
        return base:sub(1, 1) ~= "." and base ~= "node_modules"
      end,
    })
  do
    if kind == "file" and vim.fs.basename(name) == "AGENTS.md" then
      found[#found + 1] = name
    end
  end
  table.sort(found)
  return found
end

---Why an AGENTS.md is over its size budget, or nil: the root one may have ROOT_BUDGET bytes, a
---nested one NESTED_BUDGET.
---@param path string relative to the repo root
---@param size integer in bytes
---@return string|nil
local function agents_budget(path, size)
  local root = path == "AGENTS.md"
  local budget = root and ROOT_BUDGET or NESTED_BUDGET
  if size <= budget then
    return nil
  end
  return ("%s: %d bytes, over the %d-byte budget of %s AGENTS.md"):format(
    path,
    size,
    budget,
    root and "the root" or "a nested"
  )
end

---The CONTENTS entries of doc/duet.txt and its chapter headings (a `N. TITLE  *tag*` line right
---after a `====` rule), each as `{ number, title (lower case), tag }`.
---@param lines string[] lines of doc/duet.txt
---@return table[] contents
---@return table[] chapters
local function chapters(lines)
  local contents, headings = {}, {}
  for i, line in ipairs(lines) do
    local n, title, tag = line:match("^  (%d+)%. (.-) %.+ |([^|]+)|$")
    if n then
      contents[#contents + 1] = { tonumber(n), title:lower(), tag }
    end
    if i > 1 and lines[i - 1]:match("^=+$") and not vim.startswith(line, "CONTENTS") then
      n, title, tag = line:match("^(%d+)%. (%u[%u ]-)%s+%*([^*]+)%*")
      -- A rule followed by anything else is a chapter this parser can't read: kept as is,
      -- so the comparison with CONTENTS fails rather than skipping it.
      headings[#headings + 1] = n and { tonumber(n), title:lower(), tag } or { line }
    end
  end
  return contents, headings
end

---The lines of the first `>lua` block after the line holding `*tag*` in `lines`, with the
---block's indent of 4 spaces taken off.
---@param lines string[]
---@param tag string
---@return string|nil
local function doc_lua_block(lines, tag)
  local i = 1
  while lines[i] and not lines[i]:find("*" .. tag .. "*", 1, true) do
    i = i + 1
  end
  while lines[i] and not lines[i]:match(">lua$") do
    i = i + 1
  end
  if not lines[i] then
    return nil
  end
  local block = {}
  for j = i + 1, #lines do
    if lines[j]:match("^<") or (lines[j] ~= "" and not lines[j]:match("^    ")) then
      break
    end
    block[#block + 1] = lines[j]:sub(5)
  end
  return table.concat(block, "\n")
end

---The lines of the first ```lua block under the heading `heading` of README.md.
---@param heading string e.g. "## Install"
---@return string|nil
local function readme_lua_block(heading)
  local lines = vim.fn.readfile("README.md")
  local i = 1
  while lines[i] and lines[i] ~= heading do
    i = i + 1
  end
  while lines[i] and lines[i] ~= "```lua" do
    if i > 1 and lines[i]:match("^## ") and lines[i] ~= heading then
      return nil
    end
    i = i + 1
  end
  local block = {}
  for j = (i or 0) + 1, #lines do
    if lines[j] == "```" then
      return table.concat(block, "\n")
    end
    block[#block + 1] = lines[j]
  end
  return nil
end

---Load `code` as a Lua expression (or a chunk that returns one) and give its value.
---@param code string
---@param name string chunk name, for errors
---@return any value
local function lua_value(code, name)
  local chunk, err = loadstring(code:match("^%s*return%s") and code or ("return " .. code), name)
  assert(chunk, err)
  return chunk()
end

---The `<Cmd>…<CR>` a `<Plug>(duet-…)` mapping that plugin/duet.lua defines runs in `mode`,
---or nil when it defines none there. plugin/duet.lua is read in a scratch environment, so the
---mappings of this process are left alone.
---@param plug string e.g. "<Plug>(duet-toggle)"
---@param mode string
---@return string|nil
local function plug_rhs(plug, mode)
  local found ---@type string|nil
  local env = {
    ipairs = ipairs,
    vim = setmetatable({
      g = {},
      fn = {
        has = function()
          return 1
        end,
      },
      api = {
        nvim_create_user_command = function() end,
        nvim_create_augroup = function()
          return 0
        end,
        nvim_create_autocmd = function() end,
      },
      keymap = {
        set = function(modes, lhs, rhs)
          modes = type(modes) == "table" and modes or { modes }
          if lhs == plug and vim.tbl_contains(modes, mode) then
            found = rhs
          end
        end,
      },
    }, { __index = vim }),
  }
  local chunk = assert(loadfile("plugin/duet.lua"))
  setfenv(chunk, env)()
  return found
end

---Problems with the `keys` of a lazy.nvim spec: an entry that is not `{ lhs, rhs, desc = … }`,
---or whose rhs is neither a `<Cmd>Duet …<CR>` naming a built-in subcommand (bare `:Duet`
---toggles) nor a `<Plug>(duet-…)` mapping that runs one in each of the key's modes.
---@param spec table
---@param names string[] the built-in subcommands
---@return string[]
local function key_problems(spec, names)
  local wrong = {}
  for _, key in ipairs(spec.keys or {}) do
    local lhs, rhs = key[1], key[2]
    if type(lhs) ~= "string" or type(rhs) ~= "string" or type(key.desc) ~= "string" then
      wrong[#wrong + 1] = vim.inspect(key)
    else
      local mode_spec = key.mode or "n"
      local modes = type(mode_spec) == "table" and mode_spec or { mode_spec } ---@type string[]
      for _, mode in ipairs(modes) do
        local cmd = rhs:match("^<Plug>%(duet%-") and plug_rhs(rhs, mode) or rhs
        local args = cmd and cmd:match("^<Cmd>Duet(.*)<CR>$")
        local sub = args and (args:match("^ (%S+)") or (args == "" and "toggle"))
        if not sub or not vim.tbl_contains(names, sub) then
          wrong[#wrong + 1] = ("%s (%s): %s"):format(lhs, mode, rhs)
        end
      end
    end
  end
  return wrong
end

T["helptags build without errors"] = function()
  MiniTest.expect.no_error(help_tags)
end

T["every config.schema key has a help tag"] = function()
  local tags = help_tags()
  local keys = vim.tbl_keys(require("duet.config").schema)
  table.sort(keys)
  for _, key in ipairs(keys) do
    local tag = h.config_tag(key)
    eq({ key, tag, tags[tag] == true }, { key, tag, true })
  end
end

T["every built-in subcommand has a help tag"] = function()
  -- A fresh copy of the module holds only the built-in subcommands, not ones other tests
  -- registered in this process.
  local names = dofile("lua/duet/commands.lua").names()
  MiniTest.expect.no_equality(#names, 0)
  local tags = help_tags()
  for _, name in ipairs(names) do
    local tag = ":Duet-" .. name
    eq({ tag, tags[tag] == true }, { tag, true })
  end
end

T["Defaults block equals config.defaults"] = function()
  local value, err = doc_defaults(vim.fn.readfile("doc/duet.txt"))
  eq(err, nil)
  eq(value, require("duet.config").defaults)
end

T["module map: a path exists if and only if it is not marked planned"] = function()
  local files = agents_files()
  eq(vim.tbl_contains(files, "AGENTS.md"), true)
  eq(vim.tbl_contains(files, "bridge/AGENTS.md"), true)
  eq(vim.tbl_contains(files, "lua/duet/agents/AGENTS.md"), true)
  eq(vim.tbl_contains(files, "lua/duet/review/AGENTS.md"), true)
  eq(vim.tbl_contains(files, "tests/AGENTS.md"), true)
  local wrong = {}
  for _, path in ipairs(files) do
    local dir = vim.fs.dirname(path)
    local lines = vim.fn.readfile(path)
    local gaps, checked = module_map_gaps(lines, dir == "." and "" or dir .. "/")
    -- A file need not have a map, but one with the heading maps something.
    if checked == 0 and (path == "AGENTS.md" or vim.tbl_contains(lines, "## Module map")) then
      gaps = { path .. ": a `## Module map` with no paths" }
    end
    vim.list_extend(wrong, gaps)
  end
  eq(wrong, {})
end

T["module map: the gaps of a map"] = MiniTest.new_set({
  parametrize = {
    {
      "root: a top-level directory is the base of the lines below it",
      { "## Module map", "", "```", "lua/duet/", "  a.lua   -- here", "  b.lua   -- gone", "c.lua", "```" },
      "",
      { "lua/duet/", "lua/duet/a.lua", "c.lua" },
      { wrong = { "lua/duet/b.lua: missing" }, checked = 4 },
    },
    {
      "nested: paths relative to its directory",
      { "## Module map", "```", "a.lua   -- here", "b.lua   -- gone", "sub/", "  c.lua", "```" },
      "bridge/",
      { "bridge/a.lua", "bridge/sub/", "bridge/sub/c.lua" },
      { wrong = { "bridge/b.lua: missing" }, checked = 4 },
    },
    {
      "a planned path that exists, and one that does not",
      { "## Module map", "```", "a.lua   -- planned (M9, #1)", "b.lua   -- planned (M9, #2)", "```" },
      "bridge/",
      { "bridge/a.lua" },
      { wrong = { "bridge/a.lua: exists but marked planned" }, checked = 2 },
    },
    {
      "no module map",
      { "# x", "", "```", "a.lua", "```" },
      "bridge/",
      {},
      { wrong = {}, checked = 0 },
    },
    {
      "a fence after the next heading is not the map",
      { "## Module map", "No map yet.", "", "## Rules", "```", "a.lua", "```" },
      "bridge/",
      {},
      { wrong = {}, checked = 0 },
    },
  },
})

---@param lines string[]
---@param dir string
---@param present string[] the paths that exist
---@param want { wrong: string[], checked: integer }
T["module map: the gaps of a map"]["%s"] = function(_, lines, dir, present, want)
  local wrong, checked = module_map_gaps(lines, dir, function(path)
    return vim.tbl_contains(present, path)
  end)
  eq({ wrong = wrong, checked = checked }, want)
end

T["AGENTS.md files keep to their size budgets"] = function()
  local over = {}
  for _, path in ipairs(agents_files()) do
    over[#over + 1] = agents_budget(path, vim.fn.getfsize(path))
  end
  eq(over, {})
end

T["AGENTS.md budget"] = MiniTest.new_set({
  parametrize = {
    { "the root at its budget", "AGENTS.md", 16384, nil },
    {
      "the root over it, named with its size",
      "AGENTS.md",
      16385,
      "AGENTS.md: 16385 bytes, over the 16384-byte budget of the root AGENTS.md",
    },
    { "a nested file at the budget", "bridge/AGENTS.md", 12288, nil },
    {
      "a nested file over it, named with its size",
      "bridge/AGENTS.md",
      12289,
      "bridge/AGENTS.md: 12289 bytes, over the 12288-byte budget of a nested AGENTS.md",
    },
  },
})

---@param path string
---@param size integer
---@param want string|nil
T["AGENTS.md budget"]["%s"] = function(_, path, size, want)
  eq(agents_budget(path, size), want)
end

-- The user-facing name is explain: the manual and the README never say walkthrough.
T["the manual and the README never say walkthrough"] = function()
  for _, path in ipairs({ "doc/duet.txt", "README.md" }) do
    for n, line in ipairs(vim.fn.readfile(path)) do
      eq({ path, n, line:lower():find("walkthrough", 1, true) }, { path, n, nil })
    end
  end
end

T["every explanation highlight group has its help tag"] = function()
  local tags = help_tags()
  for _, group in ipairs({
    "DuetExplainRangeLine",
    "DuetExplainRangeNr",
    "DuetExplainGroup",
    "DuetExplainFocus",
    "DuetExplainSkim",
    "DuetExplainContext",
    "DuetExplainStep",
    "DuetExplainStepCurrent",
    "DuetExplainNote",
    "DuetExplainSummary",
  }) do
    eq({ group, tags["hl-" .. group] == true }, { group, true })
  end
end

T["other help tags exist"] = function()
  local tags = help_tags()
  -- Sections and Lua API entries, which no schema or registry lists.
  for _, tag in ipairs({
    "duet",
    ":Duet",
    "duet-config",
    "duet-health",
    "duet.setup()",
    "duet-agents",
    "duet.agents.get()",
    "duet-launch",
    "duet-tools",
    "duet-tools-show",
    "duet.show()",
    "duet.launch.register_system_prompt()",
    "duet-terminal",
    "duet.terminal.current()",
    "duet-send",
    "duet.send()",
    "duet.terminal.ensure()",
    "duet.terminal.target()",
    "duet.terminal.session_of()",
    "duet.terminal.layout_of()",
    "duet-context",
    "duet-context-providers",
    "duet-context-ctx",
    "duet.ask()",
    "duet.render()",
    "duet.context.register()",
    "duet-links",
    "duet-links-mouse",
    "duet.links.at()",
    "duet.links.parse()",
    "duet.links.resolve()",
    "duet.links.open()",
    "hl-DuetLink",
    "duet-watch",
    "duet-broker",
    "duet-broker-request",
    "duet.broker.register_tool()",
    "duet.broker.list_tools()",
    "duet.broker.register_prompt()",
    "duet.broker.get_prompt()",
    "duet.broker.submit()",
    "duet.broker.poll()",
    "duet.broker.cancel()",
    "duet.broker.cancel_channel()",
    "duet-getting-started",
    "duet-recipes",
    "duet-requirements",
    "duet-installation",
    "duet-lazyvim",
    "duet-keymaps",
    "duet-annotation-format",
    "duet-troubleshooting",
    "duet-plan",
    "duet-review-annotations",
  }) do
    eq({ tag, tags[tag] == true }, { tag, true })
  end
end

T["CONTENTS lists every chapter"] = function()
  local contents, headings = chapters(vim.fn.readfile("doc/duet.txt"))
  MiniTest.expect.no_equality(#headings, 0)
  -- The heading's first tag is the chapter's (the introduction's is `duet`, then its own).
  for _, heading in ipairs(headings) do
    if heading[3] == "duet" then
      heading[3] = "duet-introduction"
    end
  end
  eq(contents, headings)
  for i, chapter in ipairs(headings) do
    eq(chapter[1], i)
  end
end

T["every built-in MCP tool has a help tag"] = function()
  local tools = dofile("lua/duet/broker/builtin.lua").tools
  MiniTest.expect.no_equality(#tools, 0)
  local tags = help_tags()
  for _, tool in ipairs(tools) do
    local tag = "duet-tools-" .. tool.name
    eq({ tag, tags[tag] == true }, { tag, true })
  end
end

T["every help reference in lua/, bridge/ and plugin/ names a help tag"] = function()
  local tags = help_tags()
  local missing, seen = {}, 0
  for _, file in ipairs(vim.fn.globpath("lua,bridge,plugin", "**/*.lua", false, true)) do
    for n, line in ipairs(vim.fn.readfile(file)) do
      -- A |duet-…|, |:Duet-…| or |<Plug>(duet-…)| reference; a LuaLS union (`a|b|nil`) is none.
      for ref in line:gmatch("|([^|%s]+)|") do
        if ref:match("^duet%-") or ref:match("^:Duet") or ref:match("^<Plug>%(duet%-") then
          seen = seen + 1
          if not tags[ref] then
            missing[#missing + 1] = ("%s:%d: |%s|"):format(file, n, ref)
          end
        end
      end
    end
  end
  MiniTest.expect.no_equality(seen, 0)
  eq(missing, {})
end

T["the lazy.nvim specs are valid and their keys run built-in subcommands"] = function()
  local lines = vim.fn.readfile("doc/duet.txt")
  local names = dofile("lua/duet/commands.lua").names()
  local install = lua_value(assert(doc_lua_block(lines, "duet-installation")), "duet-installation")
  local lazyvim = lua_value(assert(doc_lua_block(lines, "duet-lazyvim")), "duet-lazyvim")
  local readme_code = assert(readme_lua_block("## Install"))
  local readme = lua_value(readme_code, "README Install")

  eq(install[1], "ksysoev/duet.nvim")
  MiniTest.expect.no_equality(#install.keys, 0)
  eq(key_problems(install, names), {})
  -- The README shows a minimal spec: the manual's but for keys, of which it has a few, each as the
  -- manual has it.
  eq(key_problems(readme, names), {})
  eq({ readme[1], readme.cmd, readme.opts }, { install[1], install.cmd, install.opts })
  MiniTest.expect.no_equality(#readme.keys, 0)
  for _, key in ipairs(readme.keys) do
    local found = vim.tbl_contains(install.keys, function(k)
      return vim.deep_equal(k, key)
    end, { predicate = true })
    eq({ key, found }, { key, true })
  end
  -- LazyVim: the same spec, and a which-key group for its prefix.
  eq(lazyvim[1], install)
  eq(lazyvim[2][1], "folke/which-key.nvim")
  eq(lazyvim[2].opts.spec[1][1], "<leader>a")
end

T["the duet-plug table lists each mapping with the modes and command plugin/duet.lua gives it"] = function()
  local rows = {} ---@type string[]
  local want = {} ---@type string[]
  for _, line in ipairs(vim.fn.readfile("doc/duet.txt")) do
    local modes, plug, cmd = line:match("^  ([nxt][nxt ]*)%s%s+%*(<Plug>%(duet%-[%w-]+%))%*%s+`:(Duet[^`]*)`")
    if plug then
      rows[#rows + 1] = ("%s %s %s"):format(plug, (modes:gsub("%s+$", "")), cmd)
      -- Each mode it is defined in, with the command it runs there.
      local defined = {} ---@type string[]
      local cmds = {} ---@type string[]
      for _, mode in ipairs({ "n", "x", "o", "i", "c", "t" }) do
        local found = plug_rhs(plug, mode)
        if found then
          defined[#defined + 1] = mode
          cmds[#cmds + 1] = found:match("^<Cmd>(.*)<CR>$") or found
        end
      end
      cmds = vim.fn.uniq(cmds) --[[@as string[] ]]
      want[#want + 1] = ("%s %s %s"):format(plug, table.concat(defined, " "), table.concat(cmds, " | "))
    end
  end
  MiniTest.expect.no_equality(#rows, 0)
  eq(rows, want)
  -- Toggle and close are Terminal-mode ones too (#470).
  eq(vim.tbl_contains(rows, "<Plug>(duet-toggle) n t Duet toggle"), true)
  eq(vim.tbl_contains(rows, "<Plug>(duet-close) n t Duet close"), true)
end

---The lines of the chapter whose heading holds `*tag*`, up to the next `====` rule.
---@param lines string[]
---@param tag string
---@return string[]
local function chapter(lines, tag)
  local out = {}
  for i, line in ipairs(lines) do
    if #out > 0 and line:match("^=+$") then
      break
    end
    if #out > 0 or (lines[i - 1] and lines[i - 1]:match("^=+$") and line:find("*" .. tag .. "*", 1, true)) then
      out[#out + 1] = line
    end
  end
  return out
end

---The tags of Neovim's own help ($VIMRUNTIME/doc/tags).
---@return table<string, boolean>
local function nvim_tags()
  local tags = {}
  for _, line in ipairs(vim.fn.readfile(vim.env.VIMRUNTIME .. "/doc/tags")) do
    tags[line:match("^([^\t]+)")] = true
  end
  return tags
end

---The text of the entry whose tag line holds `*tag*`, up to the next line of a tag alone, its
---whitespace collapsed.
---@param lines string[]
---@param tag string
---@return string
local function entry(lines, tag)
  local out = {}
  for _, line in ipairs(lines) do
    if #out > 0 and line:match("^%s+%*duet%-[%w%-]+%*%s*$") then
      break
    end
    if #out > 0 or line:find("*" .. tag .. "*", 1, true) then
      out[#out + 1] = line
    end
  end
  return (table.concat(out, " "):gsub("%s+", " "))
end

-- #580: the entries of the explain tool and of the explain protocol give
-- the diagram guidance (Mermaid, flowchart or sequence, small) and link to the diagrams chapter;
-- #747: a page before or after any step to explain a concept, a diagram for any concept on it;
-- #783: any markdown on a page, the subset in a note on code, a page anywhere in the tour.
T["the explain tool and protocols describe the diagram guidance"] = MiniTest.new_set({
  parametrize = { { "duet-tools-explain" }, { "duet-prompts-explain" } },
})

T["the explain tool and protocols describe the diagram guidance"]["%s"] = function(tag)
  local text = entry(vim.fn.readfile("doc/duet.txt"), tag)
  for _, needle in ipairs({
    "|duet-diagrams|",
    "`flowchart`",
    "`sequenceDiagram`",
    "small",
    "|duet-explain-pages|",
    "before or after any step, the first and the last included",
    "what they did together",
    "where the reader needs it rather than in the",
    "only for a concept the notes cannot carry in 1 to 3 sentences (a protocol, a lifecycle, a data flow, an "
      .. "invariant across files)",
    "never in a note on code",
    "on a page",
    -- #783: any markdown on a page, the subset elsewhere, a page anywhere in the tour.
    "any markdown",
    "block quotes",
    "no headings or tables",
    "each span on one line",
    "anywhere in the tour",
    "at the start or the end of a group",
    "between groups",
  }) do
    eq({ tag, needle, text:find(needle, 1, true) ~= nil }, { tag, needle, true })
  end
  for _, needle in ipairs({ "no tables", "sparingly in the", "short heading", "next to the step that needs it" }) do
    eq({ tag, needle, text:find(needle, 1, true) }, { tag, needle, nil })
  end
  eq({ tag, text:lower():find("mermaid", 1, true) ~= nil }, { tag, true })
  eq({ tag, text:find("inside a fenced block", 1, true) }, { tag, nil })
  eq({ tag, text:find("control or data flow changes", 1, true) }, { tag, nil })
end

T["getting started shows only commands, mappings and tags that exist"] = function()
  local lines = vim.fn.readfile("doc/duet.txt")
  local text = chapter(lines, "duet-getting-started")
  MiniTest.expect.no_equality(#text, 0)
  local names = dofile("lua/duet/commands.lua").names()
  local tags, nvim = help_tags(), nvim_tags()
  local wrong, subs, plugs, links = {}, {}, {}, {}
  for _, line in ipairs(text) do
    -- `:Duet send`, `:Duet! send`, `<Cmd>Duet send`: the word after `Duet` is a subcommand.
    for sub in line:gmatch("[:>]Duet!?%s+([%w-]+)") do
      subs[#subs + 1] = sub
      if not vim.tbl_contains(names, sub) then
        wrong[#wrong + 1] = "no subcommand :Duet " .. sub
      end
    end
    for plug in line:gmatch("<Plug>%(duet%-[%w-]+%)") do
      plugs[#plugs + 1] = plug
      if not tags[plug] then
        wrong[#wrong + 1] = "no mapping " .. plug
      end
    end
    for link in line:gmatch("|([^|%s]+)|") do
      links[#links + 1] = link
      if not tags[link] and not nvim[link] then
        wrong[#wrong + 1] = "no tag |" .. link .. "|"
      end
    end
  end
  eq(wrong, {})
  -- The steps the chapter walks through, each with its command and its chapter.
  for _, sub in ipairs({ "send", "ask", "review", "explain", "history" }) do
    eq({ sub, vim.tbl_contains(subs, sub) }, { sub, true })
  end
  for _, tag in ipairs({ "duet-plug", "duet-health", "duet-context", "duet-tools", "duet-review", "duet-plan" }) do
    eq({ tag, vim.tbl_contains(links, tag) }, { tag, true })
  end
  MiniTest.expect.no_equality(#plugs, 0)
  local body = table.concat(text, "\n")
  eq(body:find("*duet-recipes*", 1, true) ~= nil, true)

  -- The keys it names are the defaults.
  local defaults = require("duet.config").defaults
  local explain = defaults.review.explain
  for _, key in ipairs({ explain.next_step, explain.prev_step }) do
    eq({ key, body:find("`" .. key .. "`", 1, true) ~= nil }, { key, true })
  end
  eq(defaults.terminal.keys["<C-q>"], "normal_mode")
  eq(defaults.terminal.keys.gf, "open_link")
  eq(body:find("<C-q> leaves", 1, true) ~= nil, true)
  eq(body:find("`gf`", 1, true) ~= nil, true)
end

T["getting started's lazy.nvim spec is valid, its keys those of the full spec"] = function()
  local lines = vim.fn.readfile("doc/duet.txt")
  local names = dofile("lua/duet/commands.lua").names()
  local spec = lua_value(assert(doc_lua_block(lines, "duet-getting-started")), "duet-getting-started")
  local install = lua_value(assert(doc_lua_block(lines, "duet-installation")), "duet-installation")
  eq(spec[1], "ksysoev/duet.nvim")
  eq(spec.cmd, install.cmd)
  MiniTest.expect.no_equality(#spec.keys, 0)
  eq(key_problems(spec, names), {})
  for _, key in ipairs(spec.keys) do
    local found = vim.iter(install.keys):any(function(k)
      return vim.deep_equal(k, key)
    end)
    eq({ key[2], found }, { key[2], true })
  end
end

return T
