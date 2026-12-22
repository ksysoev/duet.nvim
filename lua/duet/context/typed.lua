---@brief Placeholders typed in the agent's own prompt: the hook `prompt_context`'s handler.
--- An agent with `capabilities.prompt_hook` runs duet's hook `prompt_context` (`bridge/hook.lua`)
--- when the user submits a prompt; Claude Code runs it as a synchronous UserPromptSubmit hook, pi
--- from duet's extension on `before_agent_start`. The adapter knows the agent's formats:
--- `read_prompt` finds the prompt in the payload, `prompt_context` words the answer. Each registered `{name}` typed in the prompt (built-in and
--- user providers, |duet.context.names()|) gets one section, in prompt order and once, as
--- `get_context` renders it (duet.tools.get_context.render()), under M.HEADING; the prompt itself
--- is not changed. A prompt with none, and anything that goes wrong, adds nothing: the agent goes
--- on as without duet. See |duet-context-typed|.

local M = {}

-- The line above the sections in the context added to the prompt.
M.HEADING =
  "Editor context for the placeholders in the user's prompt (from duet; it is current, so they need no `get_context` call):"

---The names of the placeholders typed in `text` that are in `known`, in order, each once. Pure.
---@param text string
---@param known string[] the registered provider names
---@return string[]
function M.names_in(text, known)
  local names, seen = {}, {}
  for name in text:gmatch("{([%w_]+)}") do
    if not seen[name] and vim.list_contains(known, name) then
      seen[name] = true
      names[#names + 1] = name
    end
  end
  return names
end

---Run the hook `prompt_context` (duet.broker's, from the agent through `bridge/hook.lua`): the
---context of the placeholders typed in the prompt of `payload`, read by the session's adapter
---(duet.agents.read_prompt()), answered in the agent's format (duet.agents.prompt_context()).
---A session duet does not know, a payload with no prompt, or a prompt with no registered
---placeholder adds nothing (logged). Never fails.
---@param payload any the hook's payload
---@param req duet.broker.Request
---@return duet.broker.HookResult
function M.hook(payload, req)
  local log = require("duet.log")
  local ok, result = pcall(function()
    local root, session, err = require("duet.tools.common").session(req, "strict", "prompt")
    if not root or not session then
      log.debug("prompt: %s", err or "no session")
      return nil
    end
    local agents = require("duet.agents")
    local text, read_err = agents.read_prompt(session.agent, payload)
    if not text then
      log.debug("prompt: session %s: %s", session.id, read_err)
      return nil
    end
    local names = M.names_in(text, require("duet.context").names())
    if #names == 0 then
      return nil
    end
    local body = require("duet.tools.get_context").render(names, root)
    return agents.prompt_context(session.agent, M.HEADING .. "\n\n" .. body, payload)
  end)
  if not ok then
    log.error("prompt: the hook failed: %s", result)
    return { exit_code = 0 }
  end
  return result or { exit_code = 0 }
end

return M
