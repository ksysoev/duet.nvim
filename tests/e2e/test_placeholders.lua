-- Acceptance tests of placeholders typed in the agent's own prompt (issue #798): `:Duet` starts
-- Claude Code (the Claude-like fake) with `--settings <run dir>/settings.json`, whose synchronous
-- UserPromptSubmit hook runs duet's hook bridge `prompt_context`. The case is Claude: it runs the
-- hook's command as Claude runs it (`sh -c`, with the agent's environment), with Claude's input on
-- stdin, and reads the hook's answer, `hookSpecificOutput.additionalContext`, which holds the
-- sections `get_context` gives for the placeholders typed.
--
-- Criterion 9 (the real `claude` answers about the line without a get_context call) needs the
-- real CLI: see "Manual E2E" in the PR.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local claude, child = e.new_set({ claude = true })
T["Claude Code"] = claude

local HEADING = "Editor context for the placeholders in the user's prompt (from duet):"
local NONE = { code = 0, stdout = "", stderr = "" }

---Run the agent's prompt hook (UserPromptSubmit) with `prompt` typed, as Claude does.
---@param prompt any
---@param fields? table more of the payload
---@return { code: integer, stdout: string, stderr: string }
local function submit(prompt, fields)
  return e.claude_hook(child, "UserPromptSubmit", vim.tbl_extend("force", { prompt = prompt }, fields or {}), nil, {
    hook = "prompt_context",
  })
end

---The context a hook's answer adds, after checking that it is Claude's UserPromptSubmit answer.
---@param result { code: integer, stdout: string, stderr: string }
---@return string
local function added(result)
  eq({ result.code, result.stderr }, { 0, "" })
  local out = vim.json.decode(result.stdout).hookSpecificOutput
  eq(out.hookEventName, "UserPromptSubmit")
  return out.additionalContext
end

---What `get_context` gives for `names` now in the child, through the tool's renderer.
---@param names string[]
---@return string
local function get_context(names)
  return child.lua("return require('duet.tools.get_context').render(..., vim.fn.getcwd())", { names })
end

-- Criterion 1
claude["{this} adds the cursor line of the code window, as get_context gives it"] = function()
  e.edit(child, "src/main.lua", e.numbered(20))
  e.type(child, "12G")
  e.open_claude(child)
  local context = added(submit("what does {this} do?"))
  eq(context, HEADING .. "\n\nthis: src/main.lua:L12")
  eq(context, HEADING .. "\n\n" .. get_context({ "this" }))
end

-- Criterion 2
claude["{selection} adds the last selection made in the code window"] = function()
  e.edit(child, "src/main.lua", e.numbered(20))
  e.type(child, "5G", "V", "2j", "<Esc>", "12G")
  e.open_claude(child)
  eq(
    added(submit("explain {selection}")),
    HEADING .. "\n\nselection:\nsrc/main.lua:L5-L7\n```lua\nline 5\nline 6\nline 7\n```"
  )
end

-- Criterion 3
claude["each registered placeholder adds one section, in the prompt's order; others add none"] = function()
  e.edit(child, "src/main.lua", e.numbered(20))
  e.type(child, "5G", "V", "2j", "<Esc>", "12G")
  e.open_claude(child)
  eq(
    added(submit("{this} and {selection} and {this} and {foo}")),
    table.concat({
      HEADING,
      "this: src/main.lua:L12",
      "selection:\nsrc/main.lua:L5-L7\n```lua\nline 5\nline 6\nline 7\n```",
    }, "\n\n")
  )
end

-- Criterion 4
claude["{selection} without a selection adds selection: (none)"] = function()
  e.edit(child, "src/main.lua", e.numbered(20))
  e.open_claude(child)
  eq(added(submit("explain {selection}")), HEADING .. "\n\nselection: (none)")
end

-- Criterion 5
claude["a provider added with duet.context.register() resolves when typed"] = function()
  child.lua([[require("duet.context").register("branch", function()
    return { text = "main" }
  end)]])
  e.edit(child, "src/main.lua", e.numbered(3))
  e.open_claude(child)
  eq(added(submit("which {branch} am I on?")), HEADING .. "\n\nbranch: main")
end

-- Criterion 6
claude["a prompt with no placeholder, or only unknown ones, adds nothing"] = function()
  e.edit(child, "src/main.lua", e.numbered(3))
  e.open_claude(child)
  eq(submit("what does this do?"), NONE)
  eq(submit("a table { x = 1 } and {foo}"), NONE)
  eq(submit(""), NONE)
end

-- Criterion 7
claude["placeholders.enabled = false gives no prompt hook; the status hook stays"] = function()
  child.lua([[
    local opts = vim.deepcopy(require("duet.config").user_opts() or {})
    require("duet").setup(vim.tbl_deep_extend("force", opts, { placeholders = { enabled = false } }))
  ]])
  e.open_claude(child)
  local args = e.wait_for_info(child).args
  local at = vim.fn.index(args, "--settings")
  assert(at >= 0, "no --settings")
  local hooks = vim.json.decode(table.concat(vim.fn.readfile(args[at + 2]), "\n")).hooks
  eq(#hooks.UserPromptSubmit, 1)
  local entry = hooks.UserPromptSubmit[1].hooks[1]
  eq({ vim.endswith(entry.command, " status"), entry.async }, { true, true })
  for event, entries in pairs(hooks) do
    for _, each in ipairs(entries) do
      eq({ event, vim.endswith(each.hooks[1].command, " prompt_context") }, { event, false })
    end
  end
end

-- Criterion 8
claude["a malformed payload exits 0 with no output"] = function()
  e.edit(child, "src/main.lua", e.numbered(3))
  e.open_claude(child)
  -- A prompt that is not a string, with a placeholder elsewhere in the payload.
  eq(submit(5, { note = "{this}" }), NONE)
  -- Not a JSON object, and not JSON.
  eq(e.claude_hook(child, "UserPromptSubmit", nil, nil, { hook = "prompt_context", input = "[1, 2, {this}]" }), NONE)
  eq(e.claude_hook(child, "UserPromptSubmit", nil, nil, { hook = "prompt_context", input = "{this} {" }), NONE)
end

-- Fail open: the hook of a session duet does not know adds nothing.
claude["a session duet does not know adds nothing"] = function()
  e.edit(child, "src/main.lua", e.numbered(3))
  e.open_claude(child)
  local result = e.claude_hook(child, "UserPromptSubmit", { prompt = "what does {this} do?" }, "no-such-session", {
    hook = "prompt_context",
  })
  eq(result, NONE)
end

-- The prompt hook comes after the status one under UserPromptSubmit, and Claude waits for it.
claude["the prompt hook is a synchronous UserPromptSubmit hook after the status one"] = function()
  e.open_claude(child)
  local args = e.wait_for_info(child).args
  local at = vim.fn.index(args, "--settings")
  local hooks = vim.json.decode(table.concat(vim.fn.readfile(args[at + 2]), "\n")).hooks
  local first, second = hooks.UserPromptSubmit[1].hooks[1], hooks.UserPromptSubmit[2].hooks[1]
  eq({ vim.endswith(first.command, " status"), first.async }, { true, true })
  eq({ vim.endswith(second.command, " prompt_context"), second.async, second.timeout }, { true, nil, 5 })
end

return T
