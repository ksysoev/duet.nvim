-- The opencode adapter's typed placeholders (|duet-context-typed|): v2's plugin registers
-- opencode's session hook `prompt` when the spec has the hook `prompt_context`, runs it and
-- appends its answer (run under node); read_prompt, prompt_context and hook_off.
local MiniTest = require("mini.test")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set({
  hooks = {
    pre_case = h.reset_modules,
  },
})

local RUN = "/run/duet/s1"
local STATUS_CMD = { "/bin/nvim", "-l", "/p/bridge/hook.lua", "status" }
local PROMPT_CMD = { "/bin/nvim", "-l", "/p/bridge/hook.lua", "prompt_context" }
local REGISTER = 'registration = await ctx.session.hook("prompt", onPrompt);'

local function opencode()
  return assert(require("duet.agents").get("opencode"))
end

---A spec with the status hook on one event and, with `prompt`, the hook `prompt_context`.
---@param extra? table
---@param prompt? { command?: string[], timeout_s?: number }|false
---@return duet.LaunchSpec
local function spec(extra, prompt)
  local hooks = { { name = "status", event = "duet.started", command = STATUS_CMD, timeout_s = 30, async = true } }
  if prompt ~= false then
    prompt = prompt or {}
    hooks[#hooks + 1] = {
      name = "prompt_context",
      event = "prompt",
      command = prompt.command or PROMPT_CMD,
      timeout_s = prompt.timeout_s or 5,
    }
  end
  return vim.tbl_extend("force", { cwd = "/work", session_id = "s1", run_dir = RUN, hooks = hooks }, extra or {})
end

---The plan's file at `path`, nil without one.
---@param plan duet.LaunchPlan
---@param path string
---@return string|nil
local function file_at(plan, path)
  for _, file in ipairs(plan.files or {}) do
    if file.path == path then
      return file.content
    end
  end
  return nil
end

local PLUGIN_V2 = RUN .. "/plugins/duet-nvim-status/index.js"
local PLUGIN_V1 = RUN .. "/plugin/duet-nvim-status.js"

T["plugin_source()"] = MiniTest.new_set()

T["plugin_source()"]["v2 with the hook prompt_context registers the prompt hook, with its command and timeout"] = function()
  local source = require("duet.agents.opencode").plugin_source(spec(), 2)
  eq(source:find(REGISTER, 1, true) ~= nil, true)
  eq(source:find("const promptCommand = " .. vim.json.encode(PROMPT_CMD) .. ";", 1, true) ~= nil, true)
  eq(source:find("const promptTimeoutMs = 5000;", 1, true) ~= nil, true)
  -- The cleanup disposes of the registration.
  eq(source:find("if (registration) registration.dispose();", 1, true) ~= nil, true)
end

T["plugin_source()"]["v2 without the hook prompt_context has no prompt hook"] = function()
  local source = require("duet.agents.opencode").plugin_source(spec(nil, false), 2)
  eq(source:find("ctx.session.hook", 1, true), nil)
  eq(source:find("promptCommand", 1, true), nil)
  eq(source:find("\n    return () => abort.abort();\n", 1, true) ~= nil, true)
end

T["plugin_source()"]["v1's never has one"] = function()
  local source = require("duet.agents.opencode").plugin_source(spec(), 1)
  eq(source:find("ctx.session.hook", 1, true), nil)
  eq(source:find("promptCommand", 1, true), nil)
end

T["launch()"] = MiniTest.new_set()

local launch_cases = {
  { name = "v2: the prompt hook in v2's plugin", version = "opencode v2.6.7", path = PLUGIN_V2, prompt = true },
  { name = "v1: v1's plugin, without one", version = "1.19.6", path = PLUGIN_V1, prompt = false },
}

for _, case in ipairs(launch_cases) do
  T["launch()"][case.name] = function()
    local plan = opencode():launch(spec({ version = case.version }))
    local source = assert(file_at(plan, case.path), "no plugin file")
    eq(source:find(REGISTER, 1, true) ~= nil, case.prompt)
  end
end

T["launch()"]["v2 with the prompt hook alone still gets the plugin, with no status command"] = function()
  local s = spec({ version = "opencode v2.6.7" })
  s.hooks = { s.hooks[2] }
  local plan = opencode():launch(s)
  local source = assert(file_at(plan, PLUGIN_V2), "no plugin file")
  eq(source:find(REGISTER, 1, true) ~= nil, true)
  eq(source:find("\nconst command = null;\n", 1, true) ~= nil, true)
  eq(source:find("\nconst events = new Set([]);\n", 1, true) ~= nil, true)
  local config = plan.env.OPENCODE_CONFIG_CONTENT
  assert(type(config) == "string", "no OPENCODE_CONFIG_CONTENT")
  eq(vim.json.decode(config).plugins, { RUN .. "/plugins/duet-nvim-status" })
end

T["read_prompt()"] = MiniTest.new_set()

local read_cases = {
  {
    name = "the prompt's text",
    payload = { sessionID = "ses_1", prompt = { text = "what does {this} do?" } },
    want = "what does {this} do?",
  },
  { name = "an empty text", payload = { prompt = { text = "" } }, want = "" },
  { name = "no prompt", payload = { sessionID = "ses_1" }, err = true },
  { name = "a prompt that is a string", payload = { prompt = "x" }, err = true },
  { name = "a text that is not a string", payload = { prompt = { text = 5 } }, err = true },
  { name = "a null text", payload = { prompt = { text = vim.NIL } }, err = true },
  { name = "not an object", payload = "x", err = true },
}

for _, case in ipairs(read_cases) do
  T["read_prompt()"][case.name] = function()
    local text, err = opencode():read_prompt(case.payload)
    if case.err then
      eq({ text, err }, { nil, "prompt: no prompt in the payload" })
    else
      eq({ text, err }, { case.want, nil })
    end
  end
end

T["prompt_context()"] = MiniTest.new_set()

T["prompt_context()"]["the text as it is on stdout, exit 0"] = function()
  eq(
    opencode():prompt_context("Editor context\n\nthis: a.lua:L1"),
    { exit_code = 0, stdout = "Editor context\n\nthis: a.lua:L1" }
  )
end

T["prompt_context()"]["repairs invalid UTF-8"] = function()
  local result = opencode():prompt_context("a\255b")
  eq(result.exit_code, 0)
  eq(require("duet.utf8").find_invalid(result.stdout), nil)
end

T["hook_off()"] = MiniTest.new_set()

local off_cases = {
  { name = "v2: runs prompt_context", hook = "prompt_context", version = "opencode v2.6.7", off = false },
  { name = "v2.0.0: runs prompt_context", hook = "prompt_context", version = "opencode v2.0.0", off = false },
  { name = "v1: no prompt hook", hook = "prompt_context", version = "1.19.6", off = "opencode v1 has no prompt hook" },
  { name = "no version", hook = "prompt_context", version = nil, off = "no opencode version duet can read" },
  { name = "garbage", hook = "prompt_context", version = "garbage", off = "no opencode version duet can read" },
  { name = "neither product", hook = "prompt_context", version = "3.0.0", off = "no opencode version duet can read" },
  { name = "the status hook on v1", hook = "status", version = "1.19.6", off = false },
  { name = "the status hook without a version", hook = "status", version = nil, off = false },
}

for _, case in ipairs(off_cases) do
  T["hook_off()"][case.name] = function()
    local reason = require("duet.agents").hook_off(opencode(), case.hook, case.version)
    if case.off then
      eq(type(reason) == "string" and reason:find(case.off, 1, true) ~= nil, true)
    else
      eq(reason, nil)
    end
  end
end

-- Under node: the generated v2 plugin with a sh stub as the prompt hook's command, a fake `ctx`
-- whose `session.hook` keeps the callback, and opencode-like prompt events.

---Run v2's plugin under node: `setup` with a fake ctx (no `session` with `opts.no_session`, a
---`session.hook` that rejects with `opts.hook_rejects`), then the prompt hook's callback with each
---text of `texts` (as opencode's event: `{ sessionID, messageID, prompt = { text, files } }`),
---then the cleanup. The hook's command is a sh stub that appends `run` to a log and, by the
---payload: `{fail}` prints and exits 1, `{slow}` sleeps 5 s, `{empty}` prints blanks, else
---prints `got <payload>` and a blank line.
---@param texts string[]
---@param opts? { timeout_s?: number, no_session?: boolean, hook_rejects?: boolean }
---@return { names: string[], disposed: boolean[], results: { text: string, files: any[], returned: any }[] } out
---@return integer runs the stub's runs
local function run_under_node(texts, opts)
  opts = opts or {}
  local dir = h.tmp_dir()
  local log = dir .. "/log"
  local stub = table.concat({
    'payload=$(cat); printf "run\\n" >> "$1"',
    "case $payload in",
    "  *'{fail}'*) printf 'nope'; exit 1 ;;",
    "  *'{slow}'*) exec sleep 5 ;;",
    "  *'{empty}'*) printf '  \\n' ;;",
    '  *) printf "got %s\\n\\n" "$payload" ;;',
    "esac",
  }, "\n")
  local s = spec(nil, { command = { "/bin/sh", "-c", stub, "sh", log }, timeout_s = opts.timeout_s })
  s.hooks = { s.hooks[2] }
  vim.fn.writefile(vim.split(require("duet.agents.opencode").plugin_source(s, 2), "\n"), dir .. "/duet.mjs")
  local session = "session: { hook }"
  if opts.no_session then
    session = ""
  end
  local driver = {
    'import plugin from "./duet.mjs";',
    "const registrations = [];",
    "const hook = async (name, cb) => {",
    "  if (" .. tostring(opts.hook_rejects == true) .. ') throw new Error("no hooks");',
    "  const reg = { name, cb, disposed: false, dispose() { reg.disposed = true; } };",
    "  registrations.push(reg);",
    "  return reg;",
    "};",
    "const subscribe = ({ signal }) => ({",
    "  [Symbol.asyncIterator]: () => ({",
    '    next: () => new Promise((r) => signal.addEventListener("abort", () => r({ done: true }))),',
    "  }),",
    "});",
    "const ctx = { event: { subscribe }, " .. session .. " };",
    "const cleanup = await plugin.setup(ctx);",
    "const results = [];",
    "for (const text of " .. vim.json.encode(texts) .. ") {",
    '  const event = { sessionID: "ses_1", messageID: "msg_1", prompt: { text, files: [] }, delivery: "immediate" };',
    "  const returned = registrations.length ? await registrations[0].cb(event) : null;",
    "  results.push({ text: event.prompt.text, files: event.prompt.files, returned: returned ?? null });",
    "}",
    "cleanup();",
    "process.stdout.write(JSON.stringify({",
    "  names: registrations.map((r) => r.name),",
    "  disposed: registrations.map((r) => r.disposed),",
    "  results,",
    "}));",
  }
  vim.fn.writefile(driver, dir .. "/drive.mjs")
  local result = vim.system({ "node", dir .. "/drive.mjs" }, { text = true }):wait(h.timeout(15000))
  eq({ result.code, result.stderr }, { 0, "" })
  local runs = vim.uv.fs_stat(log) and #vim.fn.readfile(log) or 0
  return vim.json.decode(result.stdout), runs
end

---The stub's answer for `text`: what the plugin appends.
---@param text string
---@return string
local function got(text)
  -- In the plugin's key order.
  return ('got {"sessionID":"ses_1","messageID":"msg_1","prompt":{"text":%s}}'):format(vim.json.encode(text))
end

T["under node"] = MiniTest.new_set({
  hooks = {
    pre_case = function()
      if vim.fn.executable("node") == 0 then
        MiniTest.skip("no node on PATH")
      end
    end,
  },
})

T["under node"]["appends the hook's answer after a blank line; the cleanup disposes of the hook"] = function()
  local text = "what does {this} do?"
  local out, runs = run_under_node({ text })
  eq(out.names, { "prompt" })
  eq(out.results, { { text = text .. "\n\n" .. got(text), files = {}, returned = vim.NIL } })
  eq(out.disposed, { true })
  eq(runs, 1)
end

T["under node"]["a prompt with no {word} runs nothing and stays as it was"] = function()
  local texts = { "what does this do?", "a table { x = 1 }", "" }
  local out, runs = run_under_node(texts)
  eq(
    vim.tbl_map(function(r)
      return r.text
    end, out.results),
    texts
  )
  eq(runs, 0)
end

T["under node"]["a failed, empty or late hook leaves the prompt as it was"] = function()
  local texts = { "{fail} {this}", "{empty} {this}", "{slow} {this}" }
  local out, runs = run_under_node(texts, { timeout_s = 0.5 })
  eq(
    vim.tbl_map(function(r)
      return r.text
    end, out.results),
    texts
  )
  eq(runs, 3)
end

T["under node"]["no session hook API, or one that rejects: setup still works, no hook"] = function()
  local out = run_under_node({ "{this}" }, { no_session = true })
  eq({ out.names, out.results[1].text }, { {}, "{this}" })
  out = run_under_node({ "{this}" }, { hook_rejects = true })
  eq({ out.names, out.results[1].text }, { {}, "{this}" })
end

T["under node"]["a hook command that cannot start leaves the prompt as it was"] = function()
  local dir = h.tmp_dir()
  local s = spec(nil, { command = { dir .. "/no-such-command" } })
  s.hooks = { s.hooks[2] }
  vim.fn.writefile(vim.split(require("duet.agents.opencode").plugin_source(s, 2), "\n"), dir .. "/duet.mjs")
  vim.fn.writefile({
    'import plugin from "./duet.mjs";',
    "let cb;",
    "const subscribe = ({ signal }) => ({ [Symbol.asyncIterator]: () => ({",
    '  next: () => new Promise((r) => signal.addEventListener("abort", () => r({ done: true }))) }) });',
    "const cleanup = await plugin.setup({ event: { subscribe }, session: { hook: async (_, fn) => ((cb = fn), {}) } });",
    'const event = { sessionID: "s", messageID: "m", prompt: { text: "{this}" } };',
    "await cb(event);",
    "cleanup();",
    "process.stdout.write(event.prompt.text);",
  }, dir .. "/drive.mjs")
  local result = vim.system({ "node", dir .. "/drive.mjs" }, { text = true }):wait(h.timeout(15000))
  eq({ result.code, result.stdout, result.stderr }, { 0, "{this}", "" })
end

return T
