-- Generate selene's standard library for Neovim (nvim.yml) from the running Neovim.
--
--   nvim --clean -l scripts/selene_std.lua <out.yml>     (or: mise run std)
--
-- The std describes the `vim` table: vim.api from the API metadata (each parameter required),
-- vim.fn from the builtin function list (any arguments), and the Lua modules (vim.fs, vim.uv,
-- vim.lsp, …) from the runtime itself, each function with its parameters (all optional; a C
-- function takes any). Option and variable tables (vim.o, vim.g, vim.env, …) stay open. Names
-- that start with `_` are private and left out. vim.yml, kept by hand, adds what this misses.
--
-- The output depends only on the Neovim version, so it refuses another version than PIN: the
-- one CI's lint job runs the type check with (.github/workflows/ci.yml). Bump both together,
-- then run `mise run std` (CONTRIBUTING.md, Tooling internals).

local PIN = "0.12.6"

-- Tables whose fields are options, variables or the environment: any field, any use.
-- (vim.uv's functions are taken from this platform: one that only another has goes in vim.yml.)
local OPEN = {
  "vim.b",
  "vim.bo",
  "vim.env",
  "vim.g",
  "vim.go",
  "vim.o",
  "vim.opt",
  "vim.opt_global",
  "vim.opt_local",
  "vim.t",
  "vim.v",
  "vim.w",
  "vim.wo",
  -- libuv's constants differ by platform (SIGPWR on Linux only): any, so the output does not.
  "vim.loop.constants",
  "vim.uv.constants",
}

-- How deep the walk goes below `vim` (vim.lsp.protocol.Methods is 3).
local MAX_DEPTH = 6

-- An error ends `nvim -l` with exit code 1 and the message on stderr.
local function fail(msg)
  error("selene_std: " .. msg, 0)
end

-- `nvim -l` gives the script's arguments in `arg`.
local out_path = arg and arg[1]
if not out_path or out_path == "" then
  fail("usage: nvim --clean -l scripts/selene_std.lua <out.yml>")
end

local version = tostring(vim.version())
if version ~= PIN then
  fail(("Neovim %s is not the pinned %s: run it with a v%s nvim (DUET_NVIM_BIN)"):format(version, PIN, PIN))
end

---@type table<string, string[]>  path -> its YAML lines (without the key)
local globals = {}

local function is_name(key)
  return type(key) == "string" and key:match("^[%a][%w_]*$") ~= nil
end

local function any_args()
  return { "args:", '  - type: "..."', "    required: false" }
end

--- Arguments of a Lua function: its parameters, all optional, then `...` if it has one.
local function lua_args(fn)
  local info = debug.getinfo(fn, "Su")
  if info.what == "C" then
    return any_args()
  end
  local lines = { "args:" }
  for _ = 1, info.nparams do
    vim.list_extend(lines, { "  - type: any", "    required: false" })
  end
  if info.isvararg then
    vim.list_extend(lines, { '  - type: "..."', "    required: false" })
  end
  if #lines == 1 then
    return { "args: []" }
  end
  return lines
end

local function set(path, lines)
  globals[path] = lines
end

-- vim.api: every function, each parameter required (a Lua call needs them all).
local api_params = {}
local api_deprecated = {}
for _, f in ipairs(vim.fn.api_info().functions) do
  api_params[f.name] = #f.parameters
  api_deprecated[f.name] = f.deprecated_since
end
for name, fn in pairs(vim.api) do
  if is_name(name) and type(fn) == "function" then
    local n = api_params[name]
    local lines
    if not n then
      lines = any_args()
    elseif n == 0 then
      lines = { "args: []" }
    else
      lines = { "args:" }
      for _ = 1, n do
        table.insert(lines, "  - type: any")
      end
    end
    if api_deprecated[name] then
      vim.list_extend(lines, {
        "deprecated:",
        ('  message: "deprecated since API level %d: see :help deprecated"'):format(api_deprecated[name]),
      })
    end
    set("vim.api." .. name, lines)
  end
end

-- vim.fn: the builtin functions (the API's nvim_* too), any arguments: neither the annotations
-- (_meta/vimfn.gen.lua, which also leaves out luaeval) nor anything else gives their arities.
-- A builtin's name starts with a lowercase letter; a user's or a script's does not.
for _, item in ipairs(vim.fn.getcompletion("", "function")) do
  local name = item:match("^([a-z][%w_]*)%(%)?$")
  if name then
    set("vim.fn." .. name, any_args())
  end
end
local runtime = vim.env.VIMRUNTIME

for _, path in ipairs(OPEN) do
  set(path, { "any: true" })
end

-- Load the lazy modules: index each field that names a module of the runtime (vim.lsp.buf,
-- vim.treesitter.query, …), so a namespace's __index loads it, as code that uses it would.
local function load_lazy()
  local files = vim.fs.find(function(name)
    return name:match("%.lua$") ~= nil
  end, { path = runtime .. "/lua/vim", type = "file", limit = math.huge })
  table.sort(files)
  for _, file in ipairs(files) do
    -- "vim/lsp/buf.lua" -> { "lsp", "buf" }
    local rel = file:sub(#runtime + #"/lua/vim/" + 1):gsub("%.lua$", ""):gsub("/?init$", "")
    local t = vim
    for segment in rel:gmatch("[^/]+") do
      if not is_name(segment) or segment:sub(1, 1) == "_" or type(t) ~= "table" then
        break
      end
      local ok, value = pcall(function()
        return t[segment]
      end)
      if not ok or value == nil then
        break
      end
      t = value
    end
  end
  -- The functions `vim` takes from other modules on first use (_core/editor.lua: vim._extra;
  -- _init_packages.lua: every vim.uri_* function).
  for key in pairs(rawget(vim, "_extra") or {}) do
    local _ = vim[key]
  end
  for key in pairs(require("vim.uri")) do
    if type(key) == "string" and key:match("^uri_") then
      local _ = vim[key]
    end
  end
end
load_lazy()

local skip = { ["vim.api"] = true, ["vim.fn"] = true }
for _, path in ipairs(OPEN) do
  skip[path] = true
end

local function callable(t)
  local mt = getmetatable(t)
  return type(mt) == "table" and mt.__call ~= nil
end

--- Walk a table's fields into globals. `seen` holds the tables on the path, against cycles.
local function walk(path, t, depth, seen)
  local keys = {}
  for key in pairs(t) do
    -- vim.api, vim.fn and the open tables are set above.
    if is_name(key) and key:sub(1, 1) ~= "_" and not skip[path .. "." .. key] then
      table.insert(keys, key)
    end
  end
  if #keys == 0 then
    set(path, { "property: new-fields" })
    return
  end
  for _, key in ipairs(keys) do
    local child = path .. "." .. key
    local value = rawget(t, key)
    if type(value) == "function" then
      set(child, lua_args(value))
    elseif type(value) == "table" then
      if callable(value) or seen[value] or depth >= MAX_DEPTH then
        set(child, { "any: true" })
      else
        seen[value] = true
        walk(child, value, depth + 1, seen)
        seen[value] = nil
      end
    else
      set(child, { "property: read-only" })
    end
  end
end
walk("vim", vim, 1, { [vim] = true })

local paths = vim.tbl_keys(globals)
table.sort(paths)
local lines = {
  ("# selene std for Neovim %s, generated by scripts/selene_std.lua (mise run std): do not edit."):format(version),
  "# Hand-kept additions go in vim.yml.",
  "---",
  "base: lua51",
  "name: nvim",
  "globals:",
}
for _, path in ipairs(paths) do
  table.insert(lines, "  " .. path .. ":")
  for _, line in ipairs(globals[path]) do
    table.insert(lines, "    " .. line)
  end
end

local file = assert(io.open(out_path, "w"))
file:write(table.concat(lines, "\n"), "\n")
file:close()
