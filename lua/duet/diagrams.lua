---@brief Mermaid diagrams in a markdown text drawn as text: fences() finds the ```mermaid
--- fenced blocks of a text (pure), render() runs an external CLI on a diagram's source and gives
--- its output as lines (async, cached). The CLI is `diagrams.cmd`, else the first of mmdflux and
--- mermaid-ascii on PATH; it reads the source on stdin and runs with NO_COLOR=1. A failure gives
--- nil and why, logged, never notified: the caller shows the Mermaid source instead. See
--- |duet-diagrams|.

local M = {}

---A ```mermaid fenced block of a text.
---@class duet.diagrams.Fence
---@field source string the lines between its fences, the opening fence's indent of white space dropped, joined with "\n"
---@field first integer the line of its opening fence: 1-based, of `text` as given to fences() (split on "\n", nothing trimmed)
---@field last integer the line of its closing fence, counted as `first`

-- The CLIs looked for on PATH when diagrams.cmd is unset, in this order.
M.RENDERERS = { "mmdflux", "mermaid-ascii" }

---The ```mermaid (or ~~~mermaid, any case) fenced blocks of `text`, in order. A fence inside
---another fenced block is that block's text; a block that is never closed is left out. The fences
---are read with duet.review.markdown's fence_open() and fence_closes(), as its render() reads them.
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
        -- CommonMark: up to the opening fence's indent of white space dropped from each line.
        local spaces = #line:match("^%s*")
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
---M.RENDERERS on PATH; nil and why when rendering is off or no renderer can run, and whether
---that is expected (off, or none installed: a render logs it at info, the others at warn).
---@return string[]|nil argv
---@return string|nil err
---@return boolean|nil expected
function M.resolve()
  local cmd = require("duet.config").get().diagrams.cmd
  if cmd == false then
    return nil, "diagrams: rendering is off (diagrams.cmd = false)", true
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
      ),
      true
  end
  if vim.fn.executable(cmd[1]) ~= 1 then
    return nil, ("diagrams: %s (diagrams.cmd) is not executable"):format(cmd[1]), false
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

---`text` without terminal escape sequences: OSC (titles, links; each up to its own BEL or ST),
---CSI (colors), a character set's designation (`ESC ( B`), and any other ESC with the character
---after it, never a line end.
---@param text string
---@return string
local function strip_escapes(text)
  text = text:gsub("\27%][^\7\27]*\7", ""):gsub("\27%][^\7\27]*\27\\", "")
  text = text:gsub("\27%[[0-?]*[ -/]*[@-~]", "")
  text = text:gsub("\27[()]%w", "")
  text = text:gsub("\27[^\n]?", "")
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

---The first non-blank line of `text`, without escape sequences, trimmed, or nil.
---@param text string|nil
---@return string|nil
local function first_line(text)
  for line in strip_escapes(text or ""):gmatch("[^\n]+") do
    if line:find("%S") then
      return require("duet.util").shorten(require("duet.utf8").repair(vim.trim(line)), 200)
    end
  end
  return nil
end

---What a finished render gives: its lines, or nil and why.
---@param argv string[]
---@param result vim.SystemCompleted
---@return string[]|nil lines
---@return string|nil err
local function outcome(argv, result)
  local name = argv[1]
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

---Call a render's callback; an error in it is logged.
---@param cb fun(lines: string[]|nil, err: string|nil)
---@param lines string[]|nil
---@param err string|nil
local function call(cb, lines, err)
  local ok, cb_err = pcall(cb, lines, err)
  if not ok then
    require("duet.log").error("diagrams: a render's callback failed: %s", cb_err)
  end
end

---Give `lines` or `err` to each callback waiting for `k`, on this turn (the caller's is a later
---one); a failure logged at warn.
---@param k string
---@param lines string[]|nil
---@param err string|nil
local function settle(k, lines, err)
  local callbacks = running[k] or {}
  running[k] = nil
  if lines then
    cache[k] = lines
  else
    require("duet.log").warn("%s", err)
  end
  for _, cb in ipairs(callbacks) do
    call(cb, lines and vim.deepcopy(lines), err)
  end
end

---Render a Mermaid diagram's source to text lines with the renderer (M.resolve()): `cb(lines)`,
---or `cb(nil, why)` (one line, `diagrams: …`, logged, never notified), always on a later turn of
---the main loop. The renderer gets `source` on stdin and NO_COLOR=1; one still running after
---`diagrams.timeout_ms` is killed (SIGKILL) and the render fails then, whatever its children do
---(a util.poll, not vim.system's timeout; the run's later exit is ignored).
---A source rendered before by the same command gives its lines again without running it; a
---failure is not kept, so the next render runs the command again.
---@param source string
---@param cb fun(lines: string[]|nil, err: string|nil)
function M.render(source, cb)
  local argv, err, expected = M.resolve()
  if not argv then
    vim.schedule(function()
      local log = require("duet.log")
      if expected then
        log.info("%s", err)
      else
        log.warn("%s", err)
      end
      call(cb, nil, err)
    end)
    return
  end
  local k = key(argv, source)
  local hit = cache[k]
  if hit then
    vim.schedule(function()
      call(cb, vim.deepcopy(hit))
    end)
    return
  end
  if running[k] then
    table.insert(running[k], cb)
    return
  end
  running[k] = { cb }
  local timeout_ms = require("duet.config").get().diagrams.timeout_ms
  -- This run's end: its outcome or its timeout, whichever comes first; the other is ignored.
  local ended = false
  local deadline ---@type duet.Poll|nil
  ---@param lines string[]|nil
  ---@param why string|nil
  local function finish(lines, why)
    if ended then
      return
    end
    ended = true
    if deadline then
      deadline:cancel()
    end
    settle(k, lines, why)
  end
  local ok, process = pcall(vim.system, argv, {
    stdin = source,
    text = true,
    env = { NO_COLOR = "1" },
  }, function(result)
    vim.schedule(function()
      finish(outcome(argv, result))
    end)
  end)
  if not ok then
    local why = ("diagrams: %s"):format(require("duet.util").error_message(process))
    vim.schedule(function()
      finish(nil, why)
    end)
    return
  end
  -- Not vim.system's own timeout: it sends SIGTERM, which a renderer may ignore, and calls back
  -- only once the output pipes close, which a child of the renderer may keep open. After the
  -- kill such a child keeps the vim.system object and its pipes until it exits; its exit is ignored.
  deadline = require("duet.util").poll(timeout_ms, function()
    return ended
  end, function(_, timed_out)
    if timed_out and not ended then
      pcall(process.kill, process, 9)
      finish(nil, ("diagrams: %s timed out after %d ms"):format(argv[1], timeout_ms))
    end
  end, { later = true, name = "diagrams" })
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
