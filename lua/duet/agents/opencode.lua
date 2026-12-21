---@brief opencode adapter.
--- Maps a duet.LaunchSpec to opencode's environment: duet's MCP server and the file of its system
--- prompt go in `OPENCODE_CONFIG_CONTENT`, a config given inline for one run, so duet never touches
--- `~/.config/opencode/` or a project's `opencode.json`.
--- From opencode's docs (https://opencode.ai/docs/config, https://opencode.ai/docs/mcp-servers,
--- https://opencode.ai/docs/rules) and source (github.com/sst/opencode, v1.19.6 and v2 dev):
--- - Two products ship a binary `opencode`: v1 (`opencode-ai`, `--version` prints `1.19.6`) and v2
---   (`@opencode/cli`, `opencode v2.5.1`, maybe with colour escapes). Both read what follows.
--- - `OPENCODE_CONFIG_CONTENT`: a config (JSON) that ranks above the user's and the project's (only an
---   administrator's managed config is above it). Configs are merged: `instructions` lists are
---   joined, MCP servers are keyed by name, and a later one replaces an earlier one of that name.
---   A value the user gives in `agents.opencode.env` is merged with duet's here (M.config_content).
--- - MCP server: `mcp.<name> = { type = "local", command = [...], environment = {...}, enabled =
---   true, timeout = <ms> }`. v1 waits 60 s for a tool call unless `timeout` is set (it applies to
---   connect, list and call); v2 takes a number as its start-up, list and call timeout.
--- - `instructions`: files added to the system prompt; absolute paths work, a missing file is skipped.
--- - The TUI: bracketed paste goes into its input (several lines shown as `[Pasted ~N lines]`), Enter
---   submits. `@` opens a fuzzy file search, and a pasted `@path` stays text, so a file reference
---   is a plain path.
--- - Skills (source at tags v1.19.6 and v2.5.1 of github.com/anomalyco/opencode): duet writes each
---   as `skills/<name>/SKILL.md` in the run dir and names that dir in the config's `skills`, in the
---   shape of the product that runs, told apart by `--version` (spec.version, M.product): v1 takes
---   `skills = { paths = [...], urls = [...] }` from 1.1.43 (packages/core/src/v1/config/skills.ts;
---   another shape is a fatal config error before 1.18.24), v2 a list of paths or URLs
---   (packages/schema/src/config.ts). Each path is scanned for `**/SKILL.md`. A v1 older than
---   1.1.43, or a version of neither (a major other than 1 or 2, or none duet can read), gets no
---   skills (logged). v1 merges configs with arrays replaced, only `instructions` joined (packages/opencode/src/config/config.ts), so duet's
---   `skills.paths` replaces one in the user's global or project opencode.json (opencode's default
---   skill dirs still load), and health warns about each such file (M.config_files: the files v1
---   reads, config.ts and paths.ts; JSONC, duet.agents.opencode.jsonc); a `skills` the user gives
---   in `agents.opencode.env` duet merges itself.
---   v2 joins the lists. Both list the skills in `/skills` (v1 1.19.6 makes them no slash commands).
--- - No plan hook: no plan review (v1's `plan_exit` is experimental, v2 has none).
--- - v2 runs with `--standalone` (M.STANDALONE_FLAG, a global flag from v2.0.0: "a private server
---   instead of the background service"), right after `cmd`. Without it v2's TUI attaches to a
---   shared background server (`opencode serve --service`), started if none runs, which reads
---   `OPENCODE_CONFIG_CONTENT` from its own environment at its start
---   (packages/cli/src/server-process.ts): duet's config (MCP server, prompt, skills, plugin) would
---   not reach the session. Not added when the user's `cmd` or `args` give `--standalone` or
---   `--server` (the two cannot be combined); with `--server` none of duet's config reaches the
---   agent (health warns). Nor added when the version tells neither product (a v1 may take no such
---   flag): a v2 whose `--version` duet cannot read then gets none of duet's config, and health
---   warns of it, advising `--standalone` in `args`.
--- - Status (|duet-status|), v1 from 1.1.1 and any v2, through a plugin of duet's that runs the
---   status hook. v1 (checked against the source of opencode-ai
---   1.19.6, packages/opencode/src/plugin/ and src/session/, and its binary with a plugin that
---   dumped every event): v1 has no hook commands, but loads plugins, JS modules named in the
---   config's `plugin` list (a path or a `file://` URL, `.js`/`.ts`, nothing installed;
---   packages/opencode/src/plugin/shared.ts). duet writes one, `plugin/duet-nvim-status.js` in
---   the run dir (M.PLUGIN_FILE, a name unlikely to be a user's plugin's, should an opencode
---   dedupe by file name; M.plugin_source; no `package.json` may sit in its dir), and names its
---   `file://` URL last in `plugin`. Lists are joined across configs and deduped (1.19.6:
---   a `file://` one by its whole URL, config/plugin.ts deduplicatePluginOrigins): a bare path
---   inline is not made a URL (a config file's is), so the same file would load twice. Any plugin
---   listed makes opencode's start wait for its background install of `@opencode-ai/plugin` in
---   each config dir (config/config.ts, `npmSvc.install`; plugin/index.ts:184,
---   `config.waitForDependencies()`): a first start, or one offline, is slower. Every export of
---   the module is taken for a plugin function, so it has one export. Its `event` hook gets each
---   bus event
---   `{ id, type, properties }`, unawaited; the plugin runs the status hook's command
---   (`node:child_process` spawn, detached, the event's JSON on stdin), one at a time in the
---   events' order (a queue; the handler never waits), each killed after its `timeout_s`, for:
---   `session.status` (`{ sessionID, status = { type = busy|retry|idle } }`: busy repeats per
---   step, each sent but one queued behind a waiting one alike; idle once at the turn's end;
---   `session.idle` is a deprecated duplicate, not sent), `permission.asked` (from 1.1.1; before
---   it `permission.updated`) and `permission.replied` (`reply = once|always|reject`),
---   `question.asked`, `question.replied`, `question.rejected` (from 1.1.10). opencode has no
---   session event at start-up: the plugin sends its own `duet.started` once it loads (idle),
---   once per process: its state (the flag, the queue) is the module's, as opencode may call the
---   export again for a new instance (e.g. an instance reload mid-turn: a second would be a false
---   idle).
---   A subagent (the task tool) runs in a session of its own whose `session.created` /
---   `session.updated` `info.parentID` names its parent: the plugin drops its `session.status`
---   (its idle would end the parent's turn while that stays busy) and sends its permissions and
---   questions. An interrupt (Esc) gives `session.error` (MessageAbortedError) then idle: done.
---   v2 (checked against the source of @opencode/cli at tag v2.5.1 of github.com/anomalyco/opencode,
---   packages/schema/src/config/plugin.ts, packages/core/src/config/plugin/source.ts,
---   packages/core/src/plugin/module.ts, packages/plugin/src/promise/adapter.ts, and its binary
---   with a plugin that dumped every event; the events are in every tag from v2.0.0 to v2.4.0)
---   loads the plugins named in the config's `plugins` (a path or `{ package, options }`; an
---   absolute path must be a directory, whose `server` or else `index` module it loads, nothing
---   installed; the lists of all configs are joined, keyed by target). duet writes
---   `plugins/duet-nvim-status/index.js` in the run dir (M.PLUGIN_DIR_V2, no `package.json`) and
---   names the directory last in `plugins`; the user's `plugin` (v1's, which v2 reads too) is
---   left as it is. The module's default export is the plugin, `{ id, setup }` (M.PLUGIN_ID; of
---   two plugins with one id, the first is kept): `setup` subscribes to the events it reports
---   (`ctx.event.subscribe({ types })`, each `{ id, type, data }`) on every call, since an
---   instance's subscription may end with it, and an event two subscriptions see is sent once
---   (by its `id`); `duet.started` once per process, as v1's. The same queue sends them. v2 has
---   no `session.status`: `session.execution.started` (busy), `.succeeded`, `.failed` and
---   `.interrupted` (`reason = user|shutdown|superseded|inactivity`; after superseded a new
---   execution follows, so the plugin drops it: queued, it would take the place of that one's
---   end) end a turn; `permission.asked`, `permission.replied`, and `form.created`
---   (a question: `data.form`), `form.replied`, `form.cancelled` (an `.interrupted` follows). A
---   subagent's `session.created` names a `parentID`: the plugin drops its executions. A subagent
---   session made in an earlier process (the `subagent` tool continues one by its `sessionID`,
---   core/src/tool/plugin/subagent.ts; seen with 2.5.1 in a session started with `-s`) has no
---   `session.created` in this one, and the
---   executions carry only `sessionID`: for a session it saw no `session.created` of, the plugin
---   asks opencode for its parent once (`ctx.session.get({ sessionID })`, the session's info with
---   `parentID` when it has one; in every tag from v2.0.0), each event routed after the one
---   before so the order holds; a lookup that fails or outlasts M.PARENT_LOOKUP_MS takes the
---   session for the main one for that event (the status as before); a late answer still counts,
---   and the session is asked again only once its lookup has ended. Its
---   session and permission hooks (`ctx.session.hook`, `ctx.permission.hook`) are awaited by
---   opencode, so the status uses none; only the typed placeholders use one (below), bounded by
---   the hook's timeout.
---   A v1 older than 1.1.1, or a version duet cannot read, gets no plugin, so no status (the
---   hook's `spec.hooks` go unused).
--- - Typed placeholders (|duet-context-typed|), v2 only: the same plugin registers v2's session
---   hook `prompt` (`ctx.session.hook("prompt", cb)`, a Registration with `dispose()`;
---   packages/plugin/src/promise/session.ts `SessionHooks.prompt`, `{ sessionID, messageID, prompt:
---   { text, files?, agents?, skills? }, metadata?, delivery }`, in every tag from v2.0.0 to
---   v2.6.7) when the spec has the hook `prompt_context`. Core runs it for `session.prompt` (a
---   typed prompt, and text duet pastes; not synthetic, shell or compaction prompts) and awaits it
---   before it takes the prompt (packages/core/src/session/prompt.ts `prepare`), with no timeout of
---   its own, and a hook may not fail (plugin/hooks.ts): the callback never throws, and gives up
---   after the hook's `timeout_s`. It runs the hook's command for a text with a `{word}` and
---   appends what it prints to `prompt.text` after a blank line. A subagent's prompt (the
---   `subagent` tool's `sessions.prompt` runs the hook too, core/src/tool/plugin/subagent.ts at
---   v2.6.7) is left alone: its session is told apart as for the turn events (one lookup of its
---   parent, shared by every caller while it is out; a session opencode cannot say the parent of
---   in time is the main one, so its prompt gets the context). The hook runs once per
---   `messageID`, and a text that ends with its answer already (a second instance's
---   registration saw the same prompt) gets it no second time; the `mention` offsets of the
---   prompt's files and skills point into the user's text before it, so they still match
---   (https://opencode.ai/docs/build/plugins/server). v1 (1.19.6) has no prompt hook (its
---   `chat.message` is not one): a v1, or a version duet cannot read, does not run the hook
---   (M:hook_off) and gets the system prompt's get_context line.
--- - Fork (`spec.fork`; source of opencode-ai at tag v1.19.6, packages/opencode/src/cli/cmd/tui.ts,
---   cli/tui/validate-session.ts, session/session.ts; `--fork` came in commit 84c5df19c7, first in
---   v1.1.54, M.FORK_SINCE_V1): v1's TUI takes `--session <id> --fork` (without `--session` or
---   `--continue`: "--fork requires --continue or --session"), which copies the session's messages
---   and parts under new ids into a new session ("<title> (fork #N)"); the original is untouched.
---   An unknown id exits with 1. The id (`ses_…`) is the status plugin's `session.status`
---   `sessionID` (M:read_conversation()). A side session (`spec.side`), a fork or one that starts
---   fresh, leaves the user's `-c`, `--continue`, `-s`, `--session` and `--fork` (their `=` forms
---   and negations too; v2's root takes `-c` and `-s` too) out of `args` (drop_session_flags()).
---   v2 (@opencode/cli 2.6.3, tag v2.6.3, packages/cli/src/commands/commands.ts,
---   handlers/default.ts) has no `--fork` for its TUI, only `opencode mini` and `run`, and `-s
---   <id>` of an unknown id makes a new session of that id: a v2, a v1 before 1.1.54 and a version
---   that tells neither start fresh (`fork_off`).
--- - Resume (`spec.resume`, a restart): with `-c`/`--continue` in `args` (M.CONTINUE_FLAGS), which
---   would open the most recent session, maybe a review's side conversation, duet leaves it out and
---   adds `-s`'s `--session <id>` where a fork's flags go (v1 and v2: both TUIs take it), the id the
---   status plugin gave. Without one, `args` stay as they are.
--- - Read-only (`spec.read_only`), in the config (M.config_content). v1 (permission/index.ts,
---   agent/agent.ts, config/config.ts at v1.19.6): `permission.edit = "deny"`; edit, write and
---   apply_patch all ask `edit`, and a deny of every pattern hides them from the model. The last
---   rule that matches wins (`findLast`), so the deny goes last in the user's own inline
---   `permission` (a string one becomes `{ "*": <it> }`); every object of that config keeps the
---   user's key order (duet.agents.opencode.ordered), its rules their meaning. Configs merge
---   deeply, `OPENCODE_CONFIG_CONTENT` after the global and project ones, so it wins over theirs;
---   not over an administrator's managed config, the variable `OPENCODE_PERMISSION` (merged last),
---   an agent's own `agent.<name>.permission.edit` (an agent's rules come after the top-level
---   ones), nor a `"*"` key after `edit` in the user's own config file. `--yolo` and the like
---   approve only what is not denied. v2 (@opencode/cli 2.6.3: core/src/tool.ts,
---   core/src/managed-policy.ts, permission.ts): the rule `{ action = "edit", resource = "*",
---   effect = "deny" }` last in `permissions` (hides edit, write and patch, whose action is `edit`)
---   and the policy `{ action = "tool.use", resource = "edit:*", effect = "deny" }` last in
---   `policies` (refuses each call, for every agent: an agent's own `permissions` cannot lift a
---   policy); lists of configs are joined. The shell (`bash`) can still write.
--- - The screen (M:read_screen, duet.agents.opencode.screen; v1 1.19.6 and v2 2.5.1 in tmux): a
---   send waits for the input box, not a dialog drawn over it (the command palette, the model
---   picker, v2's What's new), a permission request or a question, which replace it; `busy`
---   (`capabilities.screen_busy`) from the footer's progress bar and `esc interrupt`.

local ordered = require("duet.agents.opencode.ordered")
local screen = require("duet.agents.opencode.screen")
local utf8 = require("duet.utf8")

local util = require("duet.util")

local M = {}

M.name = "opencode"
M.cmd = { "opencode" }
-- v1 prints `1.19.6`, v2 `opencode v2.5.1`; duet.launch gives it as spec.version.
M.version_args = { "--version" }
M.capabilities = {
  mcp = true,
  plan_hook = false,
  system_prompt = true,
  skills = true,
  -- opencode v1 from 1.1.1 (M.STATUS_SINCE_V1) and any v2, through duet's plugin.
  status = { "busy", "done", "needs_you", "idle" },
  screen_busy = true,
  -- v1 from 1.1.54 (M.FORK_SINCE_V1): `--session <id> --fork`.
  fork = true,
  resume = true,
  read_only = true,
  -- v2 only, through duet's plugin (`ctx.session.hook("prompt", …)`); v1 has no prompt hook
  -- (M:hook_off()), so it gets the system prompt's get_context line.
  prompt_hook = true,
}

-- The opencode events duet's plugin sends to the hook `status` (see M:read_status), and v2's
-- session hook that runs the hook `prompt_context` (see M:read_prompt). No matchers.
---@type table<string, duet.HookEvent[]>
M.hook_events = {
  prompt_context = { { event = "prompt" } },
  status = {
    -- v1's.
    { event = "session.status" },
    { event = "question.asked" },
    { event = "question.replied" },
    { event = "question.rejected" },
    -- v2's.
    { event = "session.execution.started" },
    { event = "session.execution.succeeded" },
    { event = "session.execution.interrupted" },
    { event = "session.execution.failed" },
    { event = "form.created" },
    { event = "form.replied" },
    { event = "form.cancelled" },
    -- Both products'.
    { event = "permission.asked" },
    { event = "permission.replied" },
    -- Not opencode's: the plugin sends it once when opencode loads it (opencode has no event then).
    { event = "duet.started" },
  },
}

-- The events each product's plugin sends, of the spec's status hooks' (by the product's major).
---@type table<integer, string[]>
local PLUGIN_EVENTS = {
  [1] = {
    "session.status",
    "permission.asked",
    "permission.replied",
    "question.asked",
    "question.replied",
    "question.rejected",
    "duet.started",
  },
  [2] = {
    "session.execution.started",
    "session.execution.succeeded",
    "session.execution.interrupted",
    "session.execution.failed",
    "permission.asked",
    "permission.replied",
    "form.created",
    "form.replied",
    "form.cancelled",
    "duet.started",
  },
}

-- The variable opencode reads a config from, inline.
M.CONFIG_ENV = "OPENCODE_CONFIG_CONTENT"

-- The file in the run dir that holds duet's system prompt, named in the config's `instructions`.
M.SYSTEM_PROMPT_FILE = "system-prompt.md"

-- The directory in the run dir that holds duet's skills, one directory each, named in the
-- config's `skills`.
M.SKILLS_DIR = "skills"

-- The first opencode v1 that reads `skills`.
M.SKILLS_SINCE_V1 = "1.1.43"

-- The first opencode v1 whose TUI takes `--fork` (with `--session <id>`).
M.FORK_SINCE_V1 = "1.1.54"
M.FORK_FLAG = "--fork"

-- What a read-only session denies: v1's `permission.edit` (edit, write and apply_patch all ask
-- `edit`), and v2's permission rule and managed policy of the same tools.
M.READ_ONLY_V2_PERMISSION = { action = "edit", resource = "*", effect = "deny" }
M.READ_ONLY_V2_POLICY = { action = "tool.use", resource = "edit:*", effect = "deny" }

-- The plugin in the run dir that reports the status (M.plugin_source), named in the config's
-- `plugin`; a name unlikely to be a user's plugin's. Its dir holds no `package.json`.
M.PLUGIN_FILE = "plugin/duet-nvim-status.js"

-- The first opencode v1 with the events duet's plugin reports (`permission.asked`).
M.STATUS_SINCE_V1 = "1.1.1"

-- The directory in the run dir of the plugin that reports v2's status (M.plugin_source), named in
-- the config's `plugins`: v2 loads its `index.js`. It holds no `package.json`.
M.PLUGIN_DIR_V2 = "plugins/duet-nvim-status"

-- The id of v2's plugin: of two plugins with one id, v2 keeps the first.
M.PLUGIN_ID = "duet-nvim-status"

-- v2's flag for a private server, which takes duet's config (see the header).
M.STANDALONE_FLAG = "--standalone"

-- How long duet's plugin lets a status hook without `timeout_s` run, in seconds.
M.DEFAULT_HOOK_TIMEOUT_S = 30

-- How long v2's plugin waits for opencode to say whether a session it saw no `session.created`
-- of is a subagent's (`ctx.session.get`), in ms; past it, that event is taken for the main
-- session's.
M.PARENT_LOOKUP_MS = 1000

---Whether a decoded JSON value is an object: a table that is not a list (`{}` decodes to
---vim.empty_dict(), which is not one).
---@param value any
---@return boolean
local function is_object(value)
  return type(value) == "table" and not vim.islist(value)
end

---The user's config, decoded: the value of `agents.opencode.env.OPENCODE_CONFIG_CONTENT`, each
---object's key order kept (duet.agents.opencode.ordered). JSON null stays vim.NIL and an empty
---object vim.empty_dict(), so it encodes back as it was. Throws
---(`error(msg, 0)`) when it is not a JSON object (JSONC comments included).
---@param user string
---@return table
local function decode_user(user)
  local bad = utf8.find_invalid(user)
  if bad then
    error(("opencode: agents.opencode.env.%s is not valid UTF-8, which JSON must be"):format(M.CONFIG_ENV), 0)
  end
  local decoded, err = ordered.decode(user)
  if err then
    error(
      ("opencode: agents.opencode.env.%s is not valid JSON (comments are not allowed): %s"):format(M.CONFIG_ENV, err),
      0
    )
  end
  if not is_object(decoded) then
    error(("opencode: agents.opencode.env.%s is not a JSON object"):format(M.CONFIG_ENV), 0)
  end
  return decoded
end

---Why the user's config cannot be merged with duet's, or nil when it can (or when there is none):
---what launch would throw, for a main session or a read-only side one. For :checkhealth.
---@param user? string
---@param major? integer the product that runs (1 or 2), when known: only its merge is checked
---@return string|nil
function M.check_user_config(user, major)
  if user == nil or vim.trim(user) == "" then
    return nil
  end
  -- A spec that offers everything a session would, for each product (or the one that runs), so
  -- every check of the merge it runs runs: with skills (each product's shape of `skills`) only
  -- while the `skills` option is on, since without them duet passes the user's `skills` as it is;
  -- with the status hook, for each product's plugin (v1's `plugin`, v2's `plugins`); and read-only,
  -- as a side session (v1's `permission`, v2's `permissions` and `policies`).
  local skills = require("duet.config").get().skills
  local versions = ({ { "1.19.6" }, { "opencode v2.5.1" } })[major] or { "1.19.6", "opencode v2.5.1" }
  for _, version in ipairs(versions) do
    for _, read_only in ipairs({ false, true }) do
      local probe = {
        run_dir = "/",
        mcp = { name = "duet", command = { "nvim" } },
        hooks = { { name = "status", event = "session.status", command = { "nvim" } } },
        system_prompt = ".",
        skills = skills and { { name = "x", description = "x", content = "x" } } or nil,
        version = version,
        read_only = read_only or nil,
      }
      local ok, err = pcall(M.config_content, probe, user)
      if not ok then
        return tostring(err)
      end
    end
  end
  return nil
end

---@class duet.agents.opencode.Product
---@field major integer 1 (`opencode-ai`) or 2 (`@opencode/cli`)
---@field version string the version, without a leading `v`: `1.19.6`, `2.5.1`
---@field label string `opencode v1 (opencode-ai)` or `opencode v2 (@opencode/cli)`

---Which opencode printed `output` (what `opencode --version` printed): v1 or v2, by the version's
---major (M.parse_version): 1 or 2. nil when it has no version duet can read, or another major (a
---0, such as a dev build's `0.0.0-…`, or one later than 2), which tells neither product. Pure.
---@param output string
---@return duet.agents.opencode.Product|nil
function M.product(output)
  local raw = M.parse_version(output)
  local parsed = raw and vim.version.parse(raw)
  if not parsed then
    return nil
  end
  if parsed.major == 1 then
    return { major = 1, version = tostring(parsed), label = "opencode v1 (opencode-ai)" }
  end
  if parsed.major == 2 then
    return { major = 2, version = tostring(parsed), label = "opencode v2 (@opencode/cli)" }
  end
  return nil
end

---The shape of `skills` the running opencode takes: `"list"` (v2), `"paths"` (v1 from 1.1.43:
---`{ paths, urls }`), or nil and why it takes none (no version, one that tells neither product, a
---v1 too old).
---@param spec duet.LaunchSpec
---@return "list"|"paths"|nil shape
---@return string|nil why
local function skills_shape(spec)
  if not spec.version then
    return nil, "no version from opencode"
  end
  local product = M.product(spec.version)
  if not product then
    return nil, ("cannot tell opencode v1 from v2 by its version '%s'"):format(spec.version)
  end
  if product.major == 2 then
    return "list"
  end
  if not vim.version.ge(product.version, M.SKILLS_SINCE_V1) then
    return nil, ("opencode v1 %s is older than %s, the first to read skills"):format(product.version, M.SKILLS_SINCE_V1)
  end
  return "paths"
end

---Throw (`error(msg, 0)`) about the user's `skills`.
---@param what string
local function bad_skills(what)
  error(("opencode: agents.opencode.env.%s: %s"):format(M.CONFIG_ENV, what), 0)
end

---A list of strings from the user's `skills` (`key` names it), or nil for none (nil or null).
---Throws for anything else.
---@param value any
---@param key string
---@return string[]|nil
local function string_list(value, key)
  if value == nil or value == vim.NIL then
    return nil
  end
  if type(value) ~= "table" or not vim.islist(value) then
    bad_skills(("`%s` is not a list"):format(key))
  end
  for _, entry in ipairs(value) do
    if type(entry) ~= "string" then
      bad_skills(("`%s` has an entry that is not a string"):format(key))
    end
  end
  return value
end

---The user's `skills` with duet's directory added, in `shape`: a list (v2) gets it last; an object
---(v1) gets it last in `paths`, its other keys kept. A value in the other product's shape is
---converted: a v1 object under v2 gives its paths then its URLs, a v2 list under v1 its http(s)
---entries to `urls`, the others to `paths`. Throws for a value that is neither, or whose entries are
---not strings.
---@param value any the user's `skills`, decoded
---@param shape "list"|"paths"
---@param dir string
---@return table
local function merge_skills(value, shape, dir)
  ---@type string[], table|nil
  local list, object = {}, nil
  if is_object(value) then
    object = value
  elseif type(value) == "table" then
    list = string_list(value, "skills") or {}
  elseif value ~= nil and value ~= vim.NIL then
    bad_skills("`skills` is not an object or a list")
  end
  if object then
    local paths = string_list(object.paths, "skills.paths") or {}
    local urls = string_list(object.urls, "skills.urls") or {}
    if shape == "list" then
      return vim.list_extend(vim.list_extend(vim.list_extend({}, paths), urls), { dir })
    end
    ordered.set(object, "paths", vim.list_extend(vim.list_extend({}, paths), { dir }))
    -- What v1 reads: a list of strings, or no key (a null is a fatal config error there).
    object.urls = #urls > 0 and urls or nil
    return object
  end
  if shape == "list" then
    return vim.list_extend(vim.list_extend({}, list), { dir })
  end
  local paths, urls = {}, {}
  for _, entry in ipairs(list) do
    local into = entry:lower():find("^https?://") and urls or paths
    into[#into + 1] = entry
  end
  paths[#paths + 1] = dir
  return { paths = paths, urls = #urls > 0 and urls or nil }
end

---The spec's hooks of the hook `status` (one per opencode event), in order.
---@param spec duet.LaunchSpec
---@return duet.HookSpec[]
local function status_hooks(spec)
  return vim.tbl_filter(function(hook)
    return hook.name == "status"
  end, spec.hooks or {})
end

---The spec's hooks of the hook `prompt_context` (v2's session hook `prompt`).
---@param spec duet.LaunchSpec
---@return duet.HookSpec[]
local function prompt_hooks(spec)
  return vim.tbl_filter(function(hook)
    return hook.name == "prompt_context"
  end, spec.hooks or {})
end

---Which of duet's status plugins the session gets, by the product's major: 1 for a v1 from 1.1.1
---(M.STATUS_SINCE_V1), 2 for any v2; nil when the spec offers no hook `status` (for a v2: nor
---`prompt_context`), and for another version (a v1 too old, none, one duet cannot read), by
---spec.version.
---@param spec duet.LaunchSpec
---@return 1|2|nil
local function status_plugin(spec)
  if not spec.version then
    return nil
  end
  local product = M.product(spec.version)
  if not product then
    return nil
  end
  if product.major == 2 then
    return (#status_hooks(spec) > 0 or #prompt_hooks(spec) > 0) and 2 or nil
  end
  if #status_hooks(spec) == 0 then
    return nil
  end
  if vim.version.ge(product.version, M.STATUS_SINCE_V1) then
    return 1
  end
  return nil
end

---The file of product `major`'s status plugin, relative to the run dir.
---@param major 1|2
---@return string
local function plugin_file(major)
  return major == 2 and (M.PLUGIN_DIR_V2 .. "/index.js") or M.PLUGIN_FILE
end

---The JSON text of `value`, a JavaScript literal too. A string in it that is not valid UTF-8
---(which JSON text must be) is refused rather than repaired: it throws, naming `file`, and
---duet.launch reports it.
---@param value any
---@param file string the plugin file it goes in
---@return string
local function json(value, file)
  local bad = utf8.find_invalid(value)
  if bad then
    error(("opencode: cannot write %s: '%s' is not valid UTF-8, which it must be"):format(file, utf8.repair(bad)), 0)
  end
  return vim.json.encode(value)
end

---The source of duet's status plugin for product `major` (1 by default; M.PLUGIN_FILE for v1, the
---`index.js` of M.PLUGIN_DIR_V2 for v2): plain JavaScript with no import but `node:child_process`,
---one export, the plugin (v1: the plugin function, a named export; v2: the default export, `{ id,
---setup }`). For each event of the spec's status hooks that the product sends (PLUGIN_EVENTS) it
---runs the status hook's command (detached and unref'd, so opencode can exit; its errors ignored,
---no console window on Windows) with the event's JSON on stdin: `duet.started` once per process,
---the first time opencode loads the plugin (its state, the flag and the queue, is the module's,
---shared by every instance opencode makes), every turn event of the main session (v1's
---`session.status`, v2's `session.execution.*`; never one of a subagent's session, whose
---`session.created` names a `parentID`, or for v2 whose info does: v2 asks `ctx.session.get` for a
---session it saw no `session.created` of, in the events' order, until it answers; an event whose
---lookup fails or outlasts M.PARENT_LOOKUP_MS, or comes while a late one is still out, is the main
---session's), the others as they come. Its event handler never waits: it queues the event, and the plugin starts a hook only once the one before has exited, so the
---hooks start in the events' order (duet orders reports by each hook's start). A turn event is not
---queued when the last event still waiting to start is one of the same session and kind (v1: busy
---for busy and retry, or idle; v2: busy for started, or an end). A hook still running after the
---hook's `timeout_s` (M.DEFAULT_HOOK_TIMEOUT_S without one) is killed, and the next one starts.
---v2's `setup` subscribes to the events on every call (`ctx.event.subscribe`, ended by the cleanup
---it returns), and sends an event two subscriptions see once, by its `id`.
---With a hook `prompt_context` in the spec, v2's `setup` also registers opencode's session hook
---`prompt` (`ctx.session.hook`, disposed by the cleanup; none when `ctx.session.hook` is missing
---or fails), which opencode awaits before it takes the prompt: for a prompt whose text has a
---`{word}` (else nothing runs) and whose session is not a subagent's (as for the turn events; a
---subagent's prompt is left alone), it runs that hook's command (not detached: opencode waits for
---it) with `{ sessionID, messageID, prompt = { text } }` on stdin, once per `messageID` (the
---module's, the last 1000), and appends what it prints, trimmed, to the prompt's text after a
---blank line, unless the text ends with it already (two registrations, from two `setup` calls,
---that see one prompt add it once). An error, an exit code other than 0, no output, or the
---hook's `timeout_s` passing (M.DEFAULT_HOOK_TIMEOUT_S without one; the hook is killed) leave the
---prompt as it was; the callback never throws. v1's plugin has no prompt hook.
---Pure. Throws for a spec without status hooks (nor, for v2, a prompt hook), and for a value that
---is not valid UTF-8.
---@param spec duet.LaunchSpec
---@param major? 1|2 the product (default 1)
---@return string
function M.plugin_source(spec, major)
  major = major or 1
  local hooks = status_hooks(spec)
  local prompt = major == 2 and prompt_hooks(spec)[1] or nil
  assert(#hooks > 0 or prompt, "opencode: no status hook in the spec")
  local file = plugin_file(major)
  local events = {}
  for _, hook in ipairs(hooks) do
    if vim.list_contains(PLUGIN_EVENTS[major], hook.event) and not vim.list_contains(events, hook.event) then
      events[#events + 1] = hook.event
    end
  end
  local timeout_ms = ((hooks[1] or {}).timeout_s or M.DEFAULT_HOOK_TIMEOUT_S) * 1000
  local head = {
    "// duet.nvim: reports this opencode session's status to duet. Written by duet.",
    'import { spawn } from "node:child_process";',
    "",
    -- null with no status hook (a v2 with the prompt hook alone): `events` is empty then.
    "const command = " .. json(hooks[1] and hooks[1].command or vim.NIL, file) .. ";",
    "const events = new Set(" .. json(events, file) .. ");",
    "const timeoutMs = " .. json(timeout_ms, file) .. ";",
    "",
    "// The state is the module's, not an instance's: opencode may load the plugin again in the",
    "// same process (a new instance), which must neither send duet.started again nor run a",
    "// second queue beside this one.",
    "// The subagents' sessions, whose turn events are not sent.",
    "const children = new Set();",
    "// The events waiting to start, oldest first: { event, key }, key set for a turn event.",
    "const queue = [];",
    "let running = false;",
    "let started = false;",
    "const next = () => {",
    "  if (running || queue.length === 0) return;",
    "  const { event } = queue.shift();",
    "  running = true;",
    "  let timer;",
    "  let finished = false;",
    "  const finish = () => {",
    "    if (finished) return;",
    "    finished = true;",
    "    clearTimeout(timer);",
    "    running = false;",
    "    next();",
    "  };",
    "  try {",
    "    const child = spawn(command[0], command.slice(1), {",
    '      stdio: ["pipe", "ignore", "ignore"],',
    "      detached: true,",
    "      windowsHide: true,",
    "    });",
    '    child.on("error", finish);',
    '    child.on("exit", finish);',
    '    child.on("close", finish);',
    '    child.stdin.on("error", () => {});',
    "    child.stdin.end(JSON.stringify(event));",
    "    child.unref();",
    "    timer = setTimeout(() => {",
    "      try {",
    '        child.kill("SIGKILL");',
    "      } catch {}",
    "      finish();",
    "    }, timeoutMs);",
    "    timer.unref();",
    "  } catch {",
    "    finish();",
    "  }",
    "};",
    "const enqueue = (event, key) => {",
    "  const waiting = queue[queue.length - 1];",
    "  if (key && waiting && waiting.key === key) return;",
    "  queue.push({ event, key });",
    "  next();",
    "};",
    "",
  }
  -- v2's prompt hook (none without a hook `prompt_context`): the lines before the plugin, and in
  -- its `setup`, the registration and the cleanup.
  local prompt_lines, register, cleanup = {}, {}, { "    return () => abort.abort();" }
  if prompt then
    prompt_lines = {
      "// Typed placeholders: opencode awaits its session hook `prompt` before it takes the prompt,",
      "// and a hook may not fail, so this one never throws and gives up after promptTimeoutMs. The",
      "// context goes after the user's text, so the mention offsets of the prompt's files and",
      "// skills still match it.",
      "const promptCommand = " .. json(prompt.command, file) .. ";",
      "const promptTimeoutMs = " .. json((prompt.timeout_s or M.DEFAULT_HOOK_TIMEOUT_S) * 1000, file) .. ";",
      '// What the hook printed for `payload`, or "" when it fails, exits non-zero or outlasts',
      "// promptTimeoutMs (then it is killed). Never rejects.",
      "const runPromptHook = (payload) =>",
      "  new Promise((resolve) => {",
      "    let settled = false;",
      "    let timer;",
      "    const settle = (output) => {",
      "      if (settled) return;",
      "      settled = true;",
      "      clearTimeout(timer);",
      "      resolve(output);",
      "    };",
      "    try {",
      "      const child = spawn(promptCommand[0], promptCommand.slice(1), {",
      '        stdio: ["pipe", "pipe", "ignore"],',
      "        windowsHide: true,",
      "      });",
      '      let output = "";',
      '      child.stdout.setEncoding("utf8");',
      '      child.stdout.on("data", (chunk) => (output += chunk));',
      '      child.on("error", () => settle(""));',
      '      child.on("close", (code) => settle(code === 0 ? output : ""));',
      '      child.stdin.on("error", () => {});',
      "      child.stdin.end(JSON.stringify(payload));",
      "      timer = setTimeout(() => {",
      "        try {",
      '          child.kill("SIGKILL");',
      "        } catch {}",
      '        settle("");',
      "      }, promptTimeoutMs);",
      "    } catch {",
      '      settle("");',
      "    }",
      "  });",
      "// The hook's answer of each message lately, by messageID, oldest first (at most 1000): two",
      "// registrations (two setup calls) that see one prompt, or two events of one message, run the",
      "// hook once.",
      "const answers = new Map();",
      "const answerOf = (payload) => {",
      "  const id = payload.messageID;",
      "  if (!id) return runPromptHook(payload);",
      "  let answer = answers.get(id);",
      "  if (!answer) {",
      "    answer = runPromptHook(payload);",
      "    answers.set(id, answer);",
      "    if (answers.size > 1000) answers.delete(answers.keys().next().value);",
      "  }",
      "  return answer;",
      "};",
      "// The session hook `prompt`: a prompt with no {word} runs nothing (the editor decides which",
      "// names are placeholders), nor does a subagent's (its prompt is the agent's, not the user's).",
      "// The context goes once: a prompt that ends with it already (another registration added it)",
      "// is left as it is.",
      "const onPrompt = async (ctx, event) => {",
      "  try {",
      "    const prompt = event && event.prompt;",
      "    const text = prompt && prompt.text;",
      '    if (typeof text !== "string" || !/\\{[A-Za-z0-9_]+\\}/.test(text)) return;',
      "    if (await isChild(ctx, event.sessionID)) return;",
      "    const payload = { sessionID: event.sessionID, messageID: event.messageID, prompt: { text } };",
      '    const output = (await answerOf(payload)).replace(/\\s+$/, "");',
      '    if (output === "") return;',
      '    const block = "\\n\\n" + output;',
      "    const current = prompt.text;",
      '    if (typeof current === "string" && !current.endsWith(block)) prompt.text = current + block;',
      "  } catch {}",
      "};",
      "",
    }
    register = {
      "    let registration;",
      '    if (ctx.session && typeof ctx.session.hook === "function") {',
      "      try {",
      '        registration = await ctx.session.hook("prompt", (event) => onPrompt(ctx, event));',
      "      } catch {}",
      "    }",
    }
    cleanup = {
      "    return () => {",
      "      abort.abort();",
      "      try {",
      "        if (registration) registration.dispose();",
      "      } catch {}",
      "    };",
    }
  end
  local tail
  if major == 2 then
    tail = {
      "// The ids of the events handled lately, oldest first in `recent`: an event that two",
      "// subscriptions (two setup calls) see is handled once.",
      "const seen = new Set();",
      "const recent = [];",
      "const fresh = (id) => {",
      "  if (!id) return true;",
      "  if (seen.has(id)) return false;",
      "  seen.add(id);",
      "  recent.push(id);",
      "  if (recent.length > 1000) seen.delete(recent.shift());",
      "  return true;",
      "};",
      "// The sessions known to have no parent, beside `children`: each is looked up once at most.",
      "const roots = new Set();",
      "// The longest wait for a session's parent, in ms.",
      "const lookupMs = " .. json(M.PARENT_LOOKUP_MS, file) .. ";",
      "// The lookups of a session's parent still out, by session: a caller while one is out shares",
      "// its answer (two prompt hooks of one new session wait for the same one); once it has timed out",
      "// it is not asked again nor waited for.",
      "const asking = new Map();",
      "// Whether session `id` has a parent, asked of opencode (`ctx.session.get`): true or false, or",
      "// undefined when the lookup fails or outlasts lookupMs. An answer, even a late one, goes into",
      "// `children` or `roots`. Never rejects.",
      "const hasParent = (ctx, id) => {",
      "  if (asking.has(id)) return asking.get(id);",
      "  const lookup = new Promise((resolve) => {",
      "    let timer;",
      "    const done = (answer) => {",
      "      clearTimeout(timer);",
      "      resolve(answer);",
      "    };",
      "    try {",
      "      timer = setTimeout(() => done(undefined), lookupMs);",
      '      if (typeof timer.unref === "function") timer.unref();',
      "    } catch {}",
      "    Promise.resolve()",
      "      .then(() => ctx.session.get({ sessionID: id }))",
      "      .then(",
      "        (info) => {",
      "          const answer = Boolean(info && info.parentID);",
      "          (answer ? children : roots).add(id);",
      "          return answer;",
      "        },",
      "        () => undefined,",
      "      )",
      "      .then((answer) => {",
      "        asking.delete(id);",
      "        done(answer);",
      "      });",
      "  });",
      "  asking.set(id, lookup);",
      "  return lookup;",
      "};",
      "// Whether session `id` is a subagent's. One created in an earlier process (a continued one) had",
      "// no session.created in this one: its parent is looked up, until opencode answers. No parent",
      "// known is the main one.",
      "const isChild = async (ctx, id) => {",
      "  if (!id || roots.has(id)) return false;",
      "  if (children.has(id)) return true;",
      "  return (await hasParent(ctx, id)) === true;",
      "};",
      "const route = async (ctx, event) => {",
      "  const d = event.data || {};",
      '  if (event.type === "session.created") {',
      "    (d.parentID ? children : roots).add(d.sessionID);",
      "    return;",
      "  }",
      "  if (!events.has(event.type)) return;",
      '  if (event.type.startsWith("session.execution.")) {',
      "    // A new execution follows; queued, it would take the place of that one's end.",
      '    if (event.type === "session.execution.interrupted" && d.reason === "superseded") return;',
      "    if (await isChild(ctx, d.sessionID)) return;",
      '    const kind = event.type === "session.execution.started" ? "busy" : "end";',
      "    enqueue(event, JSON.stringify([d.sessionID, kind]));",
      "    return;",
      "  }",
      "  enqueue(event);",
      "};",
      "// Each event is routed after the one before it, a lookup included: the hooks still start in",
      "// the events' order.",
      "let order = Promise.resolve();",
      "const handle = (ctx, event) => {",
      "  if (!event || !fresh(event.id)) return;",
      "  order = order.then(() => route(ctx, event)).catch(() => {});",
      "};",
      "// The events to subscribe to: each session's start (for its parentID), and the hook's.",
      'const types = ["session.created", ...events].filter((type) => type !== "duet.started");',
      "",
    }
    vim.list_extend(tail, prompt_lines)
    vim.list_extend(tail, {
      "export default {",
      "  id: " .. json(M.PLUGIN_ID, file) .. ",",
      "  setup: async (ctx) => {",
      '    if (!started && events.has("duet.started")) {',
      "      started = true;",
      '      enqueue({ type: "duet.started", data: {} });',
      "    }",
      "    const abort = new AbortController();",
      "    (async () => {",
      "      try {",
      "        for await (const event of ctx.event.subscribe({ types, signal: abort.signal })) handle(ctx, event);",
      "      } catch {}",
      "    })();",
    })
    vim.list_extend(tail, register)
    vim.list_extend(tail, cleanup)
    vim.list_extend(tail, {
      "  },",
      "};",
      "",
    })
  else
    tail = {
      "export const DuetStatus = async () => {",
      '  if (!started && events.has("duet.started")) {',
      "    started = true;",
      '    enqueue({ type: "duet.started", properties: {} });',
      "  }",
      "  return {",
      "    event: async ({ event }) => {",
      "      if (!event) return;",
      "      const p = event.properties || {};",
      '      if (event.type === "session.created" || event.type === "session.updated") {',
      "        if (p.info && p.info.parentID) children.add(p.info.id);",
      "        return;",
      "      }",
      "      if (!events.has(event.type)) return;",
      '      if (event.type === "session.status") {',
      "        if (children.has(p.sessionID)) return;",
      '        const kind = p.status && p.status.type === "idle" ? "idle" : "busy";',
      "        enqueue(event, JSON.stringify([p.sessionID, kind]));",
      "        return;",
      "      }",
      "      enqueue(event);",
      "    },",
      "  };",
      "};",
      "",
    }
  end
  return table.concat(vim.list_extend(head, tail), "\n")
end

---Throw (`error(msg, 0)`) when the user's `plugin` is not a list; else the list with `url` last
---(once: a list that has it already is kept as it is).
---@param value any the user's `plugin`, decoded
---@param url string
---@return table
local function merge_plugin(value, url)
  local list = value
  if list == nil or list == vim.NIL then
    list = {}
  elseif type(list) ~= "table" or not vim.islist(list) then
    error(("opencode: agents.opencode.env.%s: `plugin` is not a list"):format(M.CONFIG_ENV), 0)
  end
  if not vim.list_contains(list, url) then
    list[#list + 1] = url
  end
  return list
end

---Throw (`error(msg, 0)`) when the user's `plugins` (v2's) is not a list; else the list with `dir`
---last (once: a list with a string entry equal to it is kept as it is). Its entries, strings or
---objects, are kept as they are.
---@param value any the user's `plugins`, decoded
---@param dir string
---@return table
local function merge_plugins(value, dir)
  local list = value
  if list == nil or list == vim.NIL then
    list = {}
  elseif type(list) ~= "table" or not vim.islist(list) then
    error(("opencode: agents.opencode.env.%s: `plugins` is not a list"):format(M.CONFIG_ENV), 0)
  end
  if not vim.list_contains(list, dir) then
    list[#list + 1] = dir
  end
  return list
end

---The user's `key` (a list; nil or null: an empty one) with a copy of `entry` last. Throws
---(`error(msg, 0)`) when it is not a list.
---@param value any the user's value, decoded
---@param key string
---@param entry table
---@return table
local function append_entry(value, key, entry)
  local list = value
  if list == nil or list == vim.NIL then
    list = {}
  elseif type(list) ~= "table" or not vim.islist(list) then
    error(("opencode: agents.opencode.env.%s: `%s` is not a list"):format(M.CONFIG_ENV, key), 0)
  end
  list[#list + 1] = vim.deepcopy(entry)
  return list
end

---The user's `permission` (v1's) for a read-only session, without its `edit` (duet's deny replaces
---it): an object as it is, its key order kept, a string (one action for every tool) as
---`{ "*": <it> }`, nil or null as an empty object. Throws (`error(msg, 0)`) for anything else.
---@param value any the user's `permission`, decoded
---@return table
local function user_permission(value)
  if value == nil or value == vim.NIL then
    return vim.empty_dict()
  elseif type(value) == "string" then
    local permission = vim.empty_dict()
    ordered.set(permission, "*", value)
    return permission
  elseif not is_object(value) then
    error(("opencode: agents.opencode.env.%s: `permission` is not an object or a string"):format(M.CONFIG_ENV), 0)
  end
  ordered.remove(value, "edit")
  return value
end

---The JSON text of `config` (the user's merged with duet's) for a read-only session, its edit
---tools denied. A v2 (by spec.version): M.READ_ONLY_V2_PERMISSION last in `permissions`, and
---M.READ_ONLY_V2_POLICY last in `policies`. Else (a v1, or a version that tells neither: v2 reads
---v1's form too): `permission` (in the user's place, or last), the user's rules (user_permission())
---in their order then `"edit":"deny"` last. opencode v1 takes the last rule that matches a tool
---(permission/index.ts, `findLast`), so the deny comes after the user's `"*"`, which would else
---match last. Throws (`error(msg, 0)`) for a user value it cannot merge. Pure.
---@param spec duet.LaunchSpec
---@param config table
---@return string
local function encode_read_only(spec, config)
  local product = spec.version and M.product(spec.version)
  if product and product.major == 2 then
    ordered.set(config, "permissions", append_entry(config.permissions, "permissions", M.READ_ONLY_V2_PERMISSION))
    ordered.set(config, "policies", append_entry(config.policies, "policies", M.READ_ONLY_V2_POLICY))
    return ordered.encode(config)
  end
  local permission = user_permission(config.permission)
  ordered.set(permission, "edit", "deny")
  ordered.set(config, "permission", permission)
  return ordered.encode(config)
end

---Which server v2 runs with by the flags in `argv` (the user's `cmd` and `args`): `"standalone"`
---for M.STANDALONE_FLAG, `"server"` for `--server <url>` or `--server=<url>`, nil without either.
---@param argv string[]
---@return "standalone"|"server"|nil
local function server_choice(argv)
  for _, arg in ipairs(argv) do
    if arg == M.STANDALONE_FLAG then
      return "standalone"
    end
    if arg == "--server" or vim.startswith(arg, "--server=") then
      return "server"
    end
  end
  return nil
end

---The config duet gives opencode in `OPENCODE_CONFIG_CONTENT` (JSON, one line), with the user's
---merged in: their keys kept, in their order at every depth, duet's new ones after them
---(duet.agents.opencode.ordered); their MCP servers kept but one named like duet's (which duet's
---replaces, in its place), their `instructions` (a string or a list) first, then duet's file, their `skills`
---first, then duet's skills dir, in the shape of the opencode that runs (skills_shape, by
---spec.version; see merge_skills). Without skills for it (none offered, or a version that takes
---none) the user's `skills` is left as it is. With the status plugin (status_plugin: the spec
---offers the hook `status` to a v1 from 1.1.1 or a v2), v1's: the user's `plugin` list first,
---then the `file://` URL of duet's plugin file (once); v2's: the user's `plugins` list first, then
---the path of duet's plugin dir (once); the other list is left as it is. nil when the spec offers
---neither an MCP server, a system prompt, skills it takes, the status plugin nor a read-only
---session (the user's value then goes to opencode as it is). A read-only session (spec.read_only)
---denies the edit tools: for a v2 (by spec.version), the user's `permissions` list first, then
---M.READ_ONLY_V2_PERMISSION, and their `policies` list first, then M.READ_ONLY_V2_POLICY; for a v1
---or a version that tells neither product (v2 reads v1's form too), the user's `permission` (an
---object, or a string for every tool) with `"edit":"deny"` last in it (encode_read_only()). Pure.
---Throws (`error(msg, 0)`) for a user value that is not a JSON object (or whose `mcp`,
---`instructions`, `skills`, `plugin`, `plugins`, `permission`, `permissions` or `policies` duet
---cannot merge), and for a path or an
---environment value that is not valid UTF-8, which JSON must be: duet.launch reports it.
---@param spec duet.LaunchSpec
---@param user? string the user's `OPENCODE_CONFIG_CONTENT`, from `agents.opencode.env`
---@return string|nil json
function M.config_content(spec, user)
  vim.validate("spec", spec, "table")
  vim.validate("user", user, "string", true)
  local mcp = spec.mcp
  local prompt_file = spec.system_prompt and vim.fs.joinpath(spec.run_dir, M.SYSTEM_PROMPT_FILE) or nil
  local shape = (spec.skills and #spec.skills > 0) and skills_shape(spec) or nil
  local skills_dir = shape and vim.fs.joinpath(spec.run_dir, M.SKILLS_DIR) or nil
  local major = status_plugin(spec)
  local plugin_path = major == 1 and vim.fs.joinpath(spec.run_dir, M.PLUGIN_FILE)
    or major == 2 and vim.fs.joinpath(spec.run_dir, M.PLUGIN_DIR_V2)
    or nil
  if not mcp and not prompt_file and not skills_dir and not plugin_path and not spec.read_only then
    return nil
  end
  local bad = utf8.find_invalid({ mcp, prompt_file, skills_dir, plugin_path })
  if bad then
    error(("opencode: cannot pass '%s': it is not valid UTF-8, which JSON must be"):format(utf8.repair(bad)), 0)
  end

  local config = (user and vim.trim(user) ~= "") and decode_user(user) or vim.empty_dict()
  if mcp then
    local servers = config.mcp
    if servers == nil or servers == vim.NIL then
      servers = vim.empty_dict()
    elseif not is_object(servers) then
      error(("opencode: agents.opencode.env.%s: `mcp` is not an object"):format(M.CONFIG_ENV), 0)
    end
    local env = mcp.env or {}
    ordered.set(servers, mcp.name, {
      type = "local",
      command = vim.deepcopy(mcp.command),
      -- An object even when empty: `[]` is not one.
      environment = next(env) == nil and vim.empty_dict() or vim.deepcopy(env),
      enabled = true,
      timeout = spec.tool_timeout_ms,
    })
    ordered.set(config, "mcp", servers)
  end
  if prompt_file then
    local list = config.instructions
    if list == nil or list == vim.NIL then
      list = {}
    elseif type(list) == "string" then
      list = { list }
    elseif type(list) ~= "table" or not vim.islist(list) then
      error(("opencode: agents.opencode.env.%s: `instructions` is not a string or a list"):format(M.CONFIG_ENV), 0)
    end
    list[#list + 1] = prompt_file
    ordered.set(config, "instructions", list)
  end
  if skills_dir then
    ---@cast shape -nil
    ordered.set(config, "skills", merge_skills(config.skills, shape, skills_dir))
  end
  if major == 1 then
    ---@cast plugin_path -nil
    ordered.set(config, "plugin", merge_plugin(config.plugin, vim.uri_from_fname(plugin_path)))
  elseif major == 2 then
    ---@cast plugin_path -nil
    ordered.set(config, "plugins", merge_plugins(config.plugins, plugin_path))
  end
  if spec.read_only then
    return encode_read_only(spec, config)
  end
  return ordered.encode(config)
end

-- The user's flags that continue the most recent session, which a restart resumes by id instead
-- (`spec.resume`).
---@type table<string, duet.agents.FlagKind>
M.CONTINUE_FLAGS = { ["-c"] = "switch", ["--continue"] = "switch" }

-- The user's flags that pick the session the TUI opens (or fork it), which a side session leaves
-- out of `args`: they would open the user's session, or fork another one than the main session's.
local SESSION_SWITCHES = {
  ["-c"] = true,
  ["--continue"] = true,
  ["--no-continue"] = true,
  [M.FORK_FLAG] = true,
  ["--no-fork"] = true,
}
-- The same with a value: `--session=X`, `-s=X`, `--continue=…`, `--fork=…`.
local SESSION_PREFIXES = { "--session=", "-s=", "--continue=", M.FORK_FLAG .. "=" }
local SESSION_VALUE_FLAGS = { short = "-s", long = "--session" }

---`words` without the flags that pick a session (SESSION_SWITCHES, SESSION_PREFIXES; `-s` or
---`--session`, with the next word as its value unless that starts with `-`), the others in order; from a
---`--` on, every word is kept. A `-sX` is left as it is: yargs reads it as a group of short flags,
---not as `-s X`. Pure.
---@param words string[]
---@return string[]
local function drop_session_flags(words)
  local out = {}
  local i = 1
  while i <= #words do
    local word = words[i]
    if word == "--" then
      vim.list_extend(out, words, i)
      break
    elseif word == SESSION_VALUE_FLAGS.short or word == SESSION_VALUE_FLAGS.long then
      local value = words[i + 1]
      if value and not vim.startswith(value, "-") then
        i = i + 1
      end
    elseif
      not SESSION_SWITCHES[word]
      and not vim.iter(SESSION_PREFIXES):any(function(prefix)
        return vim.startswith(word, prefix)
      end)
    then
      out[#out + 1] = word
    end
    i = i + 1
  end
  return out
end

---The flags of a fork of `spec.fork` (`--session <id> --fork`, an opencode v1 from
---M.FORK_SINCE_V1), and `args` without those that pick a session; or why there is none (no flags
---then, `args` as they are; nil when `spec.fork` is not set). Pure.
---@param spec duet.LaunchSpec
---@param args string[] the user's
---@return string[] args
---@return string[] flags
---@return string|nil fork_off
local function fork_flags(spec, args)
  if not spec.fork then
    return args, {}, nil
  end
  local product = spec.version and M.product(spec.version)
  if not product then
    return args, {}, "duet cannot tell opencode's version, so not whether it can fork"
  end
  if product.major == 2 then
    return args, {}, "opencode v2 has no --fork for its TUI (only `opencode mini` and `opencode run` take one)"
  end
  if not vim.version.ge(product.version, M.FORK_SINCE_V1) then
    return args, {}, ("opencode %s has no --fork (it needs %s)"):format(product.version, M.FORK_SINCE_V1)
  end
  return drop_session_flags(args), { "--session", spec.fork, M.FORK_FLAG }, nil
end

---Build the command line, environment and files for a session. Pure: no I/O. The system prompt
---goes in a file in the run dir, which the config's `instructions` names; each skill in
---`skills/<name>/SKILL.md`, whose dir its `skills` names, when the running opencode takes skills
---(skills_shape); else the plan's `skills_off` says why (duet.launch logs it). duet's status
---plugin, when the spec offers the hook `status` and the opencode that runs is v1 from 1.1.1 or a
---v2 (status_plugin): v1's in M.PLUGIN_FILE, which the config's `plugin` names, v2's in the
---`index.js` of M.PLUGIN_DIR_V2, whose dir its `plugins` names. A v2 (by spec.version) runs with
---M.STANDALONE_FLAG right after `cmd`, unless `cmd` or `args` pick its server already
---(server_choice). A side session (spec.side) leaves the user's flags that pick a session out of
---`args` (drop_session_flags). A fork (spec.fork) adds `--session <id> --fork` after the user's `args`
---(before their `--`; fork_flags); an opencode that cannot fork (a v2, a
---v1 before M.FORK_SINCE_V1, a version that tells neither) starts fresh, and the plan's
---`fork_off` says why. A restart's `spec.resume` puts `--session <id>` there in place of the user's
---M.CONTINUE_FLAGS, when `args` have one. A read-only session's denial is in the config (M.config_content).
---@param spec duet.LaunchSpec
---@return duet.LaunchPlan
function M:launch(spec)
  vim.validate("spec", spec, "table")
  vim.validate("spec.run_dir", spec.run_dir, "string")
  local argv = vim.deepcopy(self.cmd)
  local product = spec.version and M.product(spec.version)
  if product and product.major == 2 and not server_choice(vim.list_extend(vim.deepcopy(self.cmd), self.args or {})) then
    argv[#argv + 1] = M.STANDALONE_FLAG
  end
  local args = vim.deepcopy(self.args or {})
  if spec.side then
    args = drop_session_flags(args)
  end
  local fork, fork_off
  args, fork, fork_off = fork_flags(spec, args)
  if spec.resume and not spec.fork and not spec.side then
    local kept = require("duet.agents").drop_flags(args, M.CONTINUE_FLAGS)
    if #kept < #args then
      -- In the fork's place: `-s` continues that session.
      args, fork = kept, { "--session", spec.resume }
    end
  end
  -- The fork's flags before a `--` of the user's, after which every word is positional.
  vim.list_extend(argv, require("duet.agents").insert_flags(args, fork))
  local env = vim.tbl_extend("force", {}, self.env or {})
  local files = {}
  local skills_off
  if spec.system_prompt then
    files[1] = { path = vim.fs.joinpath(spec.run_dir, M.SYSTEM_PROMPT_FILE), content = spec.system_prompt }
  end
  if spec.skills and #spec.skills > 0 then
    local shape, why = skills_shape(spec)
    if shape then
      for _, skill in ipairs(spec.skills) do
        local path = vim.fs.joinpath(spec.run_dir, M.SKILLS_DIR, skill.name, "SKILL.md")
        files[#files + 1] =
          { path = path, content = require("duet.agents").skill_file("opencode", M.SKILLS_DIR, skill) }
      end
    else
      skills_off = why
    end
  end
  local major = status_plugin(spec)
  if major then
    local path = vim.fs.joinpath(spec.run_dir, plugin_file(major))
    files[#files + 1] = { path = path, content = M.plugin_source(spec, major) }
  end
  local user = env[M.CONFIG_ENV]
  local content = M.config_content(spec, type(user) == "string" and user or nil)
  if content then
    env[M.CONFIG_ENV] = content
  end
  return { argv = argv, env = env, files = files, skills_off = skills_off, fork_off = fork_off }
end

---Refer to a file in a prompt: `path`, `path (line 10)` or `path (lines 10-20)`. No `@`: in
---opencode's input it opens a file search, and a pasted `@path` stays text.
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
---duet.agents.opencode.screen); not ready while it starts up or shows a dialog, a permission
---request or a question, with the reason. `input` is the box's input rows as shown, without its
---`┃` margin and the sidebar's text: the typed text, "" for the placeholder `Ask anything… "…"`
---(duet.agents.opencode.screen.input). `busy`
---(a ready screen only) is whether the footer shows a turn running
---(duet.agents.opencode.screen.busy); nil when there is no footer.
---@param lines string[] the terminal's screen
---@return duet.ScreenState
function M:read_screen(lines)
  local parsed = screen.parse(lines)
  if not parsed.edge then
    return { ready = false, reason = parsed.reason }
  end
  return { ready = true, input = screen.input(lines, parsed), busy = screen.busy(lines, parsed) }
end

-- The status event of each event duet's plugin sends but `session.status` and
-- `session.execution.interrupted` (see M:read_status).
local EVENT_STATUS = {
  ["permission.asked"] = "needs_you",
  ["question.asked"] = "needs_you",
  ["form.created"] = "needs_you",
  -- Answered: the turn goes on; a rejection ends it, and its session.status idle (v1) or
  -- session.execution.interrupted (v2) then gives done.
  ["permission.replied"] = "busy",
  ["question.replied"] = "busy",
  ["question.rejected"] = "busy",
  ["form.replied"] = "busy",
  ["form.cancelled"] = "busy",
  ["session.execution.started"] = "busy",
  ["session.execution.succeeded"] = "done",
  ["session.execution.failed"] = "done",
  ["duet.started"] = "idle",
}

---The status event in a payload of the hook `status`: an opencode event (v1: `{ type, properties
---}`, v2: `{ id, type, data }`) duet's plugin sent (see M.hook_events). `session.status` gives
---busy for `busy` and `retry`, done for `idle`; `session.execution.interrupted` done, but none for
---the reason `superseded` (a new execution follows) or `shutdown` (opencode exits). Pure.
---@param payload any the hook's input
---@return duet.StatusEvent|nil
---@return string|nil err "status: …"
function M:read_status(payload)
  if type(payload) ~= "table" then
    return nil, "status: the payload is not an object"
  end
  local kind = payload.type
  if kind == "session.status" then
    local props = payload.properties
    local status = type(props) == "table" and type(props.status) == "table" and props.status.type or nil
    if status == "busy" or status == "retry" then
      return "busy"
    elseif status == "idle" then
      return "done"
    end
    return nil,
      ("status: no status for session.status of type %s"):format(vim.inspect(status ~= vim.NIL and status or nil))
  end
  if kind == "session.execution.interrupted" then
    local data = payload.data
    if type(data) == "table" and data.reason == "superseded" then
      return nil, "status: no status for session.execution.interrupted superseded: a new execution follows"
    end
    if type(data) == "table" and data.reason == "shutdown" then
      return nil, "status: no status for session.execution.interrupted shutdown: opencode is exiting"
    end
    return "done"
  end
  local event = EVENT_STATUS[kind]
  if not event then
    return nil, ("status: no status for the event %s"):format(vim.inspect(kind ~= vim.NIL and kind or nil))
  end
  return event
end

---The opencode session id in a payload of the hook `status`: `properties.sessionID` of v1's
---`session.status`, `data.sessionID` of v2's `session.execution.*` (the main session's: the plugin
---sends no subagent's); nil for another event (a subagent's permission or question has the
---subagent's id). Pure.
---@param payload any the hook's input
---@return string|nil
function M:read_conversation(payload)
  if type(payload) ~= "table" or type(payload.type) ~= "string" then
    return nil
  end
  local fields
  if payload.type == "session.status" then
    fields = payload.properties
  elseif vim.startswith(payload.type, "session.execution.") then
    fields = payload.data
  end
  if type(fields) ~= "table" then
    return nil
  end
  local id = fields.sessionID
  if type(id) == "string" and id ~= "" then
    return id
  end
  return nil
end

---The prompt in a payload of the hook `prompt_context`, which v2's plugin sends from opencode's
---session hook `prompt` (`{ sessionID, messageID, prompt = { text } }`): its `prompt.text`, as the
---user typed it (may be empty). Pure.
---@param payload any the hook's input
---@return string|nil text
---@return string|nil err "prompt: …"
function M:read_prompt(payload)
  payload = util.arg(payload)
  local prompt = type(payload) == "table" and util.arg(payload.prompt) or nil
  local text = type(prompt) == "table" and util.arg(prompt.text) or nil
  if type(text) ~= "string" then
    return nil, "prompt: no prompt in the payload"
  end
  return text
end

---The hook `prompt_context`'s result adding `text` to the prompt: `text` as it is on stdout, which
---v2's plugin appends to the prompt's text after a blank line. opencode has no cap on it. Pure.
---@param text string
---@return duet.broker.HookResult
function M:prompt_context(text)
  return { exit_code = 0, stdout = utf8.repair(text) }
end

---Why this opencode cannot run the duet hook `name`, nil when it can: only v2 has the session hook
---`prompt` that runs `prompt_context` (through duet's plugin), so a v1, or a version duet cannot
---read (M.product), runs none and gets the system prompt's get_context line instead. Pure.
---@param name string
---@param version? string what `opencode --version` printed (spec.version)
---@return string|nil
function M:hook_off(name, version)
  if name ~= "prompt_context" then
    return nil
  end
  local product = version and M.product(version)
  if not product then
    return "no opencode version duet can read: typed placeholders go through get_context"
  end
  if product.major ~= 2 then
    return "opencode v1 has no prompt hook: typed placeholders go through get_context"
  end
  return nil
end

---The version in what `opencode --version` printed, without escape sequences and without a leading
---`opencode ` (v1 prints `1.19.6`, v2 `opencode v2.5.1`): its first line that is just a version
---(`<n>.<n>.<n>`, a leading `v` and a prerelease or build suffix allowed), so a notice printed
---before it is skipped, even one that holds a version. nil when no line is one. Pure.
---@param output string
---@return string|nil
function M.parse_version(output)
  local text = output:gsub("\27%[[%d;?]*[%a@]", ""):gsub("\27%][^\7]*\7", "")
  for line in text:gmatch("[^\r\n]+") do
    local trimmed = vim.trim(line):gsub("^opencode%s+", "")
    local rest = trimmed:match("^v?%d+%.%d+%.%d+(.*)$")
    if rest and (rest == "" or rest:find("^[-+][%w%.%-]*$")) then
      return trimmed
    end
  end
  return nil
end

---A variable of `env` (the agent's environment, where vim.NIL unsets one), or nil when it is unset
---or empty.
---@param env table<string, string|vim.NIL>
---@param name string
---@return string|nil
local function env_value(env, name)
  local value = env[name]
  return (type(value) == "string" and value ~= "") and value or nil
end

---The user's opencode v1 config files that may set `skills.paths`, whether or not they exist, in the
---order v1 merges them (packages/opencode/src/config/config.ts and paths.ts at v1.19.6), for an
---opencode started in `cwd` (duet starts it in the session's root: duet.terminal.root()): the global
---config dir's (`$XDG_CONFIG_HOME/opencode`, else `~/.config/opencode`) `config.json`,
---`opencode.json` and `opencode.jsonc`; the file `$OPENCODE_CONFIG` names; then, from the git root
---that holds `cwd` (outside a repo, the filesystem's root, as v1's worktree `/`) down to `cwd`, each
---directory's `opencode.json` and `opencode.jsonc`, then each one's `.opencode/opencode.json` and
---`.opencode/opencode.jsonc` (none of these with `$OPENCODE_DISABLE_PROJECT_CONFIG` `1` or `true`);
---last `~/.opencode/opencode.json` and `opencode.jsonc`. Not `OPENCODE_CONFIG_DIR`, a remote or a
---managed config. Reads no file (only looks for the git root).
---@param cwd string
---@param env table<string, string|vim.NIL> the agent's environment
---@return string[] paths absolute, each once
function M.config_files(cwd, env)
  local paths, seen = {}, {}
  local function add(path)
    path = vim.fs.normalize(vim.fs.abspath(path), { expand_env = false })
    if not seen[path] then
      seen[path] = true
      paths[#paths + 1] = path
    end
  end
  local home = env_value(env, "HOME") or vim.uv.os_homedir() or "~"
  local global = vim.fs.joinpath(env_value(env, "XDG_CONFIG_HOME") or vim.fs.joinpath(home, ".config"), "opencode")
  for _, name in ipairs({ "config.json", "opencode.json", "opencode.jsonc" }) do
    add(vim.fs.joinpath(global, name))
  end
  local custom = env_value(env, "OPENCODE_CONFIG")
  if custom then
    add(vim.fn.isabsolutepath(custom) == 1 and custom or vim.fs.joinpath(cwd, custom))
  end
  local no_project = (env_value(env, "OPENCODE_DISABLE_PROJECT_CONFIG") or ""):lower()
  -- From cwd up to the stop (or the root), then turned root first.
  local dirs = {}
  if no_project ~= "1" and no_project ~= "true" then
    local start = vim.fs.normalize(vim.fs.abspath(cwd), { expand_env = false })
    local stop = util.git_root(start)
    local dir = start
    while true do
      table.insert(dirs, 1, dir)
      local parent = vim.fs.dirname(dir)
      if dir == stop or parent == nil or parent == dir then
        break
      end
      dir = parent
    end
  end
  for _, sub in ipairs({ "", ".opencode" }) do
    for _, each in ipairs(dirs) do
      for _, name in ipairs({ "opencode.json", "opencode.jsonc" }) do
        add(vim.fs.joinpath(each, sub, name))
      end
    end
  end
  for _, name in ipairs({ "opencode.json", "opencode.jsonc" }) do
    add(vim.fs.joinpath(home, ".opencode", name))
  end
  return paths
end

---Whether a config file's `skills` (decoded) gives v1 paths: a non-empty `paths` list, or a list
---(the v2 shape, which v1 lowers to `{ paths, urls }` from 1.18.24) with an entry that is not an
---`http://` or `https://` URL, split as merge_skills splits one.
---@param skills any
---@return boolean
local function file_skill_paths(skills)
  if type(skills) ~= "table" then
    return false
  end
  if is_object(skills) then
    local paths = skills.paths
    return type(paths) == "table" and vim.islist(paths) and #paths > 0
  end
  for _, entry in ipairs(skills) do
    if type(entry) == "string" and not entry:lower():find("^https?://") then
      return true
    end
  end
  return false
end

---Report each of the user's opencode v1 config files (M.config_files) that sets a non-empty
---`skills.paths` (or a list of `skills` with a path: file_skill_paths), which duet's replaces in v1
---(see the header): a warning each. A missing file is
---skipped; one that cannot be read or does not parse (as JSONC) is one info line.
---@param cwd string
---@param env table<string, string|vim.NIL> the agent's environment
local function report_skill_paths(cwd, env)
  local jsonc = require("duet.agents.opencode.jsonc")
  for _, path in ipairs(M.config_files(cwd, env)) do
    local text, err, code = require("duet.fsread").read(path)
    local value
    if text then
      value, err = jsonc.decode(text)
    end
    if err and code ~= "ENOENT" then
      vim.health.info(("cannot read the opencode config %s, so not whether it sets skills.paths: %s"):format(path, err))
    elseif is_object(value) and file_skill_paths(value.skills) then
      vim.health.warn(
        ("%s sets skills.paths: opencode 1.x replaces them with duet's, so those skills don't load in duet sessions"):format(
          path
        ),
        {
          ("List them in agents.opencode.env.%s's skills.paths: duet adds its own to them"):format(M.CONFIG_ENV),
        }
      )
    end
  end
end

---Warn that duet cannot tell v1 from v2 (`opencode --version` failed, or printed no version or one
---of neither product's major): it gives the agent no skills and no status plugin, and starts it
---without M.STANDALONE_FLAG, so a v2 attaches to opencode's background service and gets none of
---duet's config. When `flags` (the user's `cmd` and `args`) pick v2's server already
---(server_choice): with `--standalone`, only what duet gives none of; with `--server`, that a v2
---then gets none of duet's config either.
---@param flags string[]
---@param skills boolean the `skills` option
local function report_unknown_product(flags, skills)
  local none = skills and "no skills and no agent status" or "no agent status"
  local choice = server_choice(flags)
  if choice == "standalone" then
    vim.health.warn(("cannot tell opencode v1 from v2 by its version: duet gives it %s"):format(none))
    return
  end
  if choice == "server" then
    vim.health.warn(
      ("cannot tell opencode v1 from v2 by its version: duet gives it %s, and opencode 2.x with --server gets none of duet's config (MCP server, prompt, skills, status)"):format(
        none
      ),
      { ("Drop --server from agents.opencode: duet runs opencode 2.x with %s"):format(M.STANDALONE_FLAG) }
    )
    return
  end
  vim.health.warn(
    ("cannot tell opencode v1 from v2 by its version: duet starts it without %s, so opencode 2.x attaches to its background service and gets none of duet's config (MCP server, prompt, skills, status); 1.x gets %s"):format(
      M.STANDALONE_FLAG,
      none
    ),
    {
      ("If it is opencode 2.x, add %s to agents.opencode.args"):format(M.STANDALONE_FLAG),
      "Or make your cmd print opencode's own `--version` answer",
    }
  )
end

---Report the CLI version: the whole `cmd` (a wrapper such as `npx …` reports the agent's) plus
---`--version`, with a short timeout, in the environment a session's agent gets (the editor's, with
---`env`), as the product and version (M.product); a warning when it takes no skills (a v1 older
---than 1.1.43) while the `skills` option is on, one when a v1 older than 1.1.1 gets no status
---plugin, one when a v2 runs with the user's `--server` (server_choice), which gets none of duet's
---config, and one, whatever the `skills` option, when duet cannot tell v1 from v2 (the check
---failed, no version, one of neither major: report_unknown_product). With a v1 that takes skills
---and the `skills` option on, a warning for each of the user's config files (M.config_files, from
---the session's root and the agent's environment) that sets `skills.paths`, which duet's replaces
---(report_skill_paths). Then the config the user gives: an `OPENCODE_CONFIG_CONTENT` in
---`agents.opencode.env` that duet cannot merge (not a JSON object, a `skills` of another shape, a
---`plugin` or `plugins` that is not a list; for a read-only side session, a `permission` that is
---not an object or a string, a `permissions` or `policies` that is not a list) is an error, with
---advice for each of those keys of its own; one only in the editor's environment is a warning,
---since duet's replaces it in the sessions it starts.
function M:health()
  local cli = require("duet.agents.probe").new(self)
  local probed = cli:version()
  local skills = require("duet.config").get().skills
  local flags = vim.list_extend(vim.deepcopy(self.cmd), self.args or {})
  -- The product that runs, when its version tells: the user's config is checked for it alone.
  ---@type duet.agents.opencode.Product|nil
  local product
  if probed.out then
    local version = M.parse_version(probed.out)
    product = M.product(probed.out)
    if product then
      vim.health.ok(("%s %s"):format(product.label, product.version))
      if skills and product.major == 1 and not vim.version.ge(product.version, M.SKILLS_SINCE_V1) then
        vim.health.warn(
          ("skills need opencode v1 %s or later: duet gives this one none"):format(M.SKILLS_SINCE_V1),
          { "Update opencode" }
        )
      end
      if product.major == 1 and not vim.version.ge(product.version, M.STATUS_SINCE_V1) then
        vim.health.warn(
          ("the agent status needs opencode v1 %s or later: duet reports none for this one"):format(M.STATUS_SINCE_V1),
          { "Update opencode" }
        )
      end
      if product.major == 2 and server_choice(flags) == "server" then
        vim.health.warn(
          "opencode 2.x with --server gets none of duet's config (MCP server, prompt, skills, status)",
          { ("Drop --server from agents.opencode: duet runs opencode 2.x with %s"):format(M.STANDALONE_FLAG) }
        )
      end
    elseif version then
      vim.health.ok("opencode version: " .. version)
    else
      vim.health.warn(probed.label .. " printed no version")
    end
  end
  if not product then
    report_unknown_product(flags, skills)
  end

  -- Only a v1 that takes skills gets duet's `skills.paths`, which replaces the user's own.
  if skills and product and product.major == 1 and vim.version.ge(product.version, M.SKILLS_SINCE_V1) then
    -- From where duet starts opencode: the session's root.
    report_skill_paths(require("duet.terminal").root(), cli.env)
  end

  local user = (self.env or {})[M.CONFIG_ENV]
  if type(user) == "string" then
    local err = M.check_user_config(user, product and product.major)
    if err and err:find("`skills", 1, true) then
      vim.health.error(err, {
        "Give `skills` as an object of `paths` and `urls`, each a list of strings, or as a list of strings",
      })
    elseif err and err:find("`plugin`", 1, true) then
      vim.health.error(err, { "Give `plugin` as a list of strings" })
    elseif err and err:find("`plugins`", 1, true) then
      vim.health.error(err, { "Give `plugins` as a list" })
    elseif err and err:find("`permission`", 1, true) then
      vim.health.error(err, {
        "Give `permission` as an object of rules, or as a string for every tool: a review's side conversation adds duet's edit deny to it",
      })
    elseif err and (err:find("`permissions`", 1, true) or err:find("`policies`", 1, true)) then
      local key = err:find("`permissions`", 1, true) and "permissions" or "policies"
      vim.health.error(err, {
        ("Give `%s` as a list: a review's side conversation adds duet's edit deny to it"):format(key),
      })
    elseif err then
      vim.health.error(err, {
        "duet merges it with its own config: write it as plain JSON (no comments), an object",
        "Or move it to a file and point OPENCODE_CONFIG at it",
      })
    end
  elseif (vim.env[M.CONFIG_ENV] or "") ~= "" then
    vim.health.warn(
      ("%s is set in Neovim's environment: duet's own config replaces it in the sessions it starts"):format(
        M.CONFIG_ENV
      ),
      {
        ("Set it in agents.opencode.env.%s instead: duet merges that with its own"):format(M.CONFIG_ENV),
      }
    )
  end
end

return M
