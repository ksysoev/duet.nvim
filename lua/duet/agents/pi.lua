---@brief pi adapter.
--- Maps a duet.LaunchSpec to pi's command line, with every file in the session's run dir, so duet
--- never touches `~/.pi/agent/` or a project's `.pi/`.
--- pi is earendil-works/pi (npm `@earendil-works/pi-coding-agent`, formerly badlogic/pi-mono). From
--- its docs (https://github.com/earendil-works/pi/blob/main/packages/coding-agent/docs/cli.md,
--- …/docs/extensions.md, …/docs/mcp.md, …/docs/skills.md, …/docs/usage.md) and checked against
--- `pi` 1.10.0:
--- - MCP: built in since 0.99, but read only from `~/.pi/agent/mcp.json` and `.pi/mcp.json`, with no
---   flag for a config of one run. An extension can call `pi.registerMcpServer(name, config)`,
---   which adds a server to the current session only (nothing is saved), `config` an `mcpServers`
---   entry: `command`, `args`, `env`, `exposure`, `timeout`, `description`. `-e <path>`
---   (repeatable) loads an extension file for this run, through jiti: TypeScript or plain JS, no
---   install. So duet writes one, `pi/duet.ts` in the run dir (M.extension_source), which registers
---   `duet`. `exposure = "direct"`: the default (`codemode`) declares no tool to the model, only a
---   script runner that reaches them. `timeout` is in seconds (default 60) per request:
---   `tool_timeout_ms`, exact: a fraction is allowed, and rounding up could take duet's largest
---   value past Node's largest timer, which then fires at once. The first prompt waits up to
---   10 s for a server with `direct` tools.
---   Rejected: an MCP client of duet's own in the extension (more code, when pi has one), and the
---   third-party pi-mcp-adapter (another install, and it changes pi's global settings).
---   Caveats: a server named `duet` in the user's `mcp.json` (or the project's) takes precedence
---   over the registration. An extension that replaces the built-in MCP support (pi-mcp-adapter)
---   makes the registration an extension error. A pi before 0.99 has no `registerMcpServer`: the
---   extension then only tells the user, at the session's start, that duet's tools are off. pi
---   expands `${VAR}` in an `env` value and runs one that starts with `!` as a command; duet's
---   values (a socket, absolute paths, a session id, a log level) are neither.
--- - System prompt: `--append-system-prompt <text|path>` (repeatable) appends the text, or the
---   contents of the file when the path exists: duet's is `system-prompt.md` in the run dir.
--- - Skills: `--skill <path>` (repeatable) loads a skill directory with `SKILL.md` (Agent Skills
---   frontmatter: `name`, `description`); one per skill, `skills/<name>/` in the run dir. pi lists
---   them as `/skill:<name>`. On a name collision pi keeps the first skill it finds.
--- - `pi --version` prints `1.10.0`.
--- - Fork (`spec.fork`; CHANGELOG, args.js, checked with 1.10.0 in tmux: a fork while the original
---   ran a bash call, which went on and finished): `--fork <path|id>` (M.FORK_VERSION) starts with a
---   copy of the session under a new id. It exits with 1 combined with `--session`, `--continue`
---   (`-c`), `--resume` (`-r`) or `--no-session`, and forks under a `--session-id` given with it
---   (exiting with 1 when that one exists). A side session (`spec.side`), a fork or one that starts
---   fresh, leaves those and a `--fork <path|id>` of the user's out of `args` (SIDE_FLAGS): they
---   would open the user's session. With their `--no-session` (kept) the original is not saved, so
---   a fork starts fresh (`fork_off`). An unknown id exits with 1 ("No session found matching …").
---   pi writes a session's file only once it has a user or assistant message, so the extension's
---   `session_start` payload says whether it has one (`empty`; M:read_conversation()).
--- - Resume (`spec.resume`, a restart): with `-c`/`--continue` in `args` (M.CONTINUE_FLAGS), which
---   would open the most recent session, maybe a review's side conversation, duet leaves it out and
---   adds `--session <id>` after the `args` (before their `--`), the id the extension gave. Without
---   one, or with the user's `--no-session`, `args` stay as they are. `--session <path|id>` is in
---   `pi --help` of 0.84.4 (M.STATUS_VERSION, the first that reports ids) and of 1.10.0.
--- - Read-only (`spec.read_only`): `--exclude-tools edit,write` (`-xt`, M.READ_ONLY_VERSION) removes
---   pi's tools that edit files from the request, after every other selection (MCP tools too).
---   Only the last `--exclude-tools` counts (args.js assigns it), so the user's are merged into
---   duet's one. A fork then has other tools than the original's, and so misses its prompt cache.
---   bash stays, and can still write. A pi before 0.77.0 has no flag for it: only the prompt says
---   not to edit.
--- - A `--` in `args` ends pi's options (args.js: every word after it is a message or a file): each
---   flag duet adds (the fork, the exclusion, the system prompt, the extension, the skills, the
---   resume) goes before the user's first `--`, at the end without one; the user's flags duet
---   leaves out or merges are looked for only before it (duet.agents.drop_flags()).
--- - The TUI: Enter submits, Shift+Enter adds a line. `@` opens a file search that inserts a plain
---   path, so a file reference is a plain path.
--- - The screen (M:read_screen, duet.agents.pi.screen; read the same from 0.84.4, checked with
---   0.84.4 and 1.10.0 in tmux): a send waits for the input box between its two rules, not the
---   blank screen of the start-up nor a dialog in the box's place (the folder trust, a selector
---   such as `/model`, an extension's select, confirm, input or custom UI); `busy`
---   (`capabilities.screen_busy`) from the working indicator in the box's top rule (0.85.0 on)
---   or on a row above it (before), so a busy no report ends (Esc mid-turn, an `input` another
---   extension handles) ends once the screen shows no work. Limits: an extension that hides the
---   indicator, or shows it above the box with spinner frames of its own, reads as not working;
---   an input whose last line reads as a key hint reads as a dialog; a dialog without such a
---   hint as its last line reads as the input box.
--- - Status (|duet-status|): the same extension subscribes (`pi.on`) to `input` (busy: a prompt
---   taken, before pi expands it), `agent_settled` (0.80.4, the run's last event: done, or idle
---   when `event.aborted`, 1.1.0: the user pressed Esc), `ui_prompt_start` and `ui_prompt_end`
---   (0.84.4, around an extension's `ctx.ui.select`/`confirm`/`input`/`editor`/`custom`, nested
---   ones coalesced: needs you, then busy while `ctx.isIdle()` is false or a prompt taken has
---   not settled yet (another extension's `input` or `before_agent_start` may ask before the run
---   starts), else idle) and `session_start` (idle). On each it runs duet's hook command (`hooks`, one JSON line) with
---   duet's own payload as its last argument, `{ hook_event_name, session_id, idle, aborted?,
---   reason?, kind?, empty? }` (`ctx.sessionManager.getSessionId()`, `ctx.isIdle()`; `empty` at
---   `session_start`: no user or assistant message in `getEntries()`; no prompt text):
---   `child_process.spawn`, detached, stdio ignored, unref'd, errors swallowed, so pi never waits
---   for it or fails with it (`pi.exec` would await it). The handler first takes
---   `process.hrtime.bigint()` (libuv's monotonic clock, as `vim.uv.hrtime()`) and gives it in
---   that child's environment only, as `DUET_HOOK_TIME` (bridge/hook_time.lua), so two events
---   whose hook processes boot in the other order still end in the later one's status. The
---   hooks are left out of a pi before 0.84.4 (M.STATUS_VERSION, from `pi --version`), kept
---   when the version is unknown (CHANGELOG 0.80.4, 0.84.4, 1.1.0); a pi before 1.1.0 has no
---   `aborted`, so its Esc reads as done. pi asks no permission itself: needs you comes only
---   from an extension's dialog. An `input` another extension handles (`action: "handled"`)
---   starts no run, and the end of a dialog reads busy until a run settles: the screen ends such a busy (above). No plan review (pi has no
---   plan mode).
--- - Typed placeholders (|duet-context-typed|, `capabilities.prompt_hook`): the extension also
---   subscribes to `before_agent_start` (fired after `input` and its expansion, before the run;
---   its handler is awaited, and a returned `message` is added to the run after the prompt, stored
---   in the session and sent to the model). For a user prompt only (`event.messageType` "user",
---   1.2.0; an earlier pi fires it for user prompts only and has no field) whose `event.prompt`
---   has a `{word}` (bridge/hook.lua's check), it runs duet's hook command `prompt_context` with
---   duet's payload `{ hook_event_name, session_id, prompt }` on its stdin (not an argument: a
---   long prompt could pass the system's limit on one) and waits for it, at most the hook's
---   `timeout_s`, then kills it. Its stdout, on exit 0, is M:prompt_context()'s JSON: the
---   extension returns its `message` (`customType` "duet", `display` false: pi's default renderer
---   would print the whole context, a long selection too, in the transcript) and nothing else.
---   A failure, a timeout or no output returns nothing: the prompt runs as it is. No version
---   gate: `before_agent_start` has had `prompt` and an injected `message` since 0.31 (CHANGELOG).

local screen = require("duet.agents.pi.screen")
local utf8 = require("duet.utf8")

local M = {}

M.name = "pi"
M.cmd = { "pi" }
-- duet.launch runs `pi --version` once and gives its output as `spec.version`: the status hooks
-- are left out of a pi that does not have their events.
M.version_args = { "--version" }
M.capabilities = {
  mcp = true,
  plan_hook = false,
  system_prompt = true,
  skills = true,
  status = { "busy", "done", "needs_you", "idle" },
  screen_busy = true,
  fork = true,
  resume = true,
  read_only = true,
  prompt_hook = true,
}

-- The pi events the extension runs each duet hook on (see M:read_status). No matchers.
---@type table<string, duet.HookEvent[]>
M.hook_events = {
  status = {
    { event = "input" },
    { event = "agent_settled" },
    { event = "ui_prompt_start" },
    { event = "ui_prompt_end" },
    { event = "session_start" },
  },
  prompt_context = { { event = "before_agent_start" } },
}

-- The first pi with built-in MCP support and `registerMcpServer`.
M.MCP_VERSION = "0.99.0"
-- The first pi with every event of the hook `status` (`ui_prompt_start` and `ui_prompt_end`).
M.STATUS_VERSION = "0.84.4"
-- The first pi with `--fork <id>`.
M.FORK_VERSION = "0.60.0"
-- The first pi with `--exclude-tools`.
M.READ_ONLY_VERSION = "0.77.0"
-- pi's tools that edit files, which a read-only session excludes.
M.EDIT_TOOLS = { "edit", "write" }
-- What `pi --version` may print before its version, on the version's line.
local VERSION_PREFIX = "pi "

-- Under the run dir: the system prompt, the extension that registers duet's MCP server and runs
-- its status and prompt hooks, and the skills, one directory each.
M.SYSTEM_PROMPT_FILE = "system-prompt.md"
M.EXTENSION_FILE = "pi/duet.ts"
M.SKILLS_DIR = "skills"

-- What the server tells pi of itself (its tool search ranks the server's tools by it).
local DESCRIPTION = "duet.nvim: the Neovim this pi runs in: open files, show documents, ask for reviews"

-- What the extension says, at the session's start, in a pi without registerMcpServer.
local NO_MCP = "duet: this pi has no MCP support (0.99 or later has it): duet's tools are off"

---The JSON text of `value`, a JavaScript literal too. A string in it that is not valid UTF-8
---(which JSON text must be) is refused rather than repaired: it throws, and duet.launch reports it.
---@param value any
---@return string
local function json(value)
  local bad = utf8.find_invalid(value)
  if bad then
    error(
      ("pi: cannot write %s: '%s' is not valid UTF-8, which it must be"):format(M.EXTENSION_FILE, utf8.repair(bad)),
      0
    )
  end
  return vim.json.encode(value)
end

---The MCP server's config for `pi.registerMcpServer`: duet's bridge as a stdio server, its tools
---declared to the model (`direct`), and `tool_timeout_ms` as its timeout in seconds, exact.
---Pure.
---@param spec duet.LaunchSpec
---@return table
function M.server_config(spec)
  local mcp = assert(spec.mcp, "pi: no mcp in the spec")
  local env = mcp.env or {}
  return {
    command = mcp.command[1],
    args = vim.list_slice(mcp.command, 2),
    -- An object even when empty: `[]` is not one.
    env = next(env) == nil and vim.empty_dict() or vim.deepcopy(env),
    exposure = "direct",
    timeout = spec.tool_timeout_ms and spec.tool_timeout_ms / 1000 or nil,
    description = DESCRIPTION,
  }
end

---Whether the pi whose `--version` printed `version` has the events of the hook `status`: not
---when the version parses and is before M.STATUS_VERSION; yes when it is unknown or does not parse.
---@param version string|nil what `pi --version` printed (`spec.version`)
---@return boolean
local function runs_status(version)
  return require("duet.agents").version_at_least(version, M.STATUS_VERSION, VERSION_PREFIX)
end

---The hooks of the spec the extension runs, `{ event, command }` each, in the spec's order: the
---hook `status`'s, when this pi has its events (runs_status()). Pure.
---@param spec duet.LaunchSpec
---@return { event: string, command: string[] }[]
local function extension_hooks(spec)
  local out = {}
  if not runs_status(spec.version) then
    return out
  end
  for _, hook in ipairs(spec.hooks or {}) do
    if hook.name == "status" then
      out[#out + 1] = { event = hook.event, command = vim.deepcopy(hook.command) }
    end
  end
  return out
end

-- How long the extension waits for the hook `prompt_context` without the spec's `timeout_s`.
local PROMPT_TIMEOUT_S = 5

---The prompt hooks of the spec the extension runs, `{ event, command, timeout_ms }` each, in the
---spec's order: the hook `prompt_context`'s. Pure.
---@param spec duet.LaunchSpec
---@return { event: string, command: string[], timeout_ms: integer }[]
local function extension_prompt_hooks(spec)
  local out = {}
  for _, hook in ipairs(spec.hooks or {}) do
    if hook.name == "prompt_context" then
      out[#out + 1] = {
        event = hook.event,
        command = vim.deepcopy(hook.command),
        timeout_ms = (hook.timeout_s or PROMPT_TIMEOUT_S) * 1000,
      }
    end
  end
  return out
end

-- The extension's prompt part: run a hook command with the payload on its stdin and wait for its
-- answer (see the header).
local ASK = {
  "",
  "// Run duet's prompt hook command with the payload on its stdin and wait for it, at most",
  "// `timeout` ms (then it is killed): its stdout when it exits 0, else undefined. Never rejects.",
  "function ask(command, payload, timeout) {",
  "  return new Promise((resolve) => {",
  '    let out = "";',
  "    let done = false;",
  "    let timer;",
  "    let child;",
  "    const finish = (value) => {",
  "      if (done) return;",
  "      done = true;",
  "      clearTimeout(timer);",
  "      resolve(value);",
  "    };",
  "    try {",
  "      child = spawn(command[0], command.slice(1), {",
  '        stdio: ["pipe", "pipe", "ignore"],',
  "        windowsHide: true,",
  "      });",
  "    } catch {",
  "      finish(undefined);",
  "      return;",
  "    }",
  "    timer = setTimeout(() => {",
  "      try {",
  '        child.kill("SIGKILL");',
  "      } catch {}",
  "      finish(undefined);",
  "    }, timeout);",
  '    child.on("error", () => finish(undefined));',
  '    child.on("close", (code) => finish(code === 0 ? out : undefined));',
  '    child.stdout.setEncoding("utf8");',
  '    child.stdout.on("data", (chunk) => {',
  "      out += chunk;",
  "    });",
  '    child.stdin.on("error", () => {});',
  "    child.stdin.end(JSON.stringify(payload));",
  "  });",
  "}",
  "",
  "// What before_agent_start returns for a prompt hook's stdout: its message, nothing else.",
  "function injected(stdout) {",
  "  try {",
  "    const out = JSON.parse(stdout);",
  '    if (out && typeof out.message === "object" && out.message !== null) return { message: out.message };',
  "  } catch {}",
  "  return undefined;",
  "}",
  "",
  "// The handler of a prompt hook: a user prompt with a {word} in it asks duet.",
  "function prompt_handler(hook) {",
  "  return async (event, ctx) => {",
  '    if (!event || (event.messageType !== undefined && event.messageType !== "user")) return undefined;',
  "    const prompt = event.prompt;",
  '    if (typeof prompt !== "string" || !/\\{[A-Za-z0-9_]+\\}/.test(prompt)) return undefined;',
  "    const payload = { hook_event_name: hook.event };",
  "    try {",
  "      payload.session_id = ctx.sessionManager.getSessionId();",
  "    } catch {}",
  "    payload.prompt = prompt;",
  "    const stdout = await ask(hook.command, payload, hook.timeout_ms);",
  "    return stdout ? injected(stdout) : undefined;",
  "  };",
  "}",
}

-- The extension's status part: run a hook command in the background with duet's payload of the
-- event as its last argument (see the header).
local REPORT = {
  "",
  "// Run duet's hook command with the payload as its last argument, in the background: pi never",
  "// waits for it, and nothing it does reaches pi. `at`, when the event fired (process.hrtime: the",
  "// editor's clock), goes in this child's environment only, so the editor orders the reports by",
  "// their events, not by when each hook process started.",
  "function report(command, payload, at) {",
  "  try {",
  "    const child = spawn(command[0], [...command.slice(1), JSON.stringify(payload)], {",
  "      env: { ...process.env, DUET_HOOK_TIME: String(at) },",
  "      detached: true,",
  '      stdio: "ignore",',
  "      windowsHide: true,",
  "    });",
  '    child.on("error", () => {});',
  "    child.unref();",
  "  } catch {}",
  "}",
  "",
  "// A prompt taken (input) whose run has not settled: pi is idle until the run starts, while",
  "// another extension's input or before_agent_start handler may still ask the user something.",
  "let pending = false;",
  "",
  "// duet's payload of a pi event: no prompt text; each field on its own, so a missing API leaves",
  "// out only its field. `idle`: pi runs nothing and has no prompt pending.",
  "function payload(name, event, ctx) {",
  '  if (name === "input") pending = true;',
  '  else if (name === "agent_settled" || name === "session_start") pending = false;',
  "  const out = { hook_event_name: name };",
  "  try {",
  "    out.session_id = ctx.sessionManager.getSessionId();",
  "  } catch {}",
  "  let idle;",
  "  try {",
  "    idle = ctx.isIdle();",
  "  } catch {}",
  "  if (pending) idle = false;",
  '  if (typeof idle === "boolean") out.idle = idle;',
  "  // A session with no user or assistant message yet: pi has saved no file of it to fork.",
  '  if (name === "session_start") {',
  "    try {",
  "      out.empty = !ctx.sessionManager.getEntries().some((entry) =>",
  '        entry.type === "message" && (entry.message.role === "user" || entry.message.role === "assistant"));',
  "    } catch {}",
  "  }",
  '  for (const key of ["aborted", "reason", "kind"]) {',
  "    if (event && event[key] !== undefined) out[key] = event[key];",
  "  }",
  "  return out;",
  "}",
}

---The source of the extension: plain JavaScript (pi loads `.ts` through jiti) that runs duet's
---hook commands on pi's events (with status hooks: one JSON line, `const hooks = <json>;`, of
---`{ event, command }`; with the prompt hook: one JSON line, `const prompt_hooks = <json>;`, of
---`{ event, command, timeout_ms }`) and registers duet's MCP server (with `spec.mcp`: the server's
---config one JSON line, `const server = <json>;`). Pure. Throws for a value that is not valid UTF-8.
---@param spec duet.LaunchSpec
---@return string
function M.extension_source(spec)
  local hooks = extension_hooks(spec)
  local prompt_hooks = extension_prompt_hooks(spec)
  local lines = { "// duet.nvim: duet's MCP server and agent status, for this pi session only. Written by duet." }
  if #hooks > 0 or #prompt_hooks > 0 then
    vim.list_extend(lines, { 'import { spawn } from "node:child_process";', "" })
  end
  if #hooks > 0 then
    lines[#lines + 1] = "const hooks = " .. json(hooks) .. ";"
  end
  if #prompt_hooks > 0 then
    lines[#lines + 1] = "const prompt_hooks = " .. json(prompt_hooks) .. ";"
  end
  if spec.mcp then
    vim.list_extend(lines, {
      "const name = " .. json(spec.mcp.name) .. ";",
      "const server = " .. json(M.server_config(spec)) .. ";",
    })
  end
  if #hooks > 0 then
    vim.list_extend(lines, REPORT)
  end
  if #prompt_hooks > 0 then
    vim.list_extend(lines, ASK)
  end
  vim.list_extend(lines, { "", "export default function (pi) {" })
  if #hooks > 0 then
    vim.list_extend(lines, {
      "  for (const hook of hooks) {",
      "    pi.on(hook.event, (event, ctx) => {",
      "      const at = process.hrtime.bigint();",
      "      report(hook.command, payload(hook.event, event, ctx), at);",
      "    });",
      "  }",
    })
  end
  if #prompt_hooks > 0 then
    vim.list_extend(lines, {
      "  for (const hook of prompt_hooks) {",
      "    pi.on(hook.event, prompt_handler(hook));",
      "  }",
    })
  end
  if spec.mcp then
    vim.list_extend(lines, {
      '  if (typeof pi.registerMcpServer !== "function") {',
      '    pi.on("session_start", (_event, ctx) => {',
      "      ctx.ui.notify(" .. json(NO_MCP) .. ', "warning");',
      "    });",
      "    return;",
      "  }",
      "  pi.registerMcpServer(name, server);",
    })
  end
  vim.list_extend(lines, { "}", "" })
  return table.concat(lines, "\n")
end

-- The user's flags `--fork` exits with, which a fork leaves out.
---@type table<string, duet.agents.FlagKind>
local FORK_CONFLICTS = {
  ["--continue"] = "switch",
  ["-c"] = "switch",
  ["--resume"] = "switch",
  ["-r"] = "switch",
  ["--session"] = "value",
  ["--session-id"] = "value",
}

-- The user's flags a side session leaves out of `args`: FORK_CONFLICTS and `--fork`.
---@type table<string, duet.agents.FlagKind>
local SIDE_FLAGS = vim.tbl_extend("error", FORK_CONFLICTS, { ["--fork"] = "value" })

-- The user's flags of the tools a read-only session excludes, which it merges into its own.
---@type table<string, duet.agents.FlagKind>
local EXCLUDE_FLAGS = { ["--exclude-tools"] = "value", ["-xt"] = "value" }

---The words of `args` before their first `--` (pi's options; every word from it on is a message or
---a file), all of them without one; a new list. Pure.
---@param args string[]
---@return string[]
local function options(args)
  local dashes = (vim.iter(ipairs(args)):find(function(_, word)
    return word == "--"
  end)) or (#args + 1)
  return vim.list_slice(args, 1, dashes - 1)
end

-- The user's flags that continue the most recent session, which a restart resumes by id instead
-- (`spec.resume`).
---@type table<string, duet.agents.FlagKind>
M.CONTINUE_FLAGS = { ["--continue"] = "switch", ["-c"] = "switch" }

---`args` with `--session <id>` (`spec.resume`) in place of M.CONTINUE_FLAGS, before their `--`
---(every word after it is positional, kept), when `args` have one of them before it; else `args`
---as they are (also with `--no-session` before it: pi saved no session of the main one, and the
---user's `-c` and `--no-session` start fresh). Pure.
---@param spec duet.LaunchSpec
---@param args string[] the user's
---@return string[]
local function resume_args(spec, args)
  if not spec.resume or spec.fork or spec.side then
    return args
  end
  local agents = require("duet.agents")
  local kept = agents.drop_flags(args, M.CONTINUE_FLAGS)
  if #kept == #args or vim.list_contains(options(args), "--no-session") then
    return args
  end
  return agents.insert_flags(kept, { "--session", spec.resume })
end

---The flags of a fork of `spec.fork`, and `args` without those it conflicts with; or why there is
---none (no flags then; nil when `spec.fork` is not set). Pure.
---@param spec duet.LaunchSpec
---@param args string[] the user's
---@return string[] args
---@return string[] flags
---@return string|nil fork_off
local function fork_flags(spec, args)
  if not spec.fork then
    return args, {}, nil
  end
  if not require("duet.agents").version_at_least(spec.version, M.FORK_VERSION, VERSION_PREFIX) then
    local version = M.parse_version(spec.version or "")
    return args, {}, ("pi %s has no --fork (it needs %s)"):format(version, M.FORK_VERSION)
  end
  if vim.list_contains(options(args), "--no-session") then
    return args, {}, "agents.pi.args pass --no-session: no session of the main one is saved"
  end
  return require("duet.agents").drop_flags(args, FORK_CONFLICTS), { "--fork", spec.fork }, nil
end

---The flags of a read-only session (one `--exclude-tools`: M.EDIT_TOOLS, then the user's last list
---before their `--`), and `args` without the user's `--exclude-tools` and `-xt` before it: pi takes
---only the last one. None before M.READ_ONLY_VERSION. Pure.
---@param spec duet.LaunchSpec
---@param args string[] the user's
---@return string[] args
---@return string[] flags
local function read_only_flags(spec, args)
  local agents = require("duet.agents")
  if not spec.read_only or not agents.version_at_least(spec.version, M.READ_ONLY_VERSION, VERSION_PREFIX) then
    return args, {}
  end
  local words, last, i = options(args), nil, 1
  while i <= #words do
    if EXCLUDE_FLAGS[words[i]] then
      last = words[i + 1] or last
      i = i + 1
    end
    i = i + 1
  end
  local tools, seen = {}, {}
  local function add(name)
    name = vim.trim(name)
    if name ~= "" and not seen[name] then
      seen[name] = true
      tools[#tools + 1] = name
    end
  end
  for _, name in ipairs(M.EDIT_TOOLS) do
    add(name)
  end
  for name in (last or ""):gmatch("[^,]+") do
    add(name)
  end
  return agents.drop_flags(args, EXCLUDE_FLAGS), { "--exclude-tools", table.concat(tools, ",") }
end

---Build the command line, environment and files for a session. Pure: no I/O.
---@param spec duet.LaunchSpec
---@return duet.LaunchPlan
function M:launch(spec)
  vim.validate("spec", spec, "table")
  vim.validate("spec.run_dir", spec.run_dir, "string")
  local agents = require("duet.agents")
  -- The user's args (without what a fork or read-only replaces), then the fork, the exclusions and
  -- duet's other flags, all before the user's first `--` (`flags`, inserted at the end).
  local args = vim.deepcopy(self.args or {})
  if spec.side then
    args = agents.drop_flags(args, SIDE_FLAGS)
  end
  local fork, fork_off
  args, fork, fork_off = fork_flags(spec, args)
  args = resume_args(spec, args)
  local excluded
  args, excluded = read_only_flags(spec, args)
  local flags = vim.list_extend(vim.list_extend({}, fork), excluded)
  local env = vim.tbl_extend("force", {}, self.env or {})
  local files = {}

  local function add_file(name, content)
    local path = vim.fs.joinpath(spec.run_dir, name)
    files[#files + 1] = { path = path, content = content }
    return path
  end

  if spec.system_prompt then
    vim.list_extend(flags, { "--append-system-prompt", add_file(M.SYSTEM_PROMPT_FILE, spec.system_prompt) })
  end
  if spec.mcp or #extension_hooks(spec) > 0 or #extension_prompt_hooks(spec) > 0 then
    vim.list_extend(flags, { "-e", add_file(M.EXTENSION_FILE, M.extension_source(spec)) })
  end
  for _, skill in ipairs(spec.skills or {}) do
    local dir = ("%s/%s"):format(M.SKILLS_DIR, skill.name)
    add_file(dir .. "/SKILL.md", agents.skill_file("pi", M.SKILLS_DIR, skill))
    vim.list_extend(flags, { "--skill", vim.fs.joinpath(spec.run_dir, dir) })
  end
  local argv = vim.list_extend(vim.deepcopy(self.cmd), agents.insert_flags(args, flags))
  return { argv = argv, env = env, files = files, fork_off = fork_off }
end

---Refer to a file in a prompt: `path`, `path (line 10)` or `path (lines 10-20)`. No `@`: in pi's
---input it opens a file search, which inserts a plain path.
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

---The TUI's state on its screen, in one read: ready while its input box is live (see
---duet.agents.pi.screen); not ready while it starts up or shows a dialog in the box's place,
---with the reason. `input` is the box's rows as shown; `busy` (a ready screen only) whether the
---box's top rule holds the working indicator.
---@param lines string[] the terminal's screen
---@return duet.ScreenState
function M:read_screen(lines)
  local parsed = screen.parse(lines)
  if not parsed.top then
    return { ready = false, reason = parsed.reason }
  end
  return { ready = true, input = screen.input(lines, parsed), busy = screen.busy(lines, parsed) }
end

---The prompt in duet's payload of `before_agent_start` (see the header): its `prompt`, as the user
---typed it (after pi's expansion of a template or skill). Pure.
---@param payload any the hook's input
---@return string|nil text
---@return string|nil err "prompt: …"
function M:read_prompt(payload)
  local prompt = type(payload) == "table" and payload.prompt or nil
  if type(prompt) ~= "string" then
    return nil, "prompt: no prompt in the payload"
  end
  return prompt
end

-- The `customType` of the message the extension injects with the placeholders' context.
M.CUSTOM_TYPE = "duet"

---The hook `prompt_context`'s answer adding `text` to the prompt: one line of JSON on stdout,
---`{ message = { customType, content, display } }`, the message the extension returns from
---`before_agent_start` (hidden in the transcript: `display` false; see the header).
---@param text string
---@return duet.broker.HookResult
function M:prompt_context(text)
  local message = { customType = M.CUSTOM_TYPE, content = utf8.repair(text), display = false }
  return { exit_code = 0, stdout = utf8.encode({ message = message }) }
end

-- The status event of each pi event the hook `status` runs on; ui_prompt_end's depends on the run.
local EVENT_STATUS = {
  input = "busy",
  ui_prompt_start = "needs_you",
  session_start = "idle",
}

---The status event in duet's payload of a pi event (see the header): its `hook_event_name`. An
---aborted `agent_settled` (the user pressed Esc) is idle, another done; a `ui_prompt_end` is busy
---when pi is not idle (a run goes on, or a prompt waits for its run), idle when it is, and nothing
---when the payload cannot say. Pure.
---@param payload any the hook's last argument
---@return duet.StatusEvent|nil
---@return string|nil err "status: …"
function M:read_status(payload)
  if type(payload) ~= "table" then
    return nil, "status: the payload is not an object"
  end
  local name = payload.hook_event_name
  if name == "agent_settled" then
    return payload.aborted == true and "idle" or "done"
  end
  if name == "ui_prompt_end" then
    if payload.idle == false then
      return "busy"
    elseif payload.idle == true then
      return "idle"
    end
    return nil, "status: ui_prompt_end without idle: no status"
  end
  local event = EVENT_STATUS[name]
  if not event then
    return nil, ("status: no status for the pi event %s"):format(vim.inspect(name ~= vim.NIL and name or nil))
  end
  return event
end

---The session id in duet's payload of a pi event: `session_id`, nil without one; and whether the
---session has no message yet (`session_start`'s `empty`), so pi has saved nothing to fork. Pure.
---@param payload any the hook's last argument
---@return string|nil id
---@return boolean|nil empty
function M:read_conversation(payload)
  if type(payload) ~= "table" then
    return nil
  end
  local id = payload.session_id
  if type(id) == "string" and id ~= "" then
    return id, payload.empty == true
  end
  return nil
end

---The version in what `pi --version` printed (`1.10.0`): agents.parse_version()'s, after the
---prefix `pi ` when it has one. Pure.
---@param output string
---@return string|nil
function M.parse_version(output)
  return require("duet.agents").parse_version(output, VERSION_PREFIX)
end

---Report the CLI version: the whole `cmd` (a wrapper such as `npx …` reports the agent's) plus
---`--version`, with a short timeout, in the environment a session's agent gets (the editor's, with
---`env`). A version before M.MCP_VERSION is a warning: it has no MCP support, so no duet tools;
---one before M.STATUS_VERSION too: no agent status.
function M:health()
  local probed = require("duet.agents.probe").new(self):version()
  if not probed.out then
    return
  end
  local version = M.parse_version(probed.out)
  if not version then
    vim.health.warn(probed.label .. " printed no version")
    return
  end
  vim.health.ok("pi version: " .. version)
  local parsed = vim.version.parse(version)
  if parsed and vim.version.lt(parsed, M.MCP_VERSION) then
    vim.health.warn(
      ("pi %s has no MCP support: duet's tools are off in its sessions (it needs %s)"):format(version, M.MCP_VERSION),
      { "Update pi (`pi update`)" }
    )
  end
  if parsed and vim.version.lt(parsed, M.STATUS_VERSION) then
    vim.health.warn(
      ("pi %s reports no agent status: duet leaves its status hooks out (it needs %s)"):format(
        version,
        M.STATUS_VERSION
      ),
      { "Update pi (`pi update`)" }
    )
  end
end

return M
