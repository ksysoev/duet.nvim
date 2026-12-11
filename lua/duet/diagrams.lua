---@brief Mermaid diagrams in a markdown text drawn as text: fences() finds the ```mermaid
--- fenced blocks of a text (pure), render() runs an external CLI on a diagram's source and gives
--- its output as lines (async, cached). The CLI is `diagrams.cmd`, else the first of mmdflux and
--- mermaid-ascii on PATH; it reads the source on stdin and runs with NO_COLOR=1. A failure gives
--- nil and why, logged, never notified: the caller shows the Mermaid source instead. See
--- |duet-diagrams|.

local M = {}

---A ```mermaid fenced block of a text.
---@class duet.diagrams.Fence
---@field source string the lines between its fences, the opening fence's indent of spaces dropped, joined with "\n"
---@field first integer the line of its opening fence (1-based)
---@field last integer the line of its closing fence (1-based)

-- The CLIs looked for on PATH when diagrams.cmd is unset, in this order.
M.RENDERERS = { "mmdflux", "mermaid-ascii" }

---The ```mermaid (or ~~~mermaid, any case) fenced blocks of `text`, in order. A fence inside
---another fenced block is that block's text; a block that is never closed is left out.
---@param text string
---@return duet.diagrams.Fence[]
function M.fences(text)
  local markdown = require("duet.review.markdown")
  local out = {} ---@type duet.diagrams.Fence[]
  local open ---@type { char: string, length: integer, indent: integer, mermaid: boolean, first: integer, lines: string[] }|nil
  for i, line in ipairs(vim.split(text, "\n", { plain = true })) do
    if open then
      if markdown.fence_closes(line, open.char, open.length) then
        if open.mermaid then
          out[#out + 1] = { source = table.concat(open.lines, "\n"), first = open.first, last = i }
        end
        open = nil
      elseif open.mermaid then
        -- CommonMark: up to the opening fence's indent of spaces dropped from each line.
        local spaces = #line:match("^ *")
        open.lines[#open.lines + 1] = line:sub(math.min(spaces, open.indent) + 1)
      end
    else
      local char, length, info, indent = markdown.fence_open(line)
      if char and length and info and indent then
        local word = (info:match("^%S+") or ""):lower()
        open = { char = char, length = length, indent = indent, mermaid = word == "mermaid", first = i, lines = {} }
      end
    end
  end
  return out
end

---The command a render runs, from `diagrams.cmd` (read now): a copy of it, or the first of
---M.RENDERERS on PATH; nil and why when rendering is off or no renderer can run.
---@return string[]|nil argv
---@return string|nil err
function M.resolve()
  local cmd = require("duet.config").get().diagrams.cmd
  if cmd == false then
    return nil, "diagrams: rendering is off (diagrams.cmd = false)"
  end
  if cmd == nil then
    for _, name in ipairs(M.RENDERERS) do
      if vim.fn.executable(name) == 1 then
        return { name }
      end
    end
    return nil,
      ("diagrams: no renderer: neither %s is on PATH (see :checkhealth duet)"):format(
        table.concat(M.RENDERERS, " nor ")
      )
  end
  if vim.fn.executable(cmd[1]) ~= 1 then
    return nil, ("diagrams: %s (diagrams.cmd) is not executable"):format(cmd[1])
  end
  local argv = vim.deepcopy(cmd) ---@type string[]
  return argv
end

-- The lines of each source rendered, by command and source (key()).
---@type table<string, string[]>
local cache = {}

-- The callbacks of the renders running, by key(): a render of the same source and command
-- while one runs waits for it.
---@type table<string, fun(lines: string[]|nil, err: string|nil)[]>
local running = {}

---The cache key of `source` rendered by `argv`.
---@param argv string[]
---@param source string
---@return string
local function key(argv, source)
  return table.concat(argv, "\0") .. "\0\0" .. source
end

---`text` without terminal escape sequences: CSI (colors), OSC (titles, links) and the others.
---@param text string
---@return string
local function strip_escapes(text)
  text = text:gsub("\27%].-\7", ""):gsub("\27%].-\27\\", "")
  text = text:gsub("\27%[[0-?]*[ -/]*[@-~]", "")
  text = text:gsub("\27.?", "")
  return text
end

---The lines of a renderer's stdout: escape sequences and carriage returns dropped, each line
---valid UTF-8, the blank lines at the end left out.
---@param stdout string
---@return string[]
local function lines_of(stdout)
  local utf8 = require("duet.utf8")
  local lines = vim.split(strip_escapes(stdout):gsub("\r", ""), "\n", { plain = true })
  while #lines > 0 and not lines[#lines]:find("%S") do
    lines[#lines] = nil
  end
  for i, line in ipairs(lines) do
    lines[i] = utf8.repair(line)
  end
  return lines
end

---The first non-blank line of `text`, trimmed, or nil.
---@param text string|nil
---@return string|nil
local function first_line(text)
  for line in (text or ""):gmatch("[^\n]+") do
    if line:find("%S") then
      return require("duet.util").shorten(require("duet.utf8").repair(vim.trim(line)), 200)
    end
  end
  return nil
end

---What a finished render gives: its lines, or nil and why.
---@param argv string[]
---@param result vim.SystemCompleted
---@param timeout_ms integer
---@return string[]|nil lines
---@return string|nil err
local function outcome(argv, result, timeout_ms)
  local name = argv[1]
  if result.code == 124 then
    return nil, ("diagrams: %s timed out after %d ms"):format(name, timeout_ms)
  end
  if result.signal and result.signal ~= 0 then
    return nil, ("diagrams: %s was killed by signal %d"):format(name, result.signal)
  end
  if result.code ~= 0 then
    local why = first_line(result.stderr)
    return nil, ("diagrams: %s exited with code %d%s"):format(name, result.code, why and (": " .. why) or "")
  end
  local lines = lines_of(result.stdout or "")
  if #lines == 0 then
    return nil, ("diagrams: %s printed nothing"):format(name)
  end
  return lines
end

---Give `lines` or `err` to each callback waiting for `k`, on this turn (the caller's is a later
---one); a failure logged.
---@param k string
---@param lines string[]|nil
---@param err string|nil
local function settle(k, lines, err)
  local callbacks = running[k] or {}
  running[k] = nil
  if lines then
    cache[k] = lines
  else
    require("duet.log").info("%s", err)
  end
  for _, cb in ipairs(callbacks) do
    local ok, cb_err = pcall(cb, lines and vim.deepcopy(lines), err)
    if not ok then
      require("duet.log").error("diagrams: a render's callback failed: %s", cb_err)
    end
  end
end

---Render a Mermaid diagram's source to text lines with the renderer (M.resolve()): `cb(lines)`,
---or `cb(nil, why)` (one line, `diagrams: …`, logged, never notified), always on a later turn of
---the main loop. The renderer gets `source` on stdin and NO_COLOR=1, and `diagrams.timeout_ms` to
---finish. A source rendered before by the same command gives its lines again without running it;
---a failure is not kept, so the next render runs the command again.
---@param source string
---@param cb fun(lines: string[]|nil, err: string|nil)
function M.render(source, cb)
  local argv, err = M.resolve()
  if not argv then
    vim.schedule(function()
      require("duet.log").info("%s", err)
      cb(nil, err)
    end)
    return
  end
  local k = key(argv, source)
  local hit = cache[k]
  if hit then
    vim.schedule(function()
      cb(vim.deepcopy(hit))
    end)
    return
  end
  if running[k] then
    table.insert(running[k], cb)
    return
  end
  running[k] = { cb }
  local timeout_ms = require("duet.config").get().diagrams.timeout_ms
  local ok, started = pcall(vim.system, argv, {
    stdin = source,
    text = true,
    timeout = timeout_ms,
    env = { NO_COLOR = "1" },
  }, function(result)
    vim.schedule(function()
      settle(k, outcome(argv, result, timeout_ms))
    end)
  end)
  if not ok then
    local why = ("diagrams: %s"):format(require("duet.util").error_message(started))
    vim.schedule(function()
      settle(k, nil, why)
    end)
  end
end

---The `diagrams` section of :checkhealth duet: the renderer a render would run. Runs none.
function M.health()
  local cmd = require("duet.config").get().diagrams.cmd
  if cmd == false then
    vim.health.info("rendering is off (diagrams.cmd = false): diagrams are shown as Mermaid source")
    return
  end
  if cmd == nil then
    for _, name in ipairs(M.RENDERERS) do
      if vim.fn.executable(name) == 1 then
        vim.health.ok(("%s: %s"):format(name, vim.fn.exepath(name)))
        return
      end
    end
    vim.health.warn("neither mmdflux nor mermaid-ascii is on PATH, so diagrams are shown as Mermaid source", {
      "Install mmdflux (flowchart, sequence, class, state): `cargo install mmdflux`, or "
        .. "`brew install kevinswiber/mmdflux/mmdflux`",
      "Or install mermaid-ascii (flowchart, sequence, ER): `go install github.com/AlexanderGrooff/mermaid-ascii@latest`",
      "Or set diagrams.cmd to a command that reads Mermaid on stdin and prints text",
    })
    return
  end
  local shown = table.concat(cmd, " ")
  if vim.fn.executable(cmd[1]) == 1 then
    vim.health.ok(("`%s` (diagrams.cmd): %s"):format(shown, vim.fn.exepath(cmd[1])))
  else
    vim.health.warn(
      ("`%s` (diagrams.cmd): %s is not executable, so diagrams are shown as Mermaid source"):format(shown, cmd[1]),
      { "Install it, or fix diagrams.cmd, or leave it unset to use mmdflux or mermaid-ascii from PATH" }
    )
  end
end

return M
