-- Write a capture file (see tests/captures/load.lua) from the screen of a live duet session
-- of the Claude Code adapter, for a manual run against the real agent CLI (AGENTS.md,
-- "Manual E2E with tmux"). Run it in the Neovim that holds the session, over its --listen
-- socket:
--
--   nvim --server <sock> --remote-expr \
--     "luaeval('dofile(\"<repo>/tests/captures/capture.lua\")(_A)', ['<slug>'])"
--
-- The slug is letters, digits, `.` and `-` (e.g. `real-2.1.332-ready-start`). The list is
-- `[slug, version?, name?, note?]`; a dict `{'slug': …, 'version': …, 'name': …,
-- 'note': …, 'force': v:true}` works too. It takes the screen of the current session (the
-- one in the current buffer, else the most recent one for the project root; an error if
-- there is none, or its agent is not claude) as the core does
-- (duet.terminal.screen.snapshot, then the adapter's read_screen through duet.agents), and
-- writes tests/captures/claude/<slug>.screen with:
--   name     `name`, or the slug with spaces for dashes
--   version  `version`, or the agent's from a logo row `Claude Code v<version>` in the
--            terminal buffer (an error if there is none, or it is empty)
--   source   capture; size: the pty's columns x the screen's rows; cwd: the session's root
--   note     `note`, if given
--   ready/input/reason  what the adapter reads now: check them by eye, they become the
--            expectation of the tests. The input range is the live box's rows as the
--            Claude screen parser finds them (duet.agents.claude.screen); the reason must
--            be a string.
-- It won't overwrite a file unless `force` is set. It returns a summary of what it wrote.

---@class duet.test.CaptureOpts
---@field slug string
---@field version? string
---@field name? string
---@field note? string
---@field force? boolean

local here = vim.fs.dirname(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p"))
local captures = dofile(vim.fs.joinpath(here, "load.lua"))

---The terminal's columns, from its pty (as duet.terminal.screen reads its rows), else the
---widest window showing it.
---@param session duet.Session
---@return integer|nil
local function columns(session)
  local ok, info = pcall(vim.api.nvim_get_chan_info, session.job or 0)
  local path = ok and info.pty
  if path and path ~= "" then
    local flags = vim.uv.constants.O_RDONLY + (vim.uv.constants.O_NOCTTY or 0)
    local fd = vim.uv.fs_open(path, flags, 0)
    if fd then
      local tty = vim.uv.new_tty(fd, false)
      local width
      if tty then
        width = tty:get_winsize()
        local reopened = tty:fileno() ~= fd
        tty:close()
        if reopened then
          vim.uv.fs_close(fd)
        end
      else
        vim.uv.fs_close(fd)
      end
      if type(width) == "number" and width > 0 then
        return width
      end
    end
  end
  local width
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

---@param arg string|string[]|duet.test.CaptureOpts
---@return string summary
return function(arg)
  local opts = type(arg) == "string" and { slug = arg } or arg
  if vim.islist(opts) then
    opts = { slug = opts[1], version = opts[2], name = opts[3], note = opts[4] }
  end
  assert(
    type(opts.slug) == "string" and opts.slug:match("^%w[%w%.%-]*$"),
    "capture: a slug of letters, digits, . and -"
  )

  local terminal = require("duet.terminal")
  local session = terminal.current()
  assert(session, "capture: no duet session in the current buffer or for the project root")
  local agent = session.agent
  assert(agent.name == "claude", "capture: the session's agent is " .. agent.name .. ", not claude")
  local version = opts.version or logo_version(session.buf)
  assert(version, "capture: no version given and no `Claude Code v…` row in the terminal")
  assert(version ~= "", "capture: an empty version")

  local snapshot = require("duet.terminal.screen").snapshot(session)
  local state, err = require("duet.agents").read_screen(agent, snapshot.lines)
  assert(state, "capture: " .. tostring(err))

  local out = {
    "name: " .. (opts.name or opts.slug:gsub("%-", " ")),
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
  else
    assert(type(state.reason) == "string", "capture: not ready, and the adapter gives no reason")
    out[#out + 1] = "reason: " .. state.reason
  end
  out[#out + 1] = "screen:"
  for _, line in ipairs(snapshot.lines) do
    out[#out + 1] = "|" .. line
  end

  local dir = vim.fs.joinpath(captures.dir, agent.name)
  local path = vim.fs.joinpath(dir, opts.slug .. ".screen")
  assert(opts.force or not vim.uv.fs_stat(path), "capture: " .. path .. " exists (pass force to overwrite)")
  vim.fn.mkdir(dir, "p")
  local file = assert(io.open(path, "wb"))
  file:write(table.concat(out, "\n") .. "\n")
  file:close()
  -- Read it back, so a file the tests can't load fails here.
  local capture = captures.load(path)
  return ("wrote %s: %d rows, ready=%s, %s"):format(
    path,
    #capture.lines,
    tostring(capture.ready),
    capture.ready and ("input " .. vim.inspect(capture.input)) or capture.reason
  )
end
