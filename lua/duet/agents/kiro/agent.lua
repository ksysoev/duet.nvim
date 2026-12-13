---@brief The user's Kiro agent, read from their files: which agent a duet session bases its own on,
--- and that agent's file. Checked against `kiro-cli` 3.10.2 and Kiro's docs
--- (https://kiro.dev/docs/custom-agents/configuration-reference/,
--- https://kiro.dev/docs/custom-agents/creating/, https://kiro.dev/docs/reference/settings/):
--- - Only the Kiro home is read, never a project's `.kiro/`: Kiro loads a folder's agents, hooks
---   and MCP servers only once the user trusts the folder (`kiro-cli chat --help`), and a copy in
---   duet's agent would skip that prompt. So a project's `.kiro/settings/cli.json` and
---   `.kiro/agents/` are not read, though Kiro prefers them in a trusted folder.
--- - The default agent is the setting `chat.defaultAgent` (a flat key) of the Kiro home's
---   `settings/cli.json` (`kiro-cli agent set-default`). The root-owned `KIRO_DEFAULT_SETTINGS`
---   layer is not read.
--- - An agent is a `.json` file (its `prompt` a field) or a `.md` file (YAML front matter with
---   the same fields, its body the prompt: duet.agents.kiro.front_matter) in the Kiro home's
---   `agents/`. Its name is its `name` field, else the file name without the extension.
--- - A `prompt` of `file://<path>` is that file's text, the path relative to the agent file's
---   directory (`../` allowed). Kiro refuses an agent with an absolute one (`file:///…`,
---   `file://~/…`: "Absolute file:// URIs are not allowed in agent prompts", 3.10.2): an error.
--- - Built-in agents have no file: `kiro_default` (also called `default`), `kiro_help`,
---   `kiro_planner`.
--- Reads small local files only, synchronously; errors are values, never thrown.

local front_matter = require("duet.agents.kiro.front_matter")

local M = {}

-- The names of Kiro's built-in default agent: a session bases its agent on it by default.
M.DEFAULT_NAMES = { kiro_default = true, default = true }
-- Kiro's other built-in agents: no file to base an agent on.
M.OTHER_BUILTINS = { kiro_help = true, kiro_planner = true }

-- The setting that names the default agent.
local DEFAULT_SETTING = "chat.defaultAgent"

---@class duet.kiro.UserAgent
---@field name string the agent's name
---@field path string its file
---@field agent table its fields, a Markdown agent's body as `prompt`, a `file://` prompt read

---The text of the file at `path`.
---@param path string
---@return string|nil text
---@return string|nil err why, without the path (the caller's message names it)
local function read_file(path)
  local file, err = io.open(path, "rb")
  if not file then
    err = tostring(err)
    if vim.startswith(err, path .. ": ") then
      err = err:sub(#path + 3)
    end
    return nil, err
  end
  local text = file:read("*a")
  file:close()
  if not text then
    return nil, "cannot read it"
  end
  return text
end

---The JSON object in `text`.
---@param text string
---@return table|nil value
---@return string|nil err
local function json_object(text)
  local ok, value = pcall(vim.json.decode, text)
  if not ok then
    return nil, "invalid JSON: " .. require("duet.util").error_message(value)
  elseif type(value) ~= "table" or not vim.startswith(vim.trim(text), "{") then
    return nil, "not a JSON object"
  end
  return value
end

---The name of the default agent the user set in their Kiro home's settings. A missing settings
---file gives none; one that cannot be read gives none and a warning.
---@param user_home string the user's Kiro home
---@return string|nil name
---@return string[] warnings
function M.default_name(user_home)
  local path = vim.fs.joinpath(user_home, "settings", "cli.json")
  if not vim.uv.fs_stat(path) then
    return nil, {}
  end
  local text, err = read_file(path)
  local settings
  if text then
    settings, err = json_object(text)
  end
  if not settings then
    return nil, { ("kiro: cannot read your Kiro settings %s: %s"):format(path, err) }
  end
  local name = settings[DEFAULT_SETTING]
  if type(name) == "string" and name ~= "" then
    return name, {}
  end
  return nil, {}
end

---Parse an agent file's text.
---@param text string
---@param ext "json"|"md"
---@return table|nil agent
---@return string|nil err
function M.parse(text, ext)
  if ext == "json" then
    return json_object(text)
  end
  local yaml, body, err = front_matter.split(text)
  if not body then
    return nil, err
  end
  local agent = {}
  if yaml then
    local fields, parse_err = front_matter.parse(yaml, 1)
    if not fields then
      return nil, "invalid front matter: " .. parse_err
    end
    agent = fields
  end
  local prompt = vim.trim(body)
  if prompt ~= "" then
    agent.prompt = prompt
  end
  return agent
end

---The agent files in `dir` (`*.json`, `*.md`; links followed), those named `<name>.*` first,
---each in name order.
---@param dir string
---@param name string
---@return { path: string, stem: string, ext: "json"|"md" }[]
local function agent_files(dir, name)
  local named, others = {}, {}
  local iter = vim.uv.fs_scandir(dir)
  while iter do
    local file = vim.uv.fs_scandir_next(iter)
    if not file then
      break
    end
    local stem, ext = file:match("^(.+)%.(json)$")
    if not stem then
      stem, ext = file:match("^(.+)%.(md)$")
    end
    local path = vim.fs.joinpath(dir, file)
    local stat = stem and vim.uv.fs_stat(path)
    if stat and stat.type == "file" then
      table.insert(stem == name and named or others, { path = path, stem = stem, ext = ext })
    end
  end
  local function by_path(a, b)
    return a.path < b.path
  end
  table.sort(named, by_path)
  table.sort(others, by_path)
  return vim.list_extend(named, others)
end

---Read the prompt file a `file://` prompt names.
---@param agent table
---@param path string the agent's file
---@return boolean|nil ok
---@return string|nil err
local function read_prompt(agent, path)
  local prompt = agent.prompt
  if type(prompt) ~= "string" or not vim.startswith(prompt, "file://") then
    return true
  end
  local file = prompt:sub(#"file://" + 1)
  if vim.startswith(file, "/") or vim.startswith(file, "~") then
    return nil, ("its prompt %s is an absolute file:// URI, which Kiro refuses in an agent"):format(prompt)
  end
  file = vim.fs.joinpath(vim.fs.dirname(path), file)
  local text, err = read_file(file)
  if not text then
    return nil, ("cannot read its prompt %s: %s"):format(file, err)
  end
  agent.prompt = text
  return true
end

---Find the agent `name` in `dirs`, in order, and
---read it. A file that cannot be read or parsed is skipped, unless it is named `<name>.*`: that
---is the user's agent, and an error.
---@param name string
---@param dirs string[]
---@return duet.kiro.UserAgent|nil agent nil when not found or on an error
---@return string|nil err why the agent cannot be read (nil: not found)
---@return string|nil path the file the error is about
function M.find(name, dirs)
  for _, dir in ipairs(dirs) do
    for _, file in ipairs(agent_files(dir, name)) do
      local text, err = read_file(file.path)
      local agent
      if text then
        agent, err = M.parse(text, file.ext)
      end
      local own = agent and type(agent.name) == "string" and agent.name ~= "" and agent.name or file.stem
      if agent and own == name then
        local ok, prompt_err = read_prompt(agent, file.path)
        if not ok then
          return nil, prompt_err, file.path
        end
        return { name = name, path = file.path, agent = agent }
      elseif not agent and file.stem == name then
        return nil, err, file.path
      end
    end
  end
  return nil
end

return M
