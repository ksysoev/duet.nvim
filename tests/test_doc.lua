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

---Help tag of a `config.schema` key: `*` segments dropped (they are documented at the map
---they belong to), the rest joined with `-`.
---@param key string e.g. "agents.*.cmd"
---@return string e.g. "duet-config-agents-cmd"
local function config_tag(key)
  local parts = vim.tbl_filter(function(part)
    return part ~= "*"
  end, vim.split(key, ".", { plain = true }))
  return "duet-config-" .. table.concat(parts, "-")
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

---Paths in the AGENTS.md module map that do not exist and are not marked planned, or that
---are marked planned but exist. Top-level lines (no indent) name a path from the repo root;
---a top-level directory (`lua/duet/`, `bridge/`, `tests/`) is the base of the indented lines
---below it.
---@return string[] wrong each path, with "missing" or "exists but marked planned"
---@return integer checked number of paths checked
local function module_map_gaps()
  local lines = vim.fn.readfile("AGENTS.md")
  local i = 1
  while lines[i] and lines[i] ~= "## Module map" do
    i = i + 1
  end
  while lines[i] and lines[i] ~= "```" do
    i = i + 1
  end
  local wrong, checked = {}, 0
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
      local full = (indent == "" and "" or base) .. path
      if indent == "" and path:sub(-1) == "/" then
        base = path
      end
      checked = checked + 1
      local exists = #vim.fn.glob(full, false, true) > 0
      if planned and exists then
        wrong[#wrong + 1] = full .. ": exists but marked planned"
      elseif not planned and not exists then
        wrong[#wrong + 1] = full .. ": missing"
      end
    end
  end
  return wrong, checked
end

T["helptags build without errors"] = function()
  MiniTest.expect.no_error(help_tags)
end

T["every config.schema key has a help tag"] = function()
  local tags = help_tags()
  local keys = vim.tbl_keys(require("duet.config").schema)
  table.sort(keys)
  for _, key in ipairs(keys) do
    local tag = config_tag(key)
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
  local wrong, checked = module_map_gaps()
  MiniTest.expect.no_equality(checked, 0)
  eq(wrong, {})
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
  }) do
    eq({ tag, tags[tag] == true }, { tag, true })
  end
end

return T
