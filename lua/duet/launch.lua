---@brief Launch planning: what the core gives an adapter and what it does with the answer.
--- Builds the duet.LaunchSpec (optional parts only when the adapter's capabilities allow
--- them), asks the adapter for its duet.LaunchPlan, checks it, writes its files (mode 0600)
--- into a new run dir (mode 0700) and adds `$NVIM` to its env. The terminal spawns the plan.
--- See |duet-agents|.

local M = {}

-- Optional spec fields and the capability each needs.
local SPEC_GATES = {
  mcp = "mcp",
  tool_timeout_ms = "mcp",
  system_prompt = "system_prompt",
}

-- Hooks under `spec.hooks` and the capability each needs.
local HOOK_GATES = {
  plan_review = "plan_hook",
}

---Directory that holds every session's run dir.
---@return string
function M.run_root()
  return vim.fs.joinpath(vim.fn.stdpath("run") --[[@as string]], "duet")
end

---The parent's RPC address, starting a server if Neovim has none (e.g. `--headless`).
---@return string
function M.servername()
  if vim.v.servername == "" then
    vim.fn.serverstart()
  end
  return vim.v.servername
end

---Whether `path` is strictly inside `dir`.
---@param path string
---@param dir string
---@return boolean
local function is_inside(path, dir)
  local rel, inside = require("duet.util").relpath(path, dir)
  return inside and rel ~= "."
end

---Create `dir` and its parents with mode 0700.
---@param dir string
---@return boolean|nil ok
---@return string|nil err why not (mkdir() throws E739 rather than returning 0)
local function mkdir(dir)
  local ok, result = pcall(vim.fn.mkdir, dir, "p", 448)
  if not ok then
    return nil, (tostring(result):gsub("^Vim:", ""))
  end
  if result == 0 then
    return nil, "mkdir failed"
  end
  return true
end

---@class duet.LaunchOpts
---@field cwd string working directory of the agent
---@field session_id string duet session id, also the name of its run dir
---@field run_root? string directory for the run dir (default: run_root())
---@field mcp? { name: string, command: string[], env: table<string, string> }
---@field hooks? { plan_review?: duet.HookSpec }
---@field system_prompt? string
---@field tool_timeout_ms? integer

---Build the launch spec for `agent`. Pure. Optional parts in `opts` are kept only when the
---adapter's capabilities allow them: `mcp` and `tool_timeout_ms` need `mcp`,
---`hooks.plan_review` needs `plan_hook`, `system_prompt` needs `system_prompt`.
---@param agent duet.Agent
---@param opts duet.LaunchOpts
---@return duet.LaunchSpec
function M.spec(agent, opts)
  local caps = agent.capabilities or {}
  ---@type duet.LaunchSpec
  local spec = {
    cwd = opts.cwd,
    session_id = opts.session_id,
    run_dir = vim.fs.joinpath(opts.run_root or M.run_root(), opts.session_id),
  }
  for field, cap in pairs(SPEC_GATES) do
    if opts[field] ~= nil and caps[cap] then
      spec[field] = opts[field]
    end
  end
  local hooks = {}
  for name, cap in pairs(HOOK_GATES) do
    if opts.hooks and opts.hooks[name] ~= nil and caps[cap] then
      hooks[name] = opts.hooks[name]
    end
  end
  if next(hooks) then
    spec.hooks = hooks
  end
  return spec
end

---Check an adapter's launch plan. Pure. Every file must be strictly inside `run_dir`.
---@param plan any what the adapter's `launch` returned
---@param run_dir string
---@return duet.LaunchPlan|nil plan a new plan, with `env` and `files` defaulting to `{}`
---@return string|nil err
function M.check(plan, run_dir)
  if type(plan) ~= "table" then
    return nil, "launch: adapter returned no launch plan"
  end
  if type(plan.argv) ~= "table" or #plan.argv == 0 then
    return nil, "launch: plan has an empty argv"
  end
  for _, word in ipairs(plan.argv) do
    if type(word) ~= "string" then
      return nil, "launch: plan argv must be strings"
    end
  end
  if plan.env ~= nil and type(plan.env) ~= "table" then
    return nil, "launch: plan env must be a table"
  end
  if plan.files ~= nil and type(plan.files) ~= "table" then
    return nil, "launch: plan files must be a list"
  end
  for _, file in ipairs(plan.files or {}) do
    if type(file) ~= "table" or type(file.path) ~= "string" or type(file.content) ~= "string" then
      return nil, "launch: plan has a malformed file entry"
    end
    if not is_inside(file.path, run_dir) then
      return nil, ("launch: file '%s' is outside the run dir %s"):format(file.path, run_dir)
    end
  end
  return {
    argv = vim.list_extend({}, plan.argv),
    env = vim.tbl_extend("force", {}, plan.env or {}),
    files = vim.list_extend({}, plan.files or {}),
  }
end

---Write `files` with mode 0600 into a new run dir (mode 0700). On failure, a run dir this
---call created is removed again.
---@param run_dir string
---@param files duet.LaunchFile[] checked by check()
---@return boolean|nil ok
---@return string|nil err
function M.write(run_dir, files)
  local existed = vim.uv.fs_stat(run_dir) ~= nil
  local made, mkdir_err = mkdir(run_dir)
  if not made then
    return nil, ("launch: cannot create run dir %s: %s"):format(run_dir, mkdir_err)
  end
  local function fail(msg)
    if not existed then
      vim.fn.delete(run_dir, "rf")
    end
    return nil, msg
  end
  for _, file in ipairs(files) do
    local dir_ok, dir_err = mkdir(vim.fs.dirname(file.path))
    if not dir_ok then
      return fail(("launch: cannot write %s: %s"):format(file.path, dir_err))
    end
    local fd, err = vim.uv.fs_open(file.path, "w", 384)
    if not fd then
      return fail(("launch: cannot write %s: %s"):format(file.path, err))
    end
    local _, write_err = vim.uv.fs_write(fd, file.content)
    vim.uv.fs_close(fd)
    if write_err then
      return fail(("launch: cannot write %s: %s"):format(file.path, write_err))
    end
  end
  return true
end

---Remove a run dir, but only one under run_root().
---@param run_dir string
function M.remove(run_dir)
  if is_inside(run_dir, M.run_root()) then
    vim.fn.delete(run_dir, "rf")
  end
end

---Ask `agent` for its plan for `spec`, check it and write its files into `spec.run_dir`.
---On failure nothing is left behind.
---@param agent duet.Agent
---@param spec duet.LaunchSpec
---@return duet.LaunchPlan|nil plan ready to spawn; its env has `$NVIM`, the parent's address
---@return string|nil err
function M.prepare(agent, spec)
  local ok, result = pcall(agent.launch, agent, spec)
  if not ok then
    return nil, ("launch: adapter error: %s"):format(result)
  end
  local plan, err = M.check(result, spec.run_dir)
  if not plan then
    return nil, err
  end
  -- Before the files are written, so a failure here leaves no run dir behind.
  local server_ok, server = pcall(M.servername)
  if not server_ok then
    return nil, ("launch: cannot start the RPC server: %s"):format((tostring(server):gsub("^Vim:", "")))
  end
  local written, write_err = M.write(spec.run_dir, plan.files)
  if not written then
    return nil, write_err
  end
  plan.env = vim.tbl_extend("force", plan.env, { NVIM = server })
  return plan
end

return M
