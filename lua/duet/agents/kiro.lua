---@brief Kiro CLI adapter.
--- Maps a duet.LaunchSpec to Kiro CLI's command line: `kiro-cli chat --v3 --agent duet-nvim`, with
--- `KIRO_HOME` a session home in the run dir that mirrors the user's Kiro home through symlinks,
--- so duet writes nothing to `~/.kiro` or a project's `.kiro/`.
--- From Kiro's docs (https://kiro.dev/docs/cli/v3/, https://kiro.dev/docs/configuration/,
--- https://kiro.dev/docs/custom-agents/configuration-reference/, https://kiro.dev/docs/mcp/configuration/)
--- and checked against `kiro-cli` 3.10.2:
--- - Why a session home: `--agent` takes only an agent's name, never a file (kirodotdev/Kiro#12820),
---   and Kiro finds agents in `<KIRO_HOME>/agents/` and a project's `.kiro/agents/`. `KIRO_HOME`
---   (default `~/.kiro`; a relative path, `/`, the home dir or one of its ancestors is ignored) holds
---   all of Kiro's own state but the sign-in. So the session's `KIRO_HOME` is `kiro-home/` in the run
---   dir, a link to each entry of the user's Kiro home (`agents.kiro.env.KIRO_HOME`, else the
---   editor's `$KIRO_HOME`, else `~/.kiro`), with a real `agents/`: duet's agent file
---   `duet-nvim.json` and a link to each of the user's agents (a user agent named `duet-nvim` does
---   not replace duet's; a project's `.kiro/agents/duet-nvim.json` would, as Kiro prefers a
---   workspace agent of the same name). The links are the plan's `mirrors`, made by duet.launch
---   after the files. Kiro's own writes (sessions, settings, history) go through the links into the
---   user's home, so `kiro-cli chat --v3 --resume` finds a duet session later. A top-level entry
---   that the user's home did not have when the session started (`sessions/` on a first-ever run)
---   is made in the run dir and lost at exit, and so is an agent created during the session
---   (`/agent create`, `kiro-cli agent create`): it is saved in the session's `agents/`.
---   An edit to one of the user's agents during the session (`/agent edit`) may not reach their
---   file either, if Kiro saves it by replacing the link rather than writing through it.
--- - The agent's env also has `DUET_KIRO_HOME`, the user's Kiro home the session mirrors. A Neovim
---   started in the agent's terminal inherits both; when its `KIRO_HOME` is shaped like a session
---   home (`…/duet/<id>/kiro-home`, under any run root) and `DUET_KIRO_HOME` is a valid Kiro home,
---   its sessions mirror `DUET_KIRO_HOME`, not the outer session's home. The shape alone changes
---   nothing.
--- - The agent file (V3 format, no V2-only `toolsSettings`, `allowedTools`, `toolAliases` or object
---   `hooks`, which V3 would migrate): `prompt` duet's system prompt (Kiro's base system prompt
---   still applies); `mcpServers` duet's bridge (`command`, `args`, `env`; Kiro passes its own
---   environment to a stdio server, plus `env`, and expands `${VAR}` in its values, which duet's
---   have none of); then what Kiro's built-in default agent has (`kiro-cli agent create x --from
---   kiro_default`): `tools = ["*"]`, `includeMcpJson = true` (the user's and the project's MCP
---   servers), its `resources` (the steering files and skills), plus a `skill://` resource per duet
---   skill, `skills/<name>/SKILL.md` in the run dir, and its `permissions` (read the project). Not its
---   long Kiro-specific `prompt`. No tool is pre-approved: Kiro asks, as with its default agent.
--- - MCP tool calls in V3 have a fixed 24 h timeout (kirodotdev/Kiro#12781); an entry's `timeout`
---   is the handshake only, so `tool_timeout_ms` is not passed.
--- - The user's `args` go after duet's (`chat --v3 --agent duet-nvim <args>`): `kiro-cli [OPTIONS] chat
---   [OPTIONS]`, and the options a user passes (`--model`, `--resume`) are chat's.
--- - `--trust-workspace` is not passed: Kiro asks to trust a folder as it does on its own.
--- - `kiro-cli --version` prints `kiro-cli 3.10.2`. `kiro-cli whoami` prints `Logged in with
---   <method>` and the account's email, exit 0; a non-zero exit (not signed in, or another
---   failure: its output then is undocumented) means the sign-in could not be confirmed.
--- - No hooks: no plan review, no status. duet does not read its screen (no read_screen): a send
---   waits only for its start-up (its output going quiet), not for a dialog (|duet-agents-example|).
---   File references are plain paths.

local utf8 = require("duet.utf8")

local M = {}

M.name = "kiro"
M.cmd = { "kiro-cli" }
M.capabilities = {
  mcp = true,
  plan_hook = false,
  system_prompt = true,
  skills = true,
}

-- The first Kiro CLI with the V3 harness by default, the agent format duet writes.
M.MIN_VERSION = "3.0.0"

-- Under the run dir: the session's Kiro home, duet's agent in it, and the skills (outside the
-- Kiro home, so no link of the user's can take their place).
M.HOME_DIR = "kiro-home"
-- Not `duet`, a name a project's own agent may well have: a workspace agent wins over a global one.
M.AGENT_NAME = "duet-nvim"
M.AGENT_FILE = "kiro-home/agents/duet-nvim.json"
M.SKILLS_DIR = "skills"
-- In the agent's environment: the user's Kiro home the session home mirrors, so that a duet
-- session started in the agent's terminal mirrors it too, not this session's home.
M.MARKER = "DUET_KIRO_HOME"

local DESCRIPTION = "duet.nvim: the Neovim this Kiro runs in: open files, show documents, ask for reviews"

-- What Kiro's built-in default agent loads: the project's steering files and the skills of the
-- project and of the Kiro home (the last added by M.agent_config()).
local RESOURCES = {
  "file://AmazonQ.md",
  "file://AGENTS.md",
  "file://README.md",
  "skill://.kiro/skills/*/SKILL.md",
}

---Whether `path` has the shape of a duet session's Kiro home, `…/duet/<session id>/kiro-home`:
---one of any Neovim's run root, not only this one's.
---@param path string normalized
---@return boolean
local function is_session_home(path)
  local run_dir = vim.fs.dirname(path)
  return vim.fs.basename(path) == M.HOME_DIR and vim.fs.basename(vim.fs.dirname(run_dir)) == "duet"
end

---`kiro_home` under Kiro's rules: an absolute path other than `/`, the home dir or one of its
---ancestors, normalized; else nil.
---@param kiro_home? string
---@param home string the home dir, normalized
---@return string|nil
local function valid_home(kiro_home, home)
  if type(kiro_home) ~= "string" or not vim.startswith(kiro_home, "/") then
    return nil
  end
  local path = vim.fs.normalize(kiro_home, { expand_env = false })
  local _, contains_home = require("duet.util").relpath(home, path)
  if contains_home then
    return nil
  end
  return path
end

---The user's Kiro home, as Kiro finds it: `kiro_home` when it is an absolute path other than
---`/`, the home dir or one of its ancestors, else `~/.kiro`. When `kiro_home` is shaped like a
---session home (`…/duet/<id>/kiro-home`) and `marker` (`DUET_KIRO_HOME`, which a session gives
---its agent: the user's home it mirrors) is a valid Kiro home, `kiro_home` is that of an outer
---duet session (an agent's terminal inherits its environment, and its Neovim may have another run
---root): `marker` instead. Without the marker, the shape alone changes nothing. Pure: reads no
---file.
---@param kiro_home? string the `KIRO_HOME` the user gives Kiro
---@param marker? string the `DUET_KIRO_HOME` the user gives Kiro
---@return string
function M.user_home(kiro_home, marker)
  local home = vim.fs.normalize(vim.uv.os_homedir() or "/", { expand_env = false })
  local path = valid_home(kiro_home, home)
  if not path then
    return vim.fs.joinpath(home, ".kiro")
  end
  local outer = valid_home(marker, home)
  if outer and is_session_home(path) then
    return outer
  end
  return path
end

---The `KIRO_HOME` and `DUET_KIRO_HOME` this adapter's instance gives Kiro: each its `env`'s, else
---the editor's.
---@param env? table<string, string>
---@return string|nil kiro_home
---@return string|nil marker
local function given_home(env)
  env = env or {}
  return env.KIRO_HOME or vim.env.KIRO_HOME, env[M.MARKER] or vim.env[M.MARKER]
end

---The JSON text of `value`. A string in it that is not valid UTF-8 (which JSON text must be) is
---refused rather than repaired: it throws, and duet.launch reports it.
---@param value any
---@return string
local function json(value)
  local bad = utf8.find_invalid(value)
  if bad then
    error(
      ("kiro: cannot write %s: '%s' is not valid UTF-8, which it must be"):format(M.AGENT_FILE, utf8.repair(bad)),
      0
    )
  end
  return vim.json.encode(value)
end

---duet's agent: its MCP server, prompt and skills, and the rest as Kiro's default agent has it.
---Pure.
---@param spec duet.LaunchSpec
---@param user_home string the user's Kiro home (M.user_home())
---@return table
function M.agent_config(spec, user_home)
  local servers = vim.empty_dict()
  if spec.mcp then
    local env = spec.mcp.env or {}
    servers = {
      [spec.mcp.name] = {
        command = spec.mcp.command[1],
        -- An array even when empty (a one-word command): vim.json.encode() writes an empty table
        -- that is not vim.empty_dict() as `[]`.
        args = vim.list_slice(spec.mcp.command, 2),
        -- An object even when empty: `[]` is not one.
        env = next(env) == nil and vim.empty_dict() or vim.deepcopy(env),
      },
    }
  end
  local resources = vim.list_extend({}, RESOURCES)
  resources[#resources + 1] = ("skill://%s/skills/*/SKILL.md"):format(user_home)
  for _, skill in ipairs(spec.skills or {}) do
    resources[#resources + 1] = ("skill://%s/%s/%s/SKILL.md"):format(spec.run_dir, M.SKILLS_DIR, skill.name)
  end
  return {
    name = M.AGENT_NAME,
    description = DESCRIPTION,
    prompt = spec.system_prompt,
    mcpServers = servers,
    tools = { "*" },
    includeMcpJson = true,
    resources = resources,
    permissions = { rules = { { capability = "fs_read", match = { "./**" }, effect = "allow" } } },
  }
end

---The text of a skill's SKILL.md (duet.agents.skill_md()), its error worded as this adapter's.
---@param skill duet.LaunchSkill
---@return string
local function skill_file(skill)
  local ok, text = pcall(require("duet.agents").skill_md, skill)
  if not ok then
    error(("kiro: cannot write %s/%s/SKILL.md: %s"):format(M.SKILLS_DIR, utf8.repair(skill.name), tostring(text)), 0)
  end
  return text --[[@as string]]
end

---Build the command line, environment, files and mirrors for a session. Pure: no I/O.
---@param spec duet.LaunchSpec
---@return duet.LaunchPlan
function M:launch(spec)
  vim.validate("spec", spec, "table")
  vim.validate("spec.run_dir", spec.run_dir, "string")
  local argv = vim.list_extend(vim.deepcopy(self.cmd), { "chat", "--v3", "--agent", M.AGENT_NAME })
  vim.list_extend(argv, vim.deepcopy(self.args or {}))
  local user_home = M.user_home(given_home(self.env))
  local session_home = vim.fs.joinpath(spec.run_dir, M.HOME_DIR)
  -- duet's KIRO_HOME wins over the user's, which is the mirror's source, and the marker says
  -- which home that is (M.user_home()).
  local env = vim.tbl_extend("force", {}, self.env or {}, { KIRO_HOME = session_home, [M.MARKER] = user_home })
  local files = {
    { path = vim.fs.joinpath(spec.run_dir, M.AGENT_FILE), content = json(M.agent_config(spec, user_home)) },
  }
  for _, skill in ipairs(spec.skills or {}) do
    files[#files + 1] = {
      path = vim.fs.joinpath(spec.run_dir, M.SKILLS_DIR, skill.name, "SKILL.md"),
      content = skill_file(skill),
    }
  end
  -- The session home first: its `agents/` is a real directory (duet's agent file is in it), so it
  -- is not linked, and the user's agents are linked in it.
  local mirrors = {
    { path = session_home, source = user_home },
    { path = vim.fs.joinpath(session_home, "agents"), source = vim.fs.joinpath(user_home, "agents") },
  }
  return { argv = argv, env = env, files = files, mirrors = mirrors }
end

---Refer to a file in a prompt: `path`, `path (line 10)` or `path (lines 10-20)`.
---@param path string relative to the session root
---@param range? integer[] `{ start_line, end_line }`
---@return string
function M:format_ref(path, range)
  if not range then
    return path
  end
  if range[1] == range[2] then
    return ("%s (line %d)"):format(path, range[1])
  end
  return ("%s (lines %d-%d)"):format(path, range[1], range[2])
end

---Quote a word for a POSIX shell, for the label of a command.
---@param word string
---@return string
local function shell_quote(word)
  if word:match("^[%w%%%+,%-%./:=@_]+$") then
    return word
  end
  return "'" .. word:gsub("'", [['\'']]) .. "'"
end

---The first non-blank line of `text`, trimmed, or nil.
---@param text string|nil
---@return string|nil
local function first_line(text)
  for line in (text or ""):gmatch("[^\r\n]+") do
    local trimmed = vim.trim(line)
    if trimmed ~= "" then
      return trimmed
    end
  end
  return nil
end

---The version in what `kiro-cli --version` printed (`kiro-cli 3.10.2`): the first version number
---in it, else its first non-blank line, without escape sequences. Pure.
---@param output string
---@return string|nil
function M.parse_version(output)
  local text = output:gsub("\27%[[%d;?]*[%a@]", ""):gsub("\27%][^\7]*\7", "")
  local version = text:match("%f[%w]v?(%d+%.%d+[%w%.%-+]*)")
  if version then
    return (version:gsub("%.$", ""))
  end
  return first_line(text)
end

---Say whether Kiro is signed in, from what `kiro-cli whoami` gave (3.10.2: `Logged in with
---<method>` then the account's email, exit 0). A non-zero exit, most likely not signed in but not
---only, is a warning that the sign-in could not be confirmed, with the exit code and stderr's first
---line. Shows the method only (letters, digits and spaces), never the account. Pure.
---@param result vim.SystemCompleted|string|nil what the command gave, why it could not run, or
---  nil when it did not answer in time
---@return duet.agents.AuthReport
function M.auth_report(result)
  local function unknown(detail)
    return { level = "info", message = "could not tell whether kiro-cli is signed in: " .. detail }
  end
  if result == nil or (type(result) == "table" and result.code == 124 and result.signal == 9) then
    return unknown("`kiro-cli whoami` did not answer in time")
  end
  if type(result) ~= "table" then
    return unknown(first_line(tostring(result)) or "the command failed")
  end
  if result.code ~= 0 then
    -- Never its stdout, which may name the account: stderr's first line.
    local detail = first_line(result.stderr)
    return {
      level = "warn",
      message = ("could not confirm the Kiro sign-in (`kiro-cli whoami` exited with %d%s)"):format(
        result.code,
        detail and (": " .. detail) or ""
      ),
      advice = { "Run `kiro-cli login`" },
    }
  end
  local method = (first_line(result.stdout) or ""):match("^Logged in with (.+)$")
  method = method and vim.trim(method)
  if method and (method == "" or method:find("[^%w ]")) then
    method = nil
  end
  return { level = "ok", message = "kiro-cli: signed in" .. (method and (" (" .. method .. ")") or "") }
end

---Report the CLI version: the whole `cmd` plus `--version`, with a short timeout, in the
---environment a session's agent gets (the editor's, with `env`); a version before M.MIN_VERSION
---is a warning. Then whether Kiro is signed in (`cmd` plus `whoami`, M.auth_report()), and the
---Kiro home a session mirrors.
function M:health()
  local env = vim.tbl_extend("force", vim.fn.environ(), self.env or {})
  ---@param extra string[]
  ---@return boolean ok
  ---@return vim.SystemCompleted|string|nil result nil when it did not answer in time
  local function run(extra)
    local argv = vim.list_extend(vim.deepcopy(self.cmd), extra)
    return pcall(function()
      return vim.system(argv, { text = true, env = env, clear_env = true }):wait(3000) -- convention-ok: sync-wait: a health check, 3 s at most
    end)
  end
  local label = table.concat(vim.tbl_map(shell_quote, vim.list_extend(vim.deepcopy(self.cmd), { "--version" })), " ")
  local ok, result = run({ "--version" })
  if not ok then
    vim.health.warn(("%s failed: %s"):format(label, tostring(result)))
    return
  end
  if result == nil or (type(result) == "table" and result.code == 124 and result.signal == 9) then
    vim.health.warn(label .. " did not answer in time")
    return
  end
  ---@cast result vim.SystemCompleted
  if result.code ~= 0 then
    local detail = vim.trim(result.stderr or "")
    vim.health.warn(("%s exited with %d%s"):format(label, result.code, detail ~= "" and (": " .. detail) or ""))
    return
  end
  local version = M.parse_version(result.stdout or "")
  if not version then
    vim.health.warn(label .. " printed no version")
    return
  end
  vim.health.ok("kiro-cli version: " .. version)
  local parsed = vim.version.parse(version)
  if parsed and vim.version.lt(parsed, M.MIN_VERSION) then
    vim.health.warn(
      ("kiro-cli %s is older than %s: duet's agent file is in the V3 format"):format(version, M.MIN_VERSION),
      { "Update Kiro CLI (`kiro-cli update`)" }
    )
  end
  local auth_ok, auth = run({ "whoami" })
  local report = auth_ok and M.auth_report(auth) or M.auth_report(tostring(auth))
  vim.health[report.level](report.message, report.advice)
  local home = M.user_home(given_home(self.env))
  if vim.uv.fs_stat(home) then
    vim.health.info(("sessions mirror your Kiro home %s"):format(home))
  else
    vim.health.info(("your Kiro home %s does not exist yet: sessions start with duet's agent only"):format(home))
  end
end

return M
