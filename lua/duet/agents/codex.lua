---@brief OpenAI Codex CLI adapter.
--- Maps a duet.LaunchSpec to Codex's command line: everything goes in `-c key=value` overrides,
--- so duet writes no file and never touches `~/.codex/config.toml`.
--- Verified locally against codex-cli 0.173.0 (`codex -c … mcp get duet --json` shows them, a bad
--- value is an error):
--- - `-c` takes a dotted key and a TOML value: `-c 'mcp_servers.duet.command="/bin/nvim"'`.
--- - MCP server: `mcp_servers.<name>.command` (a string), `.args` (an array of strings), `.env`
---   (an inline table), `.tool_timeout_sec` and `.startup_timeout_sec` (integers, seconds) and
---   `.default_tools_approval_mode = "approve"` (its tools run without asking first), `.env_vars`
---   (an array of names).
--- - The server's environment: Codex starts a stdio MCP server with only its DEFAULT_ENV_VARS
---   (HOME, LOGNAME, PATH, SHELL, USER, __CF_USER_TEXT_ENCODING, LANG, LC_ALL, TERM, TMPDIR, TZ;
---   codex-rs/rmcp-client/src/utils.rs), `env`, and the names in `env_vars` that are set. The
---   bridge needs more of the editor's (see M.BRIDGE_ENV_VARS), so they are named there.
--- - The server's name is one part of the dotted key: Codex splits the key on `.`, so a name
---   that is not a bare key (`A-Za-z0-9_-`) is refused.
--- From Codex's docs (https://learn.chatgpt.com/docs/config-file/config-reference,
--- https://learn.chatgpt.com/docs/extend/mcp) and source (github.com/openai/codex):
--- - System prompt: `developer_instructions`. A `-c` value replaces the one in the user's config.toml
---   or profile (no key appends to it): with duet's prompt, theirs does not apply; they keep it with
---   `system_prompt = false` or by moving it to AGENTS.md (see |duet-agents-codex|).
--- - Hooks (verified against codex-cli 0.178.0 and its source: codex-rs/protocol/src/hooks.rs,
---   hooks/src/engine/discovery.rs and command_runner.rs, hooks/schema/generated/): `-c
---   hooks.<Event>=[{ hooks = [{ type = "command", command = "…", timeout = 30, async = true }] }]`
---   (no matcher: every event). Codex runs `command` with the user's shell and `-c`, the payload
---   JSON on stdin, in its own environment (`$NVIM` and `$DUET_SESSION` reach the hook); async
---   hooks run from 0.148.0 (dropped before), Interrupt exists from 0.150.0: M.HOOKS_SINCE. A hook
---   runs only once the user trusts it: Codex keeps a hash of its event, command, timeout and
---   async in the user's config.toml (`hooks.state`), and asks at start-up ("Hooks need review")
---   for a hook it has no hash of. duet's command has no session id in it, so Codex asks once,
---   and again whenever the command changes: a Neovim updated or installed elsewhere, duet moved,
---   or a Neovim whose path changes on every start (an AppImage). On Windows duet sets no hooks:
---   Codex runs a hook's command through PowerShell or cmd there, and duet's is quoted for a POSIX
---   shell (hooks_kept_out()). duet never pre-trusts its hooks (`-c
---   hooks.state`) nor passes `--dangerously-bypass-hook-trust`. SessionStart is not used: Codex
---   runs it at the start of the first turn, not at launch, and async hooks run in no order, so its
---   idle could land after that turn's busy. Plan review is not offered (capabilities.plan_hook is
---   false): Codex has no tool that leaves plan mode (its plan is a `<proposed_plan>` block in a
---   message). Skills are not (capabilities.skills is false): Codex has no per-session skill root
---   (`-c` sets none, a `CODEX_HOME` of the session's would lose the sign-in, `.agents/skills`
---   is in the project).
--- - The hooks feature (verified against codex-cli 0.178.0 and its source: features/src/lib.rs,
---   config/src/loader/mod.rs): `[features] hooks = false` (or its old name `codex_hooks`; `hooks`
---   wins when both are set) turns every hook off, duet's of `-c` too; on by default. `codex
---   features list` prints one row per feature (`hooks  stable  true`), its effective value: the
---   system's config.toml, the user's, a trusted project's .codex/config.toml, `-c`,
---   `--enable`/`--disable` and the managed config merged. A session's Codex also merges a `-p`
---   profile's file, but `features list` refuses `-p`, so health cannot see it; and
---   `[profiles.<name>.features]` has no effect. It takes the root options `-c`, `--enable`,
---   `--disable` and `-C`: health() asks it (M.features_hooks), with the args' options.
--- - The TUI (codex-rs/tui): bracketed paste goes into the composer as it is, Enter submits,
---   Shift+Enter is a newline (there is no `\` then Enter rule, so no submit_text). `@` opens a
---   file search popup, so a file reference is a plain path. See duet.agents.codex.screen for
---   what is read from the screen.
--- - Prompt hook (|duet-context-typed|; verified against Codex's source at rust-v0.150.0 and
---   rust-v0.179.0: codex-rs/hooks/src/events/user_prompt_submit.rs, engine/output_parser.rs,
---   engine/discovery.rs, output_spill.rs): a synchronous UserPromptSubmit hook, from
---   M.HOOKS_SINCE, in the same `-c hooks.UserPromptSubmit` as the async status one (one `-c` per
---   event: a second replaces the first), after it: Codex keys a hook's trust by its event and its
---   group's and handler's places, so the status hook keeps its trust and Codex asks once for the
---   prompt hook. Its input carries the prompt in `prompt` (and a sub-agent's `agent_id`, which
---   duet answers with nothing), and it answers with one line of JSON on stdout,
---   `hookSpecificOutput` with `hookEventName = "UserPromptSubmit"` and `additionalContext`, which
---   Codex adds to the prompt as developer context (plain text works too, but one that starts like
---   JSON fails the hook); exit 0 with no output adds nothing, exit 2 refuses the prompt. A context
---   over Codex's hook output limit (2,500 tokens by default) is saved to a file under the temp
---   directory, and the model gets a preview with the file's path, so duet does not cut it.
--- - Status (|duet-status|): the hooks UserPromptSubmit and PostToolUse (busy), PermissionRequest
---   (needs you), Stop (done) and Interrupt (idle), from M.HOOKS_SINCE, unless the user's args
---   turn them off (M:hooks_off()); their payload: `session_id` (the root thread's id), `turn_id`,
---   `hook_event_name`, `cwd`, …, and `agent_id` in a spawned sub-agent's (its prompt, tool and
---   permission hooks run; Stop and Interrupt do not), which duet ignores except its
---   PermissionRequest (the user's to answer all the same); and `notify`, an argv array (`-c notify=["nvim", "-l", ".../hook.lua",
---   "status"]`), which Codex runs at the end of each turn with the JSON payload appended as the
---   last argument, stdin, stdout and stderr null, and Codex's own environment (its process's, with
---   its credentials scrubbed: `$NVIM`, `$DUET_SESSION` and `$DUET_LUA_DIR` reach the hook). The
---   payload: `type` ("agent-turn-complete"), `thread-id`, `turn-id`, `cwd`, `client`,
---   `input-messages` and `last-assistant-message` (codex-rs/hooks/src/legacy_notify.rs). It is not
---   a hook of Codex's hooks engine, so it runs without trust. duet's `-c notify` replaces a
---   `notify` in the user's config.toml; one in `agents.codex.args` wins: duet gives none, and its
---   hooks report the status alone (off when the args keep them out: M:hook_off()). Codex runs its
---   Stop hooks, then the notify, for the same turn (`turn_id`, `turn-id`: M:read_turn()), so duet
---   takes one done. Without its hooks (an older Codex, hooks
---   not trusted), Codex reports done only: busy comes from duet's sends. A turn that runs no
---   notify (an interrupt, a slash command, an API error, a payload over the OS's argument limit,
---   a wrapper that replaces the notify) and no hook ends as idle from the screen: read_screen's `busy`
---   (`capabilities.screen_busy`), from the status row Codex draws above the composer while a
---   turn runs (`• Working (0s • esc to interrupt)`; see duet.agents.codex.screen.busy).
--- - Fork (`spec.fork`; checked with codex-cli 0.178.0 in tmux, and its source: codex-rs/cli/src/main.rs
---   `finalize_fork_interactive`, utils/cli shared_options.rs `apply_subcommand_overrides`): `codex
---   fork <id>` (M.FORK_SINCE) starts with a copy of the thread under an id of its own, also while
---   the original waits for a tool call, which shows as "Conversation interrupted" in the copy; the
---   original goes on. After `fork` it takes the whole interactive option set: the root's `-c` come
---   first, its own after, and a sandbox or approval choice after `fork` replaces the root's. An id
---   with no saved session exits with 1 ("No saved session found with ID …"). The id is the hooks'
---   `session_id`, the notify's `thread-id` (M:read_conversation()): until the hooks are trusted
---   and no turn has ended, duet has none, and the session starts fresh.
--- - A side session (`spec.side`, fresh or a fork): Codex has no root flag that resumes; its
---   `resume` and `fork` subcommands do (codex-rs/cli/src/main.rs and tui/src/cli.rs at rust-v0.179.0:
---   `[SESSION_ID]`, `--last`, `--all`, `--include-non-interactive`, then the TUI's options and
---   `[PROMPT]`). A side session leaves a `resume` or `fork` in `args` (the first word that is neither
---   an option nor a root option's value, M.VALUE_OPTIONS) out, with `--last`, `--all`,
---   `--include-non-interactive` and its positional words (a session id, a prompt): drop_resume().
---   Its options stay, at the root, which takes them all. Else a fork would be `codex resume --last
---   … fork <id>`, and a fresh side session would resume.
--- - Resume (`spec.resume`, a restart): a `resume --last` in `args` (resumes_last()) would open the
---   most recent session of the folder, maybe a review's side conversation: duet leaves it out with
---   what picks its session (drop_resume()) and puts `resume <id>` where the user's `resume` was,
---   the subcommand's options after it (a variadic one, `--image`, would take an id after it), the
---   id the hooks or the notify gave. A `fork --last`, a bare `resume` (the picker) and a
---   `resume <id>` of the user's stay as they are, and so do `args` without a `resume --last`.
--- - Read-only (`spec.read_only`): `--sandbox read-only --ask-for-approval never`, last, so they
---   apply to the fork too. The sandbox covers apply_patch and the shell (a write is "operation not
---   permitted"); `never`: an edit is refused at once rather than offered to the user, who could
---   approve it. The same flag twice at one level is an error (clap), so duet drops the user's own
---   sandbox and approval flags from `args` (drop_permission_flags()); `cmd` is left as it is (it
---   may be a wrapper). A `-c` (`sandbox_mode`, `approval_policy`, `default_permissions`) stays:
---   the flags win over it.
--- - Session variables: Codex sets `CODEX_SANDBOX`, `CODEX_SANDBOX_NETWORK_DISABLED` and the ids
---   of its session, thread and tool call in the commands it runs (see M.SESSION_ENV).
--- - tmux: with `TMUX` or `TMUX_PANE` set, Codex wraps the escapes it writes (its OSC 9 desktop
---   notification at a turn's end) in tmux's DCS passthrough (codex-rs/tui/src/notifications/osc.rs,
---   terminal_capabilities.rs), which Neovim's terminal shows as text (see M.TERMINAL_ENV).

local screen = require("duet.agents.codex.screen")
local utf8 = require("duet.utf8")

local util = require("duet.util")

local M = {}

M.name = "codex"
M.cmd = { "codex" }
-- `codex --version` prints `codex-cli 0.178.0`: launch() turns duet's hooks on from M.HOOKS_SINCE.
M.version_args = { "--version" }
M.capabilities = {
  mcp = true,
  plan_hook = false,
  system_prompt = true,
  skills = false,
  status = { "busy", "done", "needs_you", "idle" },
  screen_busy = true,
  -- Its hooks run only once the user trusts them; its notify always does.
  status_trust = true,
  fork = true,
  resume = true,
  read_only = true,
  prompt_hook = true,
}

-- The first Codex release with `codex fork <id>` (absent in 0.80.0).
M.FORK_SINCE = "0.81.0"
-- What `codex --version` prints before its version.
local VERSION_PREFIX = "codex-cli "

-- The flags of a read-only session: after the user's args and duet's `-c`, they win over both.
M.READ_ONLY_FLAGS = { "--sandbox", "read-only", "--ask-for-approval", "never" }

-- The options of the root and of `resume` and `fork` that take a value (rust-v0.179.0:
-- CliConfigOverrides, FeatureToggles, InteractiveRemoteOptions, CloudOptions, SharedCliOptions,
-- TuiCli), so their value is not taken for a subcommand or a positional word: `"many"` takes every
-- word up to the next that starts with `-` (`--image`, `num_args = 1..`).
---@type table<string, "one"|"many">
M.VALUE_OPTIONS = {
  ["-c"] = "one",
  ["--config"] = "one",
  ["--enable"] = "one",
  ["--disable"] = "one",
  ["--remote"] = "one",
  ["--remote-auth-token-env"] = "one",
  ["--env"] = "one",
  ["-i"] = "many",
  ["--image"] = "many",
  ["-m"] = "one",
  ["--model"] = "one",
  ["--local-provider"] = "one",
  ["-p"] = "one",
  ["--profile"] = "one",
  ["-s"] = "one",
  ["--sandbox"] = "one",
  ["-a"] = "one",
  ["--ask-for-approval"] = "one",
  ["-C"] = "one",
  ["--cd"] = "one",
  ["--add-dir"] = "one",
}
-- The switches of `resume` and `fork` that pick the session they open.
local RESUME_SWITCHES = { ["--last"] = true, ["--all"] = true, ["--include-non-interactive"] = true }

-- The user's flags that choose a sandbox or an approval policy, with a value (`-s X`, `-sX`,
-- `-s=X`, `--sandbox X`, `--sandbox=X`; the same for `-a`) or without one. A read-only session
-- leaves them out: given twice, Codex refuses to start, and a bypass would defeat the sandbox.
local PERMISSION_VALUE_FLAGS = { short = { "-s", "-a" }, long = { "--sandbox", "--ask-for-approval" } }
local PERMISSION_SWITCHES = {
  ["--dangerously-bypass-approvals-and-sandbox"] = true,
  ["--yolo"] = true,
  ["--full-auto"] = true,
  ["--approve-for-me"] = true,
  ["--not-so-yolo"] = true,
}

-- The event of Codex's `notify` (its payload's `type`), which the first status entry of this
-- name runs; the other events are hooks of Codex's hooks engine (`-c hooks.<Event>=[…]`).
local NOTIFY_EVENT = "agent-turn-complete"

-- The Codex events that run each duet hook: `status` is Codex's `notify`, run at the end of a turn,
-- and, from M.HOOKS_SINCE, the hooks of a prompt, a permission request, a tool's end, a turn's end
-- and an interrupt; `prompt_context` is a hook of a prompt, from M.HOOKS_SINCE.
---@type table<string, duet.HookEvent[]>
M.hook_events = {
  prompt_context = { { event = "UserPromptSubmit" } },
  status = {
    { event = NOTIFY_EVENT },
    { event = "UserPromptSubmit" },
    { event = "PermissionRequest" },
    { event = "PostToolUse" },
    { event = "Stop" },
    { event = "Interrupt" },
  },
}

-- The status event of each Codex hook event (its payload's `hook_event_name`).
---@type table<string, duet.StatusEvent>
local HOOK_STATUS = {
  UserPromptSubmit = "busy",
  PermissionRequest = "needs_you",
  PostToolUse = "busy",
  Stop = "done",
  Interrupt = "idle",
}

-- The first Codex release whose hooks duet uses: async hooks run from 0.148.0 (dropped before),
-- the event Interrupt exists from 0.150.0, and a hook of `-c` runs only once the user trusts it
-- from 0.129.0.
M.HOOKS_SINCE = { 0, 150, 0 }

-- A semantic version in `--version`'s output: `<major>.<minor>.<patch>`, then a prerelease
-- (`-alpha.2`) or build (`+abc`) when there is one.
local VERSION = "%d+%.%d+%.%d+[%w%.%-+]*"

---Whether the Codex of `--version`'s output (`codex-cli 0.178.0`) runs duet's hooks
---(M.HOOKS_SINCE or later), from the version after `codex-cli`, else the first one in it. A
---prerelease of a version is older than it (semver): `0.150.0-alpha.2` is before 0.150.0. Pure.
---@param output string|nil what `codex --version` printed (`spec.version`)
---@return boolean|nil has true or false, nil when the output has no version
function M.has_hooks(output)
  output = output or ""
  local found = output:match("codex%-cli%s+v?(" .. VERSION .. ")") or output:match(VERSION)
  local version = found and vim.version.parse(found)
  if not version then
    return nil
  end
  return not vim.version.lt(version, M.HOOKS_SINCE)
end

-- The variables an outer Codex session sets in the commands it runs, which a Neovim started by
-- one passes on: a `codex` that inherits them would think it runs inside that session's sandbox.
-- Each is unset in the agent's env, unless the user sets it in `agents.codex.env`. Codex's
-- configuration variables (`CODEX_HOME`, `CODEX_API_KEY`, …) stay.
M.SESSION_ENV = {
  "CODEX_SANDBOX",
  "CODEX_SANDBOX_NETWORK_DISABLED",
  "CODEX_SESSION_ID",
  "CODEX_THREAD_ID",
  "CODEX_TOOL_CALL_ID",
}

-- The variables that tell Codex it runs in a tmux pane, which a Neovim run in tmux passes on. With
-- them Codex wraps the escapes it writes (its OSC 9 desktop notification at a turn's end) in tmux's
-- DCS passthrough; the agent's terminal is Neovim's, which shows that as text on the composer row,
-- and a send then waits for a ready composer until it times out (#503). Each is unset in the
-- agent's env, unless the user sets it in `agents.codex.env`.
M.TERMINAL_ENV = { "TMUX", "TMUX_PANE" }

---The variables unset in the agent's env: M.SESSION_ENV and M.TERMINAL_ENV.
---@return string[]
local function unset_env()
  return vim.list_extend(vim.list_slice(M.SESSION_ENV), M.TERMINAL_ENV)
end

-- How long Codex waits for the bridge to answer `initialize`, in seconds. The bridge connects to
-- the editor before it answers, with a deadline of 4 × `$DUET_RPC_TIMEOUT_MS` (20 s by default,
-- see bridge/boot.lua); Codex's own default (10 s) would give up first on a busy editor.
M.STARTUP_TIMEOUT_S = 30

-- The editor's variables the bridge (`nvim -l bridge/mcp.lua`) needs beyond Codex's defaults:
-- Neovim's stdpaths (the bridge logs to stdpath("log"), with `$NVIM_APPNAME` in the path), its
-- runtime (`$VIMRUNTIME`) and log file (`$NVIM_LOG_FILE`), and duet's RPC deadline. Codex passes on
-- the ones that are set.
M.BRIDGE_ENV_VARS = {
  "XDG_STATE_HOME",
  "XDG_CONFIG_HOME",
  "XDG_DATA_HOME",
  "XDG_CACHE_HOME",
  "XDG_RUNTIME_DIR",
  "NVIM_APPNAME",
  "VIMRUNTIME",
  "NVIM_LOG_FILE",
  "DUET_RPC_TIMEOUT_MS",
}

-- TOML values for `-c` (https://toml.io/en/v1.0.0). Pure.
local toml = {}
M.toml = toml

-- The escapes TOML's basic strings have a short form for.
local ESCAPES = {
  ['"'] = '\\"',
  ["\\"] = "\\\\",
  ["\b"] = "\\b",
  ["\t"] = "\\t",
  ["\n"] = "\\n",
  ["\f"] = "\\f",
  ["\r"] = "\\r",
}

---A basic string: `"…"` with `"`, `\` and control characters escaped (`\uXXXX` for those
---without a short escape, DEL included).
---@param s string valid UTF-8
---@return string
function toml.string(s)
  return '"'
    .. s:gsub('[%z\1-\31"\\\127]', function(c)
      return ESCAPES[c] or ("\\u%04X"):format(c:byte())
    end)
    .. '"'
end

---A key: bare when it is only `A-Za-z0-9_-` (and not empty), else a quoted string.
---@param key string
---@return string
function toml.key(key)
  if key:match("^[%w_%-]+$") then
    return key
  end
  return toml.string(key)
end

---An array of strings: `["a", "b"]`.
---@param list string[]
---@return string
function toml.array(list)
  return "[" .. table.concat(vim.tbl_map(toml.string, list), ", ") .. "]"
end

---An inline table of strings, keys sorted: `{ A = "1", B = "2" }`, `{}` when empty.
---@param map table<string, string>
---@return string
function toml.table(map)
  local keys = vim.tbl_keys(map)
  if #keys == 0 then
    return "{}"
  end
  table.sort(keys)
  local items = {}
  for _, key in ipairs(keys) do
    items[#items + 1] = toml.key(key) .. " = " .. toml.string(map[key])
  end
  return "{ " .. table.concat(items, ", ") .. " }"
end

-- The longest timeout Codex takes for an Interrupt hook, in seconds: it clamps a longer one to
-- this and warns in every session ("clamping Interrupt hook timeout to 3s",
-- codex-rs/hooks/src/engine/discovery.rs; seen with codex-cli 0.178.0).
M.INTERRUPT_TIMEOUT_S = 3

---One matcher group of a Codex hook's TOML value (no matcher: every event) with one command
---handler, `{ hooks = [{ type = "command", command = "…", timeout = 30, async = true }] }`. The
---command is a shell string (Codex runs it with the user's shell and `-c`), the same in every
---session: the session's id reaches the hook in `$DUET_SESSION`, so the hash Codex trusts stays.
---Interrupt's timeout is M.INTERRUPT_TIMEOUT_S at most.
---@param hook duet.HookSpec
---@return string
local function toml_hook(hook)
  local handler = { 'type = "command"', "command = " .. toml.string(util.shell_join(hook.command)) }
  local timeout = hook.timeout_s
  if timeout then
    if hook.event == "Interrupt" then
      timeout = math.min(timeout, M.INTERRUPT_TIMEOUT_S)
    end
    handler[#handler + 1] = ("timeout = %d"):format(timeout)
  end
  if hook.async then
    handler[#handler + 1] = "async = true"
  end
  return "{ hooks = [{ " .. table.concat(handler, ", ") .. " }] }"
end

---One `-c` override: `key=value`. Its strings are paths, commands, environment values and the
---system prompt, which must stay byte-exact, so one that is not valid UTF-8 (which TOML must
---be) is refused rather than repaired: it throws, and duet.launch reports the error.
---@param key string the dotted key, its parts already encoded
---@param value string the TOML value
---@param raw any the values `value` is built from, checked
---@return string
local function override(key, value, raw)
  local bad = utf8.find_invalid(raw)
  if bad then
    error(("codex: cannot pass %s: '%s' is not valid UTF-8, which a -c value must be"):format(key, utf8.repair(bad)), 0)
  end
  return key .. "=" .. value
end

---The key a `-c` override's word sets: before its first `=`, trimmed (nil without one).
---@param word string
---@return string|nil
local function override_key(word)
  local key = word:match("^([^=]*)=")
  return key and vim.trim(key) or nil
end

---Whether `words` have a `-c` override for which `pred(key, value)` holds: `-c key=…` (or
---`--config`), `-ckey=…`, `-c=key=…` or `--config=key=…`; `key` and `value` trimmed.
---@param words string[]
---@param pred fun(key: string, value: string): boolean
---@return boolean
local function sets_key(words, pred)
  for i, word in ipairs(words) do
    local value
    if (word == "-c" or word == "--config") and words[i + 1] then
      value = words[i + 1]
    elseif vim.startswith(word, "--config=") then
      value = word:sub(#"--config=" + 1)
    elseif vim.startswith(word, "-c") and #word > 2 and word:sub(3, 3) ~= "-" then
      value = (word:sub(3):gsub("^=", ""))
    end
    local key = value and override_key(value)
    if key and pred(key, vim.trim(value:match("^[^=]*=(.*)$"))) then
      return true
    end
  end
  return false
end

---Whether `words` set `notify` with a `-c` override.
---@param words string[]
---@return boolean
local function sets_notify(words)
  return sets_key(words, function(key)
    return key == "notify"
  end)
end

---Whether the user's `cmd` or `args` set their own `notify` with a `-c` override, which runs
---instead of duet's: duet then gives no `notify` of its own, and its hooks report the status alone.
---@param agent duet.Agent this Codex instance
---@return boolean
local function own_notify(agent)
  return sets_notify(agent.cmd or {}) or sets_notify(agent.args or {})
end

---Why duet's Codex hooks are left out, nil when they aren't: on Windows, Codex runs a hook's
---command through PowerShell or cmd, and duet's is quoted for a POSIX shell; else the user's
---`cmd` or `args` (M:hooks_off(), called when this runs). duet's `notify` (an argv, no shell) stays.
---@param agent duet.Agent this Codex instance
---@return string|nil reason
local function hooks_kept_out(agent)
  if vim.fn.has("win32") == 1 then
    return "on Windows, Codex runs a hook's command through PowerShell or cmd, and duet's is quoted for a POSIX shell"
  end
  return M.hooks_off(agent)
end

---`words` without the flags that choose a sandbox or an approval policy (PERMISSION_VALUE_FLAGS,
---with their values, and PERMISSION_SWITCHES), the others in order. Pure.
---@param words string[]
---@return string[]
local function drop_permission_flags(words)
  local out = {}
  local skip = false
  for _, word in ipairs(words) do
    local drop = false
    if skip then
      skip, drop = false, true
    elseif PERMISSION_SWITCHES[word] then
      drop = true
    else
      for _, flag in ipairs(PERMISSION_VALUE_FLAGS.long) do
        if word == flag then
          skip, drop = true, true
        elseif vim.startswith(word, flag .. "=") then
          drop = true
        end
      end
      for _, flag in ipairs(PERMISSION_VALUE_FLAGS.short) do
        if word == flag then
          skip, drop = true, true
        elseif vim.startswith(word, flag) and #word > 2 then
          drop = true
        end
      end
    end
    if not drop then
      out[#out + 1] = word
    end
  end
  return out
end

---Where a `resume` or `fork` subcommand is in `words` (the user's `args`): the first word that is
---neither an option nor an option's value (M.VALUE_OPTIONS), before any `--`, when it is one of
---them; nil when that word is another (a prompt, another subcommand) or there is none. Pure.
---@param words string[]
---@return integer|nil
local function resume_subcommand(words)
  local i = 1
  while i <= #words do
    local word = words[i]
    local takes = M.VALUE_OPTIONS[word]
    if word == "--" then
      return nil
    elseif takes == "one" then
      i = i + 1
    elseif takes == "many" then
      while words[i + 1] and not vim.startswith(words[i + 1], "-") do
        i = i + 1
      end
    elseif not vim.startswith(word, "-") then
      return (word == "resume" or word == "fork") and i or nil
    end
    i = i + 1
  end
  return nil
end

---Whether `words` (the user's `args`) continue the most recent session: a `resume` subcommand
---(resume_subcommand()) with `--last` after it, before any `--`. A `fork --last` copies it, and a
---bare `resume` opens the picker: neither is. Pure.
---@param words string[]
---@return boolean
local function resumes_last(words)
  local sub = resume_subcommand(words)
  if not sub or words[sub] ~= "resume" then
    return false
  end
  for i = sub + 1, #words do
    if words[i] == "--" then
      return false
    elseif words[i] == "--last" then
      return true
    end
  end
  return false
end

---`words` (the user's `args`) without a `resume` or `fork` subcommand and what picks its session
---(resume_subcommand()): after it, RESUME_SWITCHES and every positional word go (the session id, a
---prompt for it), and its options stay. `words` as they are without one. Pure.
---@param words string[]
---@return string[]
local function drop_resume(words)
  local sub = resume_subcommand(words)
  if not sub then
    return words
  end
  local out = vim.list_slice(words, 1, sub - 1)
  local i = sub + 1
  while i <= #words do
    local word = words[i]
    local takes = M.VALUE_OPTIONS[word]
    if word == "--" then
      -- Every word after it is positional.
      break
    elseif takes == "one" then
      vim.list_extend(out, words, i, math.min(i + 1, #words))
      i = i + 1
    elseif takes == "many" then
      out[#out + 1] = word
      while words[i + 1] and not vim.startswith(words[i + 1], "-") do
        i = i + 1
        out[#out + 1] = words[i]
      end
    elseif vim.startswith(word, "-") and not RESUME_SWITCHES[word] then
      out[#out + 1] = word
    end
    i = i + 1
  end
  return out
end

---Build the command line and environment for a session. Pure: no I/O, no files.
---@param spec duet.LaunchSpec
---@return duet.LaunchPlan
function M:launch(spec)
  vim.validate("spec", spec, "table")
  vim.validate("spec.run_dir", spec.run_dir, "string")
  local args = vim.deepcopy(self.args or {})
  if spec.side then
    args = drop_resume(args)
  end
  if spec.read_only then
    args = drop_permission_flags(args)
  end
  if spec.resume and not spec.fork and not spec.side and resumes_last(args) then
    -- `resume <id>` where the user's `resume` was: the root's words before it, its options after
    -- (the TUI's, which `resume` takes; at the end, a variadic one would take the id).
    local sub = assert(resume_subcommand(args))
    local kept = drop_resume(args)
    args = vim.list_extend(vim.list_slice(kept, 1, sub - 1), { "resume", spec.resume })
    vim.list_extend(args, kept, sub)
  end
  local argv = vim.list_extend(vim.deepcopy(self.cmd), args)
  local fork_off
  if spec.fork and require("duet.agents").version_at_least(spec.version, M.FORK_SINCE, VERSION_PREFIX) then
    vim.list_extend(argv, { "fork", spec.fork })
  elseif spec.fork then
    local version = require("duet.agents").parse_version(spec.version, VERSION_PREFIX)
    fork_off = ("codex %s has no `codex fork` (it needs %s)"):format(version, M.FORK_SINCE)
  end
  local env = {}
  for _, name in ipairs(unset_env()) do
    env[name] = vim.NIL
  end

  local function add(key, value, raw)
    vim.list_extend(argv, { "-c", override(key, value, raw) })
  end

  local mcp = spec.mcp
  if mcp then
    -- Codex splits the key on `.`, quoted or not: the name must be one bare part.
    if not mcp.name:match("^[%w_%-]+$") then
      error(("codex: the MCP server name '%s' is not a bare TOML key (A-Za-z0-9_-)"):format(mcp.name), 0)
    end
    local server = "mcp_servers." .. mcp.name
    add(server .. ".command", toml.string(mcp.command[1]), mcp.command[1])
    add(server .. ".args", toml.array(vim.list_slice(mcp.command, 2)), mcp.command)
    add(server .. ".env", toml.table(mcp.env or {}), mcp.env or {})
    add(server .. ".env_vars", toml.array(M.BRIDGE_ENV_VARS), {})
    add(server .. ".startup_timeout_sec", ("%d"):format(M.STARTUP_TIMEOUT_S), {})
    if spec.tool_timeout_ms then
      -- Whole seconds, rounded up so a call is never cut short; "%d": tostring() writes a large
      -- number as e.g. "1e+15".
      add(server .. ".tool_timeout_sec", ("%d"):format(math.ceil(spec.tool_timeout_ms / 1000)), {})
    end
    add(server .. ".default_tools_approval_mode", toml.string("approve"), {})
  end
  if spec.system_prompt then
    add("developer_instructions", toml.string(spec.system_prompt), spec.system_prompt)
  end
  -- Codex runs one notify program: the command of the first status entry of its event, unless the
  -- user's cmd or args set their own (it wins: duet gives none). The other status entries, and the
  -- prompt hook, are hooks, from M.HOOKS_SINCE and unless the user's args turn them off: one `-c`
  -- per event (a second would replace the first), its groups in the order of `spec.hooks`, status
  -- first. Codex keys a hook's trust by its group's place, so the status hook keeps its own.
  local notify = own_notify(self)
  local hooks_on = M.has_hooks(spec.version) == true and not hooks_kept_out(self)
  local events = {} ---@type string[]
  local groups = {} ---@type table<string, { values: string[], raw: string[][] }>
  for _, hook in ipairs(spec.hooks or {}) do
    if hook.name == "status" and hook.event == NOTIFY_EVENT then
      if not notify then
        add("notify", toml.array(hook.command), hook.command)
        notify = true
      end
    elseif
      hooks_on
      and (
        (hook.name == "status" and HOOK_STATUS[hook.event])
        or (hook.name == "prompt_context" and hook.event == "UserPromptSubmit")
      )
    then
      if not groups[hook.event] then
        events[#events + 1] = hook.event
        groups[hook.event] = { values = {}, raw = {} }
      end
      local group = groups[hook.event]
      group.values[#group.values + 1] = toml_hook(hook)
      group.raw[#group.raw + 1] = hook.command
    end
  end
  for _, event in ipairs(events) do
    local group = groups[event]
    add("hooks." .. event, "[" .. table.concat(group.values, ", ") .. "]", group.raw)
  end
  if spec.read_only then
    vim.list_extend(argv, M.READ_ONLY_FLAGS)
  end

  return {
    argv = argv,
    env = vim.tbl_extend("force", env, self.env or {}),
    files = {},
    fork_off = fork_off,
  }
end

-- The names of Codex's hooks feature: `hooks`, and its old name `codex_hooks`.
local HOOKS_FEATURES = { hooks = true, codex_hooks = true }

---Whether a `-c` key is one of the user's own hooks, which duet's `-c hooks.<Event>` would replace
---or be replaced by: `hooks`, `hooks.<Event>`, …; not `hooks.state` (the trust Codex records).
---@param key string
---@return boolean
local function own_hooks_key(key)
  if key ~= "hooks" and not vim.startswith(key, "hooks.") then
    return false
  end
  return key ~= "hooks.state" and not vim.startswith(key, "hooks.state.")
end

---Why the user's `cmd` or `args` keep duet's Codex hooks out, nil when they don't: a `-c` of their
---own under `hooks` (`hooks.Stop=…`, `hooks={…}`; not `hooks.state`), the hooks feature turned
---off (`-c features.hooks=false`, or its old name `features.codex_hooks`), or `--disable hooks`
---(`--disable=codex_hooks`). duet's `notify` stays (M:hook_off()). Pure.
---@return string|nil
function M:hooks_off()
  local words = vim.list_extend(vim.deepcopy(self.cmd or {}), self.args or {})
  if sets_key(words, own_hooks_key) then
    return "agents.codex.cmd or args set hooks with -c, which duet's own -c hooks would replace"
  end
  local off = sets_key(words, function(key, value)
    local name = key:match("^features%.(.+)$")
    return name ~= nil and HOOKS_FEATURES[name] == true and value:lower() == "false"
  end)
  for i, word in ipairs(words) do
    local name = word == "--disable" and words[i + 1] or word:match("^%-%-disable=(.*)$")
    if name and HOOKS_FEATURES[vim.trim(name)] then
      off = true
    end
  end
  if off then
    return "agents.codex.cmd or args turn Codex's hooks feature off"
  end
  return nil
end

---Whether Codex's hooks feature is on, from what `codex features list` printed: the value of its
---`hooks` row (`hooks  stable  true`; a stage may be two words, `under development`), which is
---the effective one, all of Codex's config layers merged. Pure.
---@param text string what `codex features list` printed
---@return boolean|nil on true or false, nil when there is no `hooks` row with a boolean value
function M.features_hooks(text)
  for line in vim.gsplit(text, "\n", { plain = true }) do
    local value = (line:gsub("\r$", "")):match("^hooks%s+.-%s(%a+)%s*$")
    if value == "true" or value == "false" then
      return value == "true"
    end
  end
  return nil
end

---The words of `words` (the user's `args`) that change Codex's configuration, in order: `-c key=…`
---(or `--config`), `-ckey=…`, `-c=key=…`, `--config=key=…`, `--enable name` (`--enable=name`) and
---`--disable name` (`--disable=name`), and `-C dir` (`--cd dir`, `--cd=dir`), the directory whose
---`.codex/config.toml` applies. Not `-p`/`--profile`: `codex features list` refuses it. Pure.
---@param words string[]
---@return string[]
local function config_words(words)
  local takes_value = { ["-c"] = true, ["--config"] = true, ["--enable"] = true, ["--disable"] = true }
  takes_value["-C"], takes_value["--cd"] = true, true
  local out = {}
  local i = 1
  while i <= #words do
    local word = words[i]
    if takes_value[word] and words[i + 1] then
      vim.list_extend(out, { word, words[i + 1] })
      i = i + 1
    elseif
      vim.startswith(word, "--config=")
      or vim.startswith(word, "--enable=")
      or vim.startswith(word, "--disable=")
      or vim.startswith(word, "--cd=")
      or (vim.startswith(word, "-c") and #word > 2 and word:sub(3, 3) ~= "-")
    then
      out[#out + 1] = word
    end
    i = i + 1
  end
  return out
end

---Whether `words` (the user's `args`) choose a profile: `-p name`, `--profile name` or
---`--profile=name`, whose file `codex features list` cannot see (it refuses `-p`). Pure.
---@param words string[]
---@return boolean
local function sets_profile(words)
  for _, word in ipairs(words) do
    if word == "-p" or word == "--profile" or vim.startswith(word, "--profile=") then
      return true
    end
  end
  return false
end

---Why this instance cannot run the duet hook `name`, nil when it can: the hook `prompt_context` is
---a Codex hook, off when duet's hooks are left out (hooks_kept_out()) and for a Codex without the
---hooks duet uses (M.HOOKS_SINCE) or of a version duet does not know (M:launch() gives it no hook);
---the hook `status` is Codex's `notify` and its hooks; a `-c notify=…` in `cmd` or `args` runs
---instead of duet's `notify` (M:launch() gives none then), so the status is off only when duet's
---hooks are left out too: nothing would report it (an older Codex gets the status from `notify`).
---Pure.
---@param name string
---@param version? string what `codex --version` printed (`spec.version`)
---@return string|nil
function M:hook_off(name, version)
  if name == "prompt_context" then
    local kept_out = hooks_kept_out(self)
    if kept_out then
      return kept_out
    end
    if M.has_hooks(version) ~= true then
      return ("Codex runs duet's hooks from %s, and its version is %s"):format(
        table.concat(M.HOOKS_SINCE, "."),
        version and vim.trim(version) ~= "" and vim.trim(version) or "unknown"
      )
    end
    return nil
  end
  if name ~= "status" or not own_notify(self) then
    return nil
  end
  local off = hooks_kept_out(self)
  if off then
    return "agents.codex.cmd or args set notify with -c, which runs instead of duet's, and duet's Codex hooks are off: "
      .. off
  end
  return nil
end

---The string field `key` of a payload, nil when it is not an object or the field is not a
---non-empty string.
---@param payload any
---@param key string
---@return string|nil
local function field(payload, key)
  payload = util.arg(payload)
  if type(payload) ~= "table" then
    return nil
  end
  local value = payload[key]
  if type(value) == "string" and value ~= "" then
    return value
  end
  return nil
end

---The status event in a payload of the hook `status`: of a Codex hook (`hook_event_name`): busy
---on UserPromptSubmit and PostToolUse, needs you on PermissionRequest, done on Stop and idle on
---Interrupt; of Codex's `notify`: done at the end of a turn (`type` "agent-turn-complete"). A
---sub-agent's hook (a non-empty `agent_id`) gives none, except its PermissionRequest (needs you).
---@param payload any the hook's input or the notification, decoded
---@return duet.StatusEvent|nil
---@return string|nil err "status: …"
function M:read_status(payload)
  payload = util.arg(payload)
  if type(payload) ~= "table" then
    return nil, "status: the payload is not an object"
  end
  local event = util.arg(payload.hook_event_name)
  if event ~= nil then
    -- A spawned sub-agent's prompt, tool and permission hooks run too, with its thread's
    -- `agent_id` (absent on the root thread's): its busy would start a turn that no Stop ends.
    -- Its approval is the user's to give all the same: needs you (the screen ends it).
    if field(payload, "agent_id") and event ~= "PermissionRequest" then
      return nil, "status: a sub-agent's hook"
    end
    local status = type(event) == "string" and HOOK_STATUS[event] or nil
    if not status then
      return nil, ("status: no status for the hook event %s"):format(vim.inspect(event))
    end
    return status
  end
  local kind = util.arg(payload.type)
  if kind ~= NOTIFY_EVENT then
    return nil, ("status: no status for the notification %s"):format(vim.inspect(kind))
  end
  return "done"
end

---The prompt in a payload of the hook `prompt_context` (UserPromptSubmit): its `prompt`, as the
---user typed it (may be empty). A sub-agent's (a non-empty `agent_id`) gives none: its prompt is
---the model's, not the user's.
---@param payload any the hook's input, decoded
---@return string|nil text
---@return string|nil err "prompt: …"
function M:read_prompt(payload)
  payload = util.arg(payload)
  if type(payload) ~= "table" then
    return nil, "prompt: the payload is not an object"
  end
  if field(payload, "agent_id") then
    return nil, "prompt: a sub-agent's prompt"
  end
  local prompt = util.arg(payload.prompt)
  if type(prompt) ~= "string" then
    return nil, "prompt: no prompt in the payload"
  end
  return prompt
end

---The UserPromptSubmit hook's result adding `text` to the prompt: one line of JSON on stdout,
---`hookSpecificOutput.additionalContext`. Codex keeps a long one whole: past its hook output limit
---(2,500 tokens) it saves the text to a file and gives the model a preview that names the file.
---@param text string
---@return duet.broker.HookResult
function M:prompt_context(text)
  local output = {
    hookSpecificOutput = { hookEventName = "UserPromptSubmit", additionalContext = utf8.repair(text) },
  }
  return { exit_code = 0, stdout = utf8.encode(output) }
end

---The thread id in a payload of the hook `status`: a hook's `session_id` (the root thread's id),
---the notification's `thread-id`; nil without one.
---@param payload any the hook's input or the notification, decoded
---@return string|nil
function M:read_conversation(payload)
  return field(payload, "session_id") or field(payload, "thread-id")
end

---The turn of a payload of the hook `status`: a hook's `turn_id`, the notification's `turn-id`
---(the same turn's: Codex runs its Stop hooks, then its `notify`); nil without one.
---@param payload any the hook's input or the notification, decoded
---@return string|nil
function M:read_turn(payload)
  return field(payload, "turn_id") or field(payload, "turn-id")
end

---Refer to a file in a prompt: `path`, `path (line 10)` or `path (lines 10-20)`. No `@`: in
---Codex's composer it opens a file search popup rather than naming the file.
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

---The TUI's state on its screen, in one read: ready while its composer is live (see
---duet.agents.codex.screen); not ready while it starts up, signs in or shows a dialog, with
---the reason. `input` is the typed text (duet.agents.codex.screen.input): the composer's rows
---without `› ` and the indent (the input, or a summary such as `[Pasted Content 1005 chars]`),
---trailing spaces removed; "" for a placeholder. `busy` (a ready
---screen only) is whether the screen shows a turn running: Codex's status row above the
---composer (duet.agents.codex.screen.busy); nil when it can't tell.
---@param lines string[] the terminal's screen
---@return duet.ScreenState
function M:read_screen(lines)
  local parsed = screen.parse(lines)
  if not parsed.first then
    return { ready = false, reason = parsed.reason }
  end
  return { ready = true, input = screen.input(lines, parsed), busy = screen.busy(lines, parsed) }
end

---Say whether Codex is signed in, from what `codex login status` gave (codex-cli 0.173.0:
---"Logged in using ChatGPT" and exit 0, or "Not logged in" and exit 1, both on stderr; stdout is
---read too). Signed in only when the first line of stdout, else of stderr, starts with "Logged
---in"; shows the method only (letters, digits and spaces), never what follows it (an API key's
---` - sk-…`) or other output. Pure.
---@param result vim.SystemCompleted|string what the command gave, or why it could not run
---@return duet.agents.AuthReport
function M.auth_report(result)
  local function unknown(detail)
    return { level = "info", message = "could not tell whether codex is signed in: " .. detail }
  end
  if type(result) ~= "table" then
    return unknown(util.first_line(tostring(result)) or "the command failed")
  end
  if result.code == 124 and result.signal == 9 then
    return unknown("`codex login status` did not answer in time")
  end
  local output = (result.stdout or "") .. "\n" .. (result.stderr or "")
  if output:find("Not logged in", 1, true) then
    return { level = "warn", message = "codex: not signed in", advice = { "Run `codex login`" } }
  end
  -- Never its other stdout, which may name the account: the exit code and stderr's first line.
  if result.code ~= 0 then
    local detail = util.first_line(result.stderr)
    return unknown(("`codex login status` exited with %d%s"):format(result.code, detail and (": " .. detail) or ""))
  end
  -- codex-cli 0.173.0 prints its status on stderr.
  local status
  for _, line in ipairs({ util.first_line(result.stdout) or "", util.first_line(result.stderr) or "" }) do
    if vim.startswith(line, "Logged in") then
      status = line
      break
    end
  end
  if not status then
    return unknown("`codex login status` did not say")
  end
  local method = status:match("^Logged in using (.-) %- ") or status:match("^Logged in using (.+)$")
  method = method and vim.trim(method)
  if method and (method == "" or method:find("[^%w ]")) then
    method = nil
  end
  return { level = "ok", message = "codex: signed in" .. (method and (" (" .. method .. ")") or "") }
end

-- Codex's system configuration (codex-rs/config/src/loader/mod.rs), under the user's: a
-- `notify` there applies when the user's sets none. Tests point it elsewhere.
M.SYSTEM_CONFIG = "/etc/codex/config.toml"

-- Codex's managed configuration (Unix only), which an administrator sets: it ranks above `-c`
-- overrides ("Managed config wins over CLI config", codex-rs/config/src/loader), so a `notify`
-- there replaces duet's. Tests point it elsewhere.
M.MANAGED_CONFIG = "/etc/codex/managed_config.toml"

---Where the multi-line string delimiter `triple` closes in `line`, from `i` on: the index of its
---last character, or nil. In a basic one (`"""`) a backslash escapes the next character.
---@param line string
---@param i integer
---@param triple string `"""` or `'''`
---@return integer|nil
local function triple_end(line, i, triple)
  while i <= #line do
    local c = line:sub(i, i)
    if c == "\\" and triple == '"""' then
      i = i + 2
    elseif line:sub(i, i + 2) == triple then
      -- Up to two quotes more belong to the string: `""""` ends with one in it.
      local stop = i + 2
      while stop < i + 4 and line:sub(stop + 1, stop + 1) == triple:sub(1, 1) do
        stop = stop + 1
      end
      return stop
    else
      i = i + 1
    end
  end
  return nil
end

---The end of the TOML string that starts at `i` of `line` (its opening quote), or nil when it
---goes on past the line: a multi-line one (`"""`, `'''`) then gives its delimiter as well.
---@param line string
---@param i integer
---@return integer|nil stop the index of the closing quote's last character
---@return string|nil open the delimiter of a multi-line string that the line leaves open
local function string_end(line, i)
  local quote = line:sub(i, i)
  local triple = quote:rep(3)
  if line:sub(i, i + 2) == triple then
    local stop = triple_end(line, i + 3, triple)
    return stop, not stop and triple or nil
  end
  local j = i + 1
  while j <= #line do
    local c = line:sub(j, j)
    if c == "\\" and quote == '"' then
      j = j + 1
    elseif c == quote then
      return j
    end
    j = j + 1
  end
  return #line
end

---The line on which a Codex config.toml sets `notify` in its root table (the only place Codex
---reads it: a profile has no `notify`, and a project's `.codex/config.toml` may not set it), or
---nil. Not a TOML parser: it reads the root table's keys up to the first table header, skips
---comments, strings and the lines of multi-line arrays, inline tables and strings. Pure.
---@param text string the file's contents
---@return integer|nil
function M.root_notify(text)
  local depth, open = 0, nil
  local lnum = 0
  -- A UTF-8 byte order mark, which Codex's TOML parser accepts.
  text = text:gsub("^\239\187\191", "")
  for line in (text .. "\n"):gmatch("([^\n]*)\n") do
    lnum = lnum + 1
    local i = 1
    if open then
      local stop = triple_end(line, 1, open)
      if stop then
        i, open = stop + 1, nil
      else
        i = #line + 1
      end
    elseif depth == 0 then
      local trimmed = vim.trim(line)
      if trimmed:sub(1, 1) == "[" then
        return nil
      end
      if trimmed:match("^notify%s*=") or trimmed:match("^([\"'])notify%1%s*=") then
        return lnum
      end
    end
    while i <= #line do
      local c = line:sub(i, i)
      if c == "#" then
        break
      elseif c == '"' or c == "'" then
        local stop, still_open = string_end(line, i)
        if still_open then
          open = still_open
          break
        end
        i = stop --[[@as integer]]
      elseif c == "[" or c == "{" then
        depth = depth + 1
      elseif c == "]" or c == "}" then
        depth = math.max(depth - 1, 0)
      end
      i = i + 1
    end
  end
  return nil
end

---Codex's config files whose `notify` duet's `-c notify` replaces: the user's
---(`$CODEX_HOME/config.toml`, the agent's env first, default `~/.codex`; a relative one in the
---root a session of the current project runs Codex in) and the system's.
---@param env table<string, any> the agent's environment
---@return string[]
local function config_files(env)
  local home = env.CODEX_HOME
  if type(home) ~= "string" or home == "" then
    home = vim.fs.joinpath(vim.uv.os_homedir() or vim.env.HOME or "~", ".codex")
  elseif not vim.startswith(home, "/") then
    home = vim.fs.joinpath(require("duet.terminal").root(), home)
  end
  local files = { vim.fs.joinpath(home, "config.toml") }
  if vim.fn.has("win32") == 0 then
    files[#files + 1] = M.SYSTEM_CONFIG
  end
  return files
end

---The line on which a config file of Codex's sets `notify` in its root table (read only), or nil:
---a missing file (ENOENT or ENOTDIR, a dangling symlink too), none there, or a file that cannot be
---read or is not a regular file (never opened), which is a warning: any other error, such
---as EACCES on a parent directory, too.
---@param path string
---@param shown string the path as messages show it
---@return integer|nil
local function file_notify(path, shown)
  local text, read_err, code = require("duet.fsread").read(path)
  if read_err and code ~= "ENOENT" then
    vim.health.warn(util.error_line("cannot read " .. shown, read_err))
    return nil
  end
  return text and M.root_notify(text)
end

---Report a `notify` in Codex's config files (read only), which duet's `-c notify` replaces in
---the sessions it starts: that program no longer runs at the end of a turn there. Then, except
---on Windows (Codex does not read it there), one in Codex's managed config, which replaces
---duet's: Codex then reports done only through its Stop hook, once the user trusts duet's hooks
---(`hooks_on`), or never.
---@param env table<string, any> the agent's environment
---@param hooks_on boolean duet passes its Codex hooks (check_hooks() says why not)
local function check_notify(env, hooks_on)
  for _, path in ipairs(config_files(env)) do
    local shown = vim.fn.fnamemodify(path, ":~")
    local lnum = file_notify(path, shown)
    if lnum then
      vim.health.warn(
        ("%s:%d sets notify: duet's own notify (the agent status) replaces it, so it does not run in the sessions duet starts"):format(
          shown,
          lnum
        ),
        {
          "To keep yours, set it in agents.codex.args (`-c notify=[…]`): duet's notify is then left out, and duet's Codex hooks report the agent status alone",
        }
      )
    end
  end
  if vim.fn.has("win32") == 1 then
    return
  end
  local shown = vim.fn.fnamemodify(M.MANAGED_CONFIG, ":~")
  local lnum = file_notify(M.MANAGED_CONFIG, shown)
  if lnum then
    vim.health.warn(
      ("%s:%d sets notify: Codex's managed config replaces duet's own notify (the agent status), so %s"):format(
        shown,
        lnum,
        hooks_on and "Codex reports done only through its Stop hook, once you trust duet's hooks"
          or "Codex's status will not report done"
      ),
      { "The file is managed by an administrator: only they can remove its notify" }
    )
  end
end

---Report whether duet's Codex hooks are on (busy, needs you and idle besides notify's done), from
---what `codex --version` printed: on from M.HOOKS_SINCE, with what Codex asks (to trust them);
---off on Windows or for the user's `cmd` or `args` (hooks_kept_out(), info), for Codex's
---configuration (`features_off`, info), an older Codex (a warning) or a version duet cannot read
---(info). Without them the status has done only, through duet's notify, or, when the user's own
---notify runs instead (own_notify()), busy from duet's sends only (until the screen shows Codex idle).
---@param agent duet.Agent this Codex instance
---@param version string what `codex --version` printed, trimmed
---@param features_off string|nil why Codex's configuration turns its hooks feature off, nil when it doesn't
local function check_hooks(agent, version, features_off)
  local since = table.concat(M.HOOKS_SINCE, ".")
  local off = hooks_kept_out(agent)
  local has = M.has_hooks(version)
  local without = own_notify(agent) and "busy from duet's sends only" or "done only, through notify"
  if off then
    vim.health.info(("agent status: %s: duet's Codex hooks are off: %s"):format(without, off))
  elseif features_off then
    -- Info, as for the args (vim.health.info takes no advice): the hint is in the message.
    vim.health.info(
      ("agent status: %s: duet's Codex hooks are off: "):format(without)
        .. features_off
        .. "; turn the feature on (`[features] hooks = true`, or `--enable hooks` in agents.codex.args) "
        .. "for busy, needs you and idle"
    )
    if has == true and require("duet.config").get().placeholders.enabled then
      -- duet still gives the prompt hook (it cannot see the feature at launch), so no get_context line.
      vim.health.warn(
        "typed placeholders: Codex's hooks feature is off, so a {name} typed in Codex's prompt adds no "
          .. "context, and duet's system prompt does not ask Codex to call get_context for it",
        { "Turn the feature on (`[features] hooks = true`), or turn placeholders off (placeholders.enabled)" }
      )
    end
  elseif has == true then
    vim.health.ok(
      "agent status: busy, needs you, done and idle through duet's Codex hooks. Codex asks once to trust them "
        .. '("Hooks need review": answer "Trust all and continue"), and again whenever the hook command changes '
        .. "(Neovim updated or installed elsewhere, duet moved, a Neovim whose path changes on every start such "
        .. 'as an AppImage); "Continue without trusting" leaves '
        .. (own_notify(agent) and "busy from duet's sends only" or "done only, through notify")
        .. ", and typed placeholders add no context"
    )
  elseif has == false then
    vim.health.warn(
      ("agent status: %s: duet's hooks need Codex %s or later"):format(without, since),
      { "Update Codex for busy, needs you and idle" }
    )
  else
    vim.health.info(
      ("agent status: %s: cannot read Codex's version for its hooks (%s or later)"):format(without, since)
    )
  end
end

---Report the CLI version. Runs the whole `cmd` (so wrappers such as `npx …` report the
---agent's version, not the wrapper's) plus `--version`, with a short timeout. The user's
---`args` are left out: they don't affect the version. Then, once that worked, whether Codex
---is signed in: `cmd` plus `login status` (see M.auth_report). Both run in the environment
---a session's agent gets: the editor's without M.SESSION_ENV and M.TERMINAL_ENV (unless `env` sets them), with `env`. (duet.agents reports that plan review is off.)
---Last, that the agent status is off when `cmd` or `args` set `notify` and duet's hooks are left
---out (M:hook_off()); or that their `notify` runs instead of duet's; or else a `notify` in Codex's
---config files that duet's replaces, or in its managed config, which replaces duet's (read only,
---never written); then whether duet's Codex hooks are on (check_hooks).
---Once the version and the user's `cmd` and `args` allow them, `cmd` plus the args' `-c`,
---`--enable`, `--disable` and `-C` (config_words()) plus `features list`, run in the project's root,
---says whether Codex's configuration turns its hooks feature off (M.features_hooks); the managed
---config's notify warning follows that verdict. A profile's file (`-p`) is not seen: `features
---list` refuses `-p`, and health says so for a `-p` in `args`. A `features list` that fails (a `-p` in `cmd`, an option it rejects) or has
---no `hooks` row leaves the check out (the hooks are reported on) and health says it could not ask.
function M:health()
  local cli = require("duet.agents.probe").new(self, { unset = unset_env() })
  local probed = cli:version()
  local version_ok, version_out = probed.out ~= nil, nil
  if probed.out then
    version_out = vim.trim(probed.out)
    vim.health.ok("codex version: " .. version_out)
  end
  -- A CLI that fails to say its version would fail this as well: one warning is enough.
  if version_ok then
    local report = M.auth_report(cli:run({ "login", "status" }).result)
    vim.health[report.level](report.message, report.advice)
  end
  local status_off = self:hook_off("status")
  if status_off then
    -- Info, not a warning: a user who wants their own notify is not warned forever.
    vim.health.info("agent status is off: " .. status_off)
    return
  end
  local hooks_on = version_ok and M.has_hooks(version_out) == true and not hooks_kept_out(self)
  local features_off, features_unknown = nil, nil
  if hooks_on then
    -- Codex merges its config layers itself (the system's, the user's, a trusted project's, the
    -- managed one, the args' -c, --enable and --disable): ask it, in the root a session runs it in.
    local words = vim.list_extend(config_words(self.args or {}), { "features", "list" })
    local features = cli:run(words, require("duet.terminal").root())
    -- A Codex that cannot say (an error, no hooks row) is taken at its version's word, and health
    -- says it could not ask.
    if not features.out then
      features_unknown = features.failure
    else
      local value = M.features_hooks(features.out)
      if value == nil then
        features_unknown = features.label .. " printed no `hooks` row"
      elseif value == false then
        features_off = "Codex's configuration (its config files, or the -c, --enable or --disable of "
          .. "agents.codex.args) turns its hooks feature off (`codex features list`: hooks false)"
        hooks_on = false
      end
    end
  end
  if own_notify(self) then
    -- Said once the hooks are known: without them, check_hooks says what is left.
    vim.health.info(
      "agents.codex.cmd or args set notify with -c: yours runs instead of duet's"
        .. (hooks_on and ", so duet's Codex hooks alone report the agent status" or "")
    )
  else
    -- With the user's notify, duet gives none: one of Codex's config files replaces none of duet's.
    -- (A managed config's notify replaces the user's -c notify, which is not reported.)
    check_notify(cli.env, hooks_on)
  end
  if hooks_on and sets_profile(self.args or {}) then
    vim.health.info(
      "agents.codex.args choose a profile (-p): its file is not checked for the hooks feature "
        .. "(`codex features list` takes no profile)"
    )
  end
  if features_unknown then
    vim.health.info("cannot ask Codex whether its hooks feature is on: " .. features_unknown)
  end
  if version_ok then
    check_hooks(self, version_out or "", features_off)
  end
end

return M
