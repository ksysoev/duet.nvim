---@mod duet duet.nvim
---@brief Pair with AI coding agents inside Neovim.
--- This module stays thin: public functions require their feature module when called.

local M = {}

---Configure duet. Calling it is optional; without it the defaults apply.
---See |duet-config|.
---@param opts? duet.Config|table user options, merged over the defaults
---@return boolean|nil ok
---@return string|nil err validation error, also shown to the user
function M.setup(opts)
  local ok, err = require("duet.config").setup(opts)
  -- The terminal title (|duet-title|): loaded only when it is on, or was on (to put the
  -- user's title back).
  if ok and (require("duet.config").get().title.enabled or package.loaded["duet.title"]) then
    require("duet.title").setup()
  end
  return ok, err
end

---Toggle the agent terminal for the current project. See |duet.toggle()|.
---@param agent? string agent name
---@return duet.Session|nil
---@return string|nil err
function M.toggle(agent)
  return require("duet.terminal").toggle(agent)
end

---Open and focus the agent terminal, starting the agent if needed. See |duet.open()|.
---@param agent? string agent name
---@return duet.Session|nil
---@return string|nil err
function M.open(agent)
  return require("duet.terminal").open(agent)
end

---Hide the agent terminal, or stop the agent with `opts.stop`. See |duet.close()|.
---@param opts? { stop?: boolean, agent?: string }
---@return boolean|nil ok
---@return string|nil err
function M.close(opts)
  return require("duet.terminal").close(opts)
end

---Send text to the agent as one paste, and submit it unless `opts.submit` is false.
---Starts the agent if needed. Returns once the text is queued. See |duet.send()|.
---@param text string
---@param opts? duet.SendOpts
---@return boolean|nil ok
---@return string|nil err
function M.send(text, opts)
  return require("duet.send").send(text, opts)
end

---Send prompt template `name` (see |duet-config-prompts|) with the current context: the
---visual selection when called from visual mode. See |duet.ask()|.
---@param name string
---@param opts? duet.AskOpts
---@return boolean|nil ok
---@return string|nil err
function M.ask(name, opts)
  opts = vim.deepcopy(opts or {})
  local context = require("duet.context")
  local prompts = require("duet.context.prompts")
  -- An unknown prompt is reported first, by prompts.ask(), before the agent is resolved.
  if not opts.ctx and prompts.get(name) then
    local err
    opts.ctx, err = context.capture({ agent = opts.agent })
    if not opts.ctx then
      context.leave_visual()
      return nil, err
    end
  end
  context.leave_visual()
  return prompts.ask(name, opts)
end

---Show a document: `opts.content` in a scratch buffer (markdown by default), or the file at
---`opts.path`, read-only, in the tab's document window. See |duet.show()|.
---@param opts duet.ShowOpts
---@return integer|nil buf
---@return string|nil err
function M.show(opts)
  return require("duet.show").show(opts)
end

---The status of the current session (the one in the current buffer, else the project's most
---recently used) for a statusline: e.g. `󰚩 busy`, and its highlight group. An empty string without
---a session; loads nothing then. See |duet.status()|.
---@param opts? duet.StatusTextOpts `icons = false` drops the icon, `highlight = true` wraps the text in its group
---@return string text
---@return string|nil hl the highlight group, nil without a session
function M.status(opts)
  -- No session before duet.terminal has loaded: a statusline need not load it.
  if not package.loaded["duet.terminal"] then
    return ""
  end
  local status = require("duet.status")
  local session = status.current()
  if not session then
    return ""
  end
  return status.text(status.get(session), opts)
end

---Expand the `{name}` placeholders in `template` with the current context: the visual
---selection when called from visual mode. Nothing is sent. See |duet.render()|.
---@param template string
---@return string text
---@return duet.RenderInfo info which placeholders were used, and which were empty
function M.render(template)
  vim.validate("template", template, "string")
  local context = require("duet.context")
  -- Without an agent name, capture() can't fail.
  return context.render(template, assert(context.capture()))
end

return M
