---@brief Terminal key actions: the one table of what a key in `terminal.keys` can do.
--- Config validation and the defaults, the terminal's mappings and the links module all
--- read it, so an action added here is accepted, listed in the error and mapped with no other
--- change. Its `defaults` count only for an action there when duet.config loads.
--- Loads nothing at load time: each action requires what it needs when it runs.

local M = {}

---@class duet.terminal.KeyAction
---@field name string the action's name in `terminal.keys`
---@field desc string the mapping's description
---@field modes string[] modes it is mapped in
---@field fn? fun(session: duet.Session, lhs: string) runs on the key (`lhs`: the key mapped)
---@field rhs? string mapped as is, instead of `fn`
---@field defaults? string[] keys bound to it by default
---@field variants? fun(lhs: string): string[] more keys mapped along with `lhs`, unless `terminal.keys` names them
---@field click? boolean opens a link with a mouse click: its keys are also mapped in Normal mode in every window, and the links health reports them (see duet.links.mouse)

---The actions, in the order the error for an unknown one lists them.
---@type duet.terminal.KeyAction[]
M.actions = {
  {
    name = "normal_mode",
    desc = "duet: leave terminal mode",
    modes = { "t" },
    rhs = [[<C-\><C-n>]],
    defaults = { "<C-q>" },
  },
  {
    name = "hide",
    desc = "duet: hide the agent terminal",
    modes = { "t", "n" },
    fn = function(session)
      session:hide()
    end,
  },
  {
    name = "open_link",
    desc = "duet: open the file link under the cursor",
    modes = { "n" },
    fn = function(_, lhs)
      -- <CR> still moves down where there is nothing to open. Other keys say so: their
      -- built-in action fails in a terminal (gf) or would surprise.
      local enter = vim.keycode(lhs) == vim.keycode("<CR>")
      require("duet.links").follow({ fallback = enter and lhs or nil })
    end,
    defaults = { "gf", "<CR>" },
  },
  {
    name = "open_link_mouse",
    desc = "duet: open the file link clicked",
    -- A Terminal-mode mapping gets the click before the agent, even one that tracks the
    -- mouse, so links open without leaving Terminal mode first.
    modes = { "t", "n" },
    fn = function(_, lhs)
      require("duet.links").click(lhs)
    end,
    defaults = { "<C-LeftMouse>" },
    -- A CTRL-click right after a plain click at the same place is `<2-C-LeftMouse>`.
    variants = function(lhs)
      return require("duet.links").counted_clicks(lhs)
    end,
    click = true,
  },
  {
    name = "next_link",
    desc = "duet: next file link",
    modes = { "n" },
    fn = function()
      require("duet.links").jump(1)
    end,
    defaults = { "]l" },
  },
  {
    name = "prev_link",
    desc = "duet: previous file link",
    modes = { "n" },
    fn = function()
      require("duet.links").jump(-1)
    end,
    defaults = { "[l" },
  },
}

---The action named `name`.
---@param name any
---@return duet.terminal.KeyAction|nil
function M.get(name)
  for _, action in ipairs(M.actions) do
    if action.name == name then
      return action
    end
  end
  return nil
end

---Whether `v` is a valid value in `terminal.keys`: an action's name or false.
---@param v any
---@return boolean
function M.valid(v)
  return v == false or (type(v) == "string" and M.get(v) ~= nil)
end

---What `terminal.keys` takes, for the validation error: `"a", "b" or false`.
---@return string
function M.describe()
  local names = {}
  for _, action in ipairs(M.actions) do
    names[#names + 1] = ("%q"):format(action.name)
  end
  return table.concat(names, ", ") .. " or false"
end

---The default `terminal.keys`: each action's default keys.
---@return table<string, string>
function M.defaults()
  local keys = {}
  for _, action in ipairs(M.actions) do
    for _, lhs in ipairs(action.defaults or {}) do
      keys[lhs] = action.name
    end
  end
  return keys
end

---The current `terminal.keys`, read at call time.
---@return table<string, string|false>
local function configured()
  return require("duet.config").get().terminal.keys
end

---The keys bound to an action in `terminal.keys`, as `{ [lhs] = action }`; keys turned
---off with false are left out. With `filter`, only the actions it accepts.
---@param filter? fun(action: duet.terminal.KeyAction): boolean
---@return table<string, duet.terminal.KeyAction>
function M.bound(filter)
  local keys = {}
  for lhs, name in pairs(configured()) do
    local action = name and M.get(name)
    if action and (not filter or filter(action)) then
      keys[lhs] = action
    end
  end
  return keys
end

---Map `terminal.keys` in the session's terminal buffer. Returns the keys of the actions
---that open a link with a click, for duet.links.mouse to map in every window.
---@param session duet.Session
---@return string[] clicks
function M.map(session)
  local keys = configured()
  local named = {} -- keys in terminal.keys, even turned off: variants don't replace them
  for lhs in pairs(keys) do
    named[vim.keycode(lhs)] = true
  end
  local clicks = {}
  for lhs, action in pairs(M.bound()) do
    local all = { lhs }
    for _, variant in ipairs(action.variants and action.variants(lhs) or {}) do
      if not named[vim.keycode(variant)] then
        all[#all + 1] = variant
      end
    end
    for _, key in ipairs(all) do
      local rhs = action.rhs or function()
        action.fn(session, key)
      end
      vim.keymap.set(action.modes, key, rhs, { buffer = session.buf, desc = action.desc })
      if action.click then
        clicks[#clicks + 1] = key
      end
    end
  end
  return clicks
end

return M
