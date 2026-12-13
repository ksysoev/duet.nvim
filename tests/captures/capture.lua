-- Write a capture file (see tests/captures/load.lua) from the screen of a live duet session
-- of the Claude Code adapter, for a manual run against the real agent CLI (tests/AGENTS.md,
-- "Manual E2E with tmux"). Run it in the Neovim that holds the session, over its --listen
-- socket:
--
--   nvim --server <sock> --remote-expr \
--     "luaeval('dofile(\"<repo>/tests/captures/capture.lua\")(_A)', ['<slug>'])"
--
-- The slug is letters, digits, `.` and `-` (e.g. `real-2.1.332-ready-start`). The list is
-- `[slug, version?, name?, note?]`; a dict `{'slug': …, 'version': …, 'name': …,
-- 'note': …, 'force': v:true}` works too, with no other keys (`force` is v:true or
-- v:false). A v:null in either leaves that option out. It takes the screen of the current
-- session (the one in the current buffer, else the most recent one for the project root;
-- an error if there is none, or its agent is not claude)
-- as the core does (duet.terminal.screen.snapshot, then the adapter's read_screen through
-- duet.agents), and writes tests/captures/claude/<slug>.screen with:
--   name     `name`, or the slug with spaces for dashes; no other capture may have it
--   version  `version`, or the agent's from a logo row `Claude Code v<version>` in the
--            terminal buffer (an error if there is none, or it is empty)
--   source   capture; size: the pty's columns x the screen's rows; cwd: the session's root
--   note     `note`, if given
--   ready/input/busy/reason  what the adapter reads now: check them by eye, they become
--            the expectation of the tests. The input range is the live box's rows as the
--            Claude screen parser finds them (duet.agents.claude.screen); busy (ready only)
--            whether the screen shows the agent working (unknown: the adapter can't tell); the
--            reason must be a string.
-- Name, version and note can't hold a line break. It won't overwrite a file unless `force`
-- is v:true. It writes a temporary file in the same directory, loads it, and only then renames
-- it into place. It returns a summary of what it wrote, with a warning when the file shows
-- the home directory or the session's root: scrub those before committing. Another capture
-- file that does not load is skipped when the name is checked.
--
-- Before committing: correct ready/input/busy/reason where the adapter reads the screen
-- wrong (the test then fails until the adapter is fixed), and replace personal paths (home
-- directory, user name, scratch directories) in `cwd` and the rows with a neutral path of
-- the same length, so wrapping and rule widths stay valid. Then run `mise run test`.

---@class duet.test.CaptureOpts
---@field slug string
---@field version? string
---@field name? string
---@field note? string
---@field force? boolean

local here = vim.fs.dirname(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p"))
local captures = dofile(vim.fs.joinpath(here, "load.lua"))

local KEYS = { slug = true, version = true, name = true, note = true, force = true }

local USAGE = "usage: capture(slug), capture([slug, version?, name?, note?])"
  .. " or capture({slug = …, version = …, name = …, note = …, force = …})"

---The terminal's columns, from its pty (duet.terminal.screen.pty_size), else the widest
---window showing it.
---@param session duet.Session
---@return integer|nil
local function columns(session)
  local width = require("duet.terminal.screen").pty_size(session)
  if width then
    return width
  end
  for _, win in ipairs(vim.fn.win_findbuf(session.buf)) do
    local wininfo = vim.fn.getwininfo(win)[1]
    width = math.max(width or 0, wininfo.width - wininfo.textoff)
  end
  return width
end

---The rows `a`-`b` of the live input box on `lines`, as the Claude adapter reads its input
---(duet.agents.claude.screen.box_text): from the box's first row to the row above its
---closing rule, or to the last row when the box is cut off at the bottom.
---@param lines string[]
---@return string|nil range "a" or "a-b"
---@return string|nil text the rows' text, as the adapter reads it
local function input_range(lines)
  local screen = require("duet.agents.claude.screen")
  local box = screen.parse(lines).box
  if not box then
    return nil
  end
  local a, b = box.first, (box.close or #lines + 1) - 1
  return a == b and tostring(a) or ("%d-%d"):format(a, b), screen.box_text(lines, box)
end

---@param buf integer
---@return string|nil
local function logo_version(buf)
  for _, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
    local version = line:match("Claude Code v(%d[%w%.%-]*)")
    if version then
      return version
    end
  end
  return nil
end

---The options from the argument: a slug, a list or a dict, with v:null (vim.NIL) left out.
---@param arg any
---@return duet.test.CaptureOpts
local function options(arg)
  assert(type(arg) == "string" or type(arg) == "table", "capture: " .. USAGE)
  local opts
  if type(arg) == "string" then
    opts = { slug = arg }
  elseif arg[1] ~= nil then
    -- A list: luaeval() may turn a v:null in it into a hole, which vim.islist() refuses.
    opts = { slug = arg[1], version = arg[2], name = arg[3], note = arg[4] }
  else
    opts = vim.deepcopy(arg)
    for key in pairs(opts) do
      assert(KEYS[key], ("capture: unknown option %s; %s"):format(vim.inspect(key), USAGE))
    end
  end
  for key, value in pairs(opts) do
    if value == vim.NIL then
      opts[key] = nil
    end
  end
  assert(
    type(opts.slug) == "string" and opts.slug:match("^%w[%w%.%-]*$"),
    "capture: a slug of letters, digits, . and -; " .. USAGE
  )
  for _, key in ipairs({ "version", "name", "note" }) do
    local value = opts[key]
    assert(value == nil or type(value) == "string", "capture: " .. key .. " is not a string")
    assert(not (value and value:find("[\r\n]")), "capture: " .. key .. " has a line break")
  end
  assert(opts.force == nil or type(opts.force) == "boolean", "capture: force is not v:true or v:false")
  return opts
end

---The file of the capture of `agent` other than `path` that is named `name`, if any. A file
---that does not load is skipped, so one bad capture doesn't block writing another.
---@param agent string
---@param name string
---@param path string
---@return string|nil
local function named(agent, name, path)
  local dir = vim.fs.joinpath(captures.dir, agent)
  if not vim.uv.fs_stat(dir) then
    return nil
  end
  for file, type in vim.fs.dir(dir) do
    local full = vim.fs.joinpath(dir, file)
    if type == "file" and file:match("%.screen$") and vim.fs.normalize(full) ~= vim.fs.normalize(path) then
      local ok, capture = pcall(captures.load, full)
      if ok and capture.name == name then
        return full
      end
    end
  end
  return nil
end

---A warning when `text` shows a personal path: the home directory or the session's root.
---@param text string
---@param root string
---@return string|nil
local function personal(text, root)
  local found = {}
  for _, path in ipairs({ vim.env.HOME, root }) do
    if path and path ~= "" and path ~= "/" and text:find(path, 1, true) then
      found[#found + 1] = path
    end
  end
  if #found == 0 then
    return nil
  end
  return ("warning: it shows %s: scrub personal paths (same length) before committing"):format(
    table.concat(found, " and ")
  )
end

---Write `text` to `path` through a temporary file in the same directory, which must load as
---a capture before it is renamed into place; it is removed if anything fails.
---@param path string
---@param text string
---@return duet.test.Capture
local function write(path, text)
  local tmp = vim.fs.joinpath(vim.fs.dirname(path), "." .. vim.fs.basename(path) .. ".tmp")
  local ok, result = pcall(function()
    local file = assert(io.open(tmp, "wb"))
    local written, err = file:write(text)
    file:close()
    assert(written, err)
    local capture = captures.load(tmp)
    assert(vim.uv.fs_rename(tmp, path))
    capture.file, capture.slug = path, vim.fn.fnamemodify(path, ":t:r")
    return capture
  end)
  if not ok then
    os.remove(tmp)
    error("capture: " .. tostring(result), 0)
  end
  return result
end

---@param arg string|string[]|duet.test.CaptureOpts
---@return string summary
return function(arg)
  local opts = options(arg)

  local terminal = require("duet.terminal")
  local session = terminal.current()
  assert(session, "capture: no duet session in the current buffer or for the project root")
  local agent = session.agent
  assert(agent.name == "claude", "capture: the session's agent is " .. agent.name .. ", not claude")
  local version = opts.version or logo_version(session.buf)
  assert(version, "capture: no version given and no `Claude Code v…` row in the terminal")
  assert(version ~= "", "capture: an empty version")

  local dir = vim.fs.joinpath(captures.dir, agent.name)
  local path = vim.fs.joinpath(dir, opts.slug .. ".screen")
  assert(
    opts.force == true or not vim.uv.fs_stat(path),
    "capture: " .. path .. " exists (pass force = v:true to overwrite)"
  )
  local name = opts.name or (opts.slug:gsub("%-", " "))
  local other = named(agent.name, name, path)
  assert(not other, ("capture: %s already has the name %q"):format(tostring(other), name))

  local snapshot = require("duet.terminal.screen").snapshot(session)
  local state, err = require("duet.agents").read_screen(agent, snapshot.lines)
  assert(state, "capture: " .. tostring(err))

  local out = {
    "name: " .. name,
    "version: " .. version,
    "source: capture",
  }
  local width = columns(session)
  if width and snapshot.rows > 0 then
    out[#out + 1] = ("size: %dx%d"):format(width, snapshot.rows)
  end
  out[#out + 1] = "cwd: " .. session.root
  if opts.note then
    out[#out + 1] = "note: " .. opts.note
  end
  out[#out + 1] = "ready: " .. tostring(state.ready)
  if state.ready then
    local range, text = input_range(snapshot.lines)
    assert(range, "capture: the adapter is ready, but the screen parser finds no input box")
    assert(text == state.input, "capture: the input box's rows do not give the adapter's input")
    out[#out + 1] = "input: " .. range
    out[#out + 1] = "busy: " .. (state.busy == nil and "unknown" or tostring(state.busy))
  else
    assert(type(state.reason) == "string", "capture: not ready, and the adapter gives no reason")
    out[#out + 1] = "reason: " .. state.reason
  end
  out[#out + 1] = "screen:"
  for _, line in ipairs(snapshot.lines) do
    out[#out + 1] = "|" .. line
  end

  vim.fn.mkdir(dir, "p")
  local text = table.concat(out, "\n") .. "\n"
  local capture = write(path, text)
  local summary = ("wrote %s: %d rows, ready=%s, %s"):format(
    path,
    #capture.lines,
    tostring(capture.ready),
    capture.ready
        and ("input %s, busy=%s"):format(
          vim.inspect(capture.input),
          capture.busy == nil and "unknown" or tostring(capture.busy)
        )
      or capture.reason
  )
  local warning = personal(text, session.root)
  return warning and (summary .. "\n" .. warning) or summary
end
