---@brief Run an agent's CLI once for `:checkhealth duet` and say why it gave nothing. A probe is
--- bound to one agent: its `cmd` (never its `args`) and the environment a session's agent gets
--- (the editor's, without `unset`, plus the agent's `env`), built once and passed with
--- `clear_env`. Each run waits at most `timeout_ms`, in the health check only.
---
--- Nothing throws for what the CLI does. A run gives `out` (stdout, on exit 0) or `failure` (one
--- line):
--- - it could not run: `<label> failed: <err>`, `result` the error;
--- - no answer: `<label> did not answer in time`, `result` a code 124, signal 9 result. That is
---   `wait()` giving nil or code 124 with signal 9 (Neovim 0.11, 0.12), or the wait lasting the
---   whole bound, whatever it gave: from 0.13 `vim.system` stops a CLI with SIGTERM (124, signal
---   15), and gives a wrapper that exited, whose child keeps stdout open, its own exit (code 0, the
---   output so far);
--- - a non-zero exit before the bound, a real 124 included: `<label> exited with N[: stderr]`,
---   `result` as given.
--- Version parsing, sign-in rules and what follows a failure belong to the adapter.

local util = require("duet.util")

local M = {}

local DEFAULT_TIMEOUT_MS = 3000

---@class duet.agents.ProbeOpts
---@field unset? string[] editor variables the CLI must not inherit (the agent's own `env` wins); default none
---@field timeout_ms? integer the bound of each run; default 3000

---@class duet.agents.ProbeResult
---@field label string the command as shown to the user (util.shell_join of cmd + words)
---@field out? string stdout as printed ("" if none); set only on exit 0
---@field failure? string one line saying why there is no `out`; set only when `out` is nil
---@field result vim.SystemCompleted|string what an adapter's auth_report() takes; never nil

---@class duet.agents.Probe
---@field env table<string, string> the environment of every run; read it, don't change it
---@field package cmd string[]
---@field package timeout_ms integer
local Probe = {}
Probe.__index = Probe

---A probe of `agent`'s CLI.
---@param agent duet.Agent its `cmd` and `env` are read, never changed
---@param opts? duet.agents.ProbeOpts
---@return duet.agents.Probe
function M.new(agent, opts)
  opts = opts or {}
  local env = vim.fn.environ()
  for _, name in ipairs(opts.unset or {}) do
    env[name] = nil
  end
  env = vim.tbl_extend("force", env, agent.env or {})
  return setmetatable({
    env = env,
    cmd = vim.deepcopy(agent.cmd),
    timeout_ms = opts.timeout_ms or DEFAULT_TIMEOUT_MS,
  }, Probe)
end

---The result of a run that did not answer in time.
---@return vim.SystemCompleted
local function no_answer()
  return { code = 124, signal = 9, stdout = "", stderr = "" }
end

---Run `argv` and classify what it gave.
---@param self duet.agents.Probe
---@param words string[]
---@param cwd? string
---@return duet.agents.ProbeResult
---@return string|nil warning the whole failure, for a health warning (nil when `out` is set)
local function run(self, words, cwd)
  local argv = vim.list_extend(vim.deepcopy(self.cmd), words)
  local label = util.shell_join(argv)
  local opts = { text = true, env = self.env, clear_env = true, cwd = cwd }
  local ms = self.timeout_ms
  local started = 0
  local ok, result = pcall(function()
    local process = vim.system(argv, opts)
    -- From here, as wait() counts: a slow spawn is not the CLI taking its time.
    started = vim.uv.hrtime()
    return process:wait(ms) -- convention-ok: sync-wait: a health check, bounded by timeout_ms
  end)
  local timed_out = (vim.uv.hrtime() - started) / 1e6 >= ms
  if not ok then
    local err = tostring(result)
    local warning = ("%s failed: %s"):format(label, err)
    return {
      label = label,
      failure = ("%s failed: %s"):format(label, util.first_line(err) or err),
      result = err,
    },
      warning
  end
  if result == nil or (result.code == 124 and result.signal == 9) or timed_out then
    local line = label .. " did not answer in time"
    return { label = label, failure = line, result = no_answer() }, line
  end
  if result.code ~= 0 then
    local stderr = vim.trim(result.stderr or "")
    local first = util.first_line(stderr)
    local head = ("%s exited with %d"):format(label, result.code)
    return {
      label = label,
      failure = head .. (first and (": " .. first) or ""),
      result = result,
    },
      head .. (stderr ~= "" and (": " .. stderr) or "")
  end
  return { label = label, out = result.stdout or "", result = result }, nil
end

---Run `cmd` plus `words` once and wait for it. Reports nothing.
---@param words string[]
---@param cwd? string the directory it runs in (the editor's when nil)
---@return duet.agents.ProbeResult
function Probe:run(words, cwd)
  local result = run(self, words, cwd)
  return result
end

---Run `cmd` plus `--version`; a failure is also reported as one vim.health warning, with the
---whole error or the trimmed stderr.
---@return duet.agents.ProbeResult
function Probe:version()
  local result, warning = run(self, { "--version" })
  if warning then
    vim.health.warn(warning)
  end
  return result
end

return M
