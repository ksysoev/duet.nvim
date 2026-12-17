-- The health checks of the built-in adapters when the agent's CLI does not answer in time: each
-- says so, and goes on with what it can check without the answer. (Kiro's own cases:
-- test_agents_kiro.lua; the probe they all run the CLI with: test_agents_probe.lua.)
local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local cwd = vim.fn.getcwd()

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      h.reset_modules()
    end,
    post_case = function()
      vim.fn.chdir(cwd)
    end,
  },
})

-- What wait() gives for a command that did not answer in time: nil for a wrapper that exited while
-- its child keeps stdout open, 124 with signal 9 for a CLI that hangs itself.
local NO_ANSWERS = {
  { "nil", false },
  { "124 with signal 9", { code = 124, signal = 9, stdout = "", stderr = "" } },
}

---@param stdout string
---@return vim.SystemCompleted
local function printed(stdout)
  return { code = 0, signal = 0, stdout = stdout, stderr = "" }
end

---Run the health check of the built-in adapter `name`, its `cmd` only its name, from an empty
---project, with vim.system stubbed: `results` is what wait() gives per command, by its words after
---`cmd` (false: nil). A command that is not in it fails the case.
---@param name string
---@param results table<string, vim.SystemCompleted|false>
---@param env? table<string, string> the adapter's `env`
---@return string[] reports each "<kind>: <message>"
local function health_reports(name, results, env)
  vim.fn.chdir(h.tmp_dir())
  require("duet.config").setup({ agents = { [name] = { cmd = { name }, env = env } } })
  local agent = assert(require("duet.agents").get(name))
  local reports, unexpected = {}, {}
  local saved = { ok = vim.health.ok, warn = vim.health.warn, info = vim.health.info, error = vim.health.error }
  for kind in pairs(saved) do
    vim.health[kind] = function(msg)
      reports[#reports + 1] = kind .. ": " .. msg
    end
  end
  local system = vim.system
  -- selene: allow(incorrect_standard_library_use)
  vim.system = function(argv)
    local words = table.concat(argv, " ", 2)
    if results[words] == nil then
      unexpected[#unexpected + 1] = words
    end
    return {
      wait = function()
        return results[words] or nil
      end,
    }
  end
  local ok, err = pcall(agent.health, agent)
  -- selene: allow(incorrect_standard_library_use)
  vim.system = system
  for kind, fn in pairs(saved) do
    vim.health[kind] = fn
  end
  eq({ ok, err }, { true, nil })
  eq(unexpected, {})
  return reports
end

---Codex's environment and config files, all in a temporary dir: `config` is the user's.
---@param config? string
---@return table<string, string> env
---@return string path the user's config file
local function codex_home(config)
  local home = h.tmp_dir()
  if config then
    h.write_file(home, "config.toml", config)
  end
  local codex = require("duet.agents.codex")
  codex.SYSTEM_CONFIG = home .. "/system.toml"
  codex.MANAGED_CONFIG = home .. "/managed.toml"
  return { CODEX_HOME = home }, home .. "/config.toml"
end

-- Per adapter: its environment, and what it still reports after the version's warning.
---@type table<string, fun(): table<string, string>|nil, string[]>
local after_version = {
  claude = function()
    return { CLAUDE_CONFIG_DIR = h.tmp_dir() }, { "ok: plan review: no other ExitPlanMode hook found" }
  end,
  codex = function()
    local env, path = codex_home('notify = ["mine"]\n')
    return env,
      {
        ("warn: %s:1 sets notify: duet's own notify (the agent status) replaces it, so it does not run in the sessions duet starts"):format(
          vim.fn.fnamemodify(path, ":~")
        ),
      }
  end,
  copilot = function()
    return { COPILOT_HOME = h.tmp_dir() }, {
      "info: copilot sign-in not checked: sign in with `copilot login` or `/login` before you use it from duet",
      "ok: plan review: no other exit_plan_mode hook found",
    }
  end,
  opencode = function()
    return { OPENCODE_CONFIG_CONTENT = "[]" }, {
      "warn: cannot tell opencode v1 from v2 by its version: duet starts it without --standalone, so opencode 2.x attaches to its background service and gets none of duet's config (MCP server, prompt, skills, status); 1.x gets no skills and no agent status",
      "error: opencode: agents.opencode.env.OPENCODE_CONFIG_CONTENT is not a JSON object",
    }
  end,
  pi = function()
    return nil, {}
  end,
}

T["a --version that does not answer in time"] = MiniTest.new_set()
for name, expected in vim.spairs(after_version) do
  for _, no_answer in ipairs(NO_ANSWERS) do
    T["a --version that does not answer in time"][("%s: %s"):format(name, no_answer[1])] = function()
      local env, rest = expected()
      local want = { ("warn: %s --version did not answer in time"):format(name) }
      eq(health_reports(name, { ["--version"] = no_answer[2] }, env), vim.list_extend(want, rest))
    end
  end
end

T["a later command that does not answer in time"] = MiniTest.new_set()
for _, no_answer in ipairs(NO_ANSWERS) do
  local set = T["a later command that does not answer in time"]

  set["claude auth status: " .. no_answer[1]] = function()
    local reports = health_reports("claude", {
      ["--version"] = printed("9.9.9 (Claude Code)\n"),
      ["auth status"] = no_answer[2],
      ["--help"] = printed("  --plugin-dir <path>\n"),
    }, { CLAUDE_CONFIG_DIR = h.tmp_dir() })
    eq(#reports, 4)
    eq(reports[1], "ok: claude version: 9.9.9 (Claude Code)")
    eq(reports[2], "info: could not tell whether claude is signed in: `claude auth status` did not answer in time")
    eq(vim.startswith(reports[3], "ok: skills: "), true)
    eq(reports[4], "ok: plan review: no other ExitPlanMode hook found")
  end

  set["claude --help: " .. no_answer[1]] = function()
    local reports = health_reports("claude", {
      ["--version"] = printed("9.9.9 (Claude Code)\n"),
      ["auth status"] = printed('{"loggedIn":true}'),
      ["--help"] = no_answer[2],
    }, { CLAUDE_CONFIG_DIR = h.tmp_dir() })
    eq(reports, {
      "ok: claude version: 9.9.9 (Claude Code)",
      "ok: claude: signed in",
      "info: skills not checked: `claude --help` failed",
      "ok: plan review: no other ExitPlanMode hook found",
    })
  end

  set["codex login status: " .. no_answer[1]] = function()
    local reports = health_reports("codex", {
      ["--version"] = printed("codex-cli 9.9.9\n"),
      ["login status"] = no_answer[2],
      ["features list"] = printed("hooks  stable  true\n"),
    }, (codex_home()))
    eq(#reports, 3)
    eq(reports[1], "ok: codex version: codex-cli 9.9.9")
    eq(reports[2], "info: could not tell whether codex is signed in: `codex login status` did not answer in time")
    eq(vim.startswith(reports[3], "ok: agent status: "), true)
  end

  set["codex features list: " .. no_answer[1]] = function()
    local reports = health_reports("codex", {
      ["--version"] = printed("codex-cli 9.9.9\n"),
      ["login status"] = printed("Logged in using ChatGPT\n"),
      ["features list"] = no_answer[2],
    }, (codex_home()))
    eq(#reports, 4)
    eq(reports[2], "ok: codex: signed in (ChatGPT)")
    eq(reports[3], "info: cannot ask Codex whether its hooks feature is on: codex features list did not answer in time")
    -- Taken at its version's word: the hooks are reported on.
    eq(vim.startswith(reports[4], "ok: agent status: "), true)
  end
end

return T
