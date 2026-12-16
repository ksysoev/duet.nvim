-- Capture files: agent screens, one per file, with what the adapter should read from them.
-- Read by the adapter tests and the fake agent (under `nvim -l`, from any working
-- directory: the files are found relative to this one). tests/test_agents_claude.lua,
-- tests/test_agents_codex.lua, tests/test_agents_opencode.lua, tests/test_agents_copilot.lua,
-- tests/test_agents_kiro.lua and tests/test_agents_pi.lua run every capture of their agent
-- through the adapter's read_screen; every ready capture of theirs must have a busy line. A
-- capture taken from the real CLI is named `real-<version>-<what>` (tests/captures/capture.lua
-- writes one of Claude Code's; opencode's and pi's were taken with tmux capture-pane, Copilot
-- CLI's and Kiro CLI's with duet.terminal.screen.snapshot). Codex's are variants built from
-- Codex's own TUI snapshot tests (codex-rs/tui/src/**/snapshots), each naming its snapshot in a
-- note. An adapter reads the input as the typed text (duet.ScreenState's `input`), so its test
-- drops the box's chrome from the expected input: the `┃` margin (opencode, Copilot), the `❯ `
-- of the prompt row (Claude; shell mode's `!` stays) or the `› ` (Codex, Kiro), and the two
-- spaces of the other rows (Claude, Codex, Kiro). A placeholder reads as the empty input "", and
-- the test expects "" for a capture whose input range shows one: Claude's `Try "…"` and
-- `Press up to edit queued messages`, Codex's `Ask Codex to do anything` (whole or cut to the
-- width), opencode's `Ask anything… "…"`, and Kiro's prompt row with `›` and two spaces.
--
--   local captures = dofile("tests/captures/load.lua")
--   captures.all("claude")             -- every tests/captures/claude/*.screen, by file name
--   captures.get("claude", "ready")    -- tests/captures/claude/ready.screen
--
-- A capture file (UTF-8, rows as raw bytes, a no-break space kept as it is):
--
--   name: input prompt              the test case name, unique per agent
--   version: 2.1.330                the agent version it came from, or was modelled on
--   source: capture                 capture (taken from the real CLI) | variant (hand-built)
--   size: 100x40                    optional: the terminal's columns x rows
--   cwd: ~/dev/duet                 optional: the working directory the screen shows
--   note: Captured in a …           optional, repeatable: what the screen shows and why
--   ready: true                     true | false
--   input: 6-7                      ready only: the box's rows, "a" or "a-b" (1-based)
--   busy: false                     optional, ready only: true | false | unknown, the `busy` the
--                                   adapter reads (an agent that shows it works; unknown: nil, it
--                                   can't tell); missing: not given (busy_given false)
--   reason: no input box on …       not ready only: the reason the adapter gives
--   screen:
--   |<row 1>
--   |<row 2>
--
-- Each row of the screen is `|` and the row, so blank rows and trailing spaces survive. The
-- file ends with a newline after the last row; an empty screen is `screen:` with no rows.
-- A capture may have fewer rows than the height in `size`: the snapshot drops the blank rows
-- at the bottom of the screen.
-- The expected input is the rows in the `input` range with trailing spaces removed, joined
-- with "\n". A malformed file is an error naming it.

local M = {}

---@class duet.test.Capture
---@field file string the capture file's path
---@field slug string its name without the directory and `.screen`
---@field name string
---@field version string
---@field source "capture"|"variant"
---@field size? string
---@field cwd? string
---@field notes string[]
---@field ready boolean
---@field input? string the expected input, when ready
---@field reason? string the expected reason, when not ready
---@field busy? boolean the expected busy, when ready and the file gives one (nil for `unknown`)
---@field busy_given boolean the file has a busy line
---@field lines string[] the screen

M.dir = vim.fs.dirname(vim.fs.normalize(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p")))

local KEYS = {
  name = true,
  version = true,
  source = true,
  size = true,
  cwd = true,
  note = true,
  ready = true,
  input = true,
  busy = true,
  reason = true,
}

---Load one capture file.
---@param path string
---@return duet.test.Capture
function M.load(path)
  local file = assert(io.open(path, "rb"))
  local text = file:read("*a")
  file:close()
  local function fail(msg, ...)
    error(("%s: %s"):format(path, msg:format(...)), 2)
  end
  if text ~= "" and text:sub(-1) ~= "\n" then
    fail("no newline at the end")
  end
  local rows = vim.split(text, "\n", { plain = true })
  rows[#rows] = nil

  local header = {}
  local notes = {}
  local lines
  for i, row in ipairs(rows) do
    if lines then
      if row:sub(1, 1) ~= "|" then
        fail("line %d: a screen row must start with |", i)
      end
      lines[#lines + 1] = row:sub(2)
    elseif row == "screen:" then
      lines = {}
    else
      local key, value = row:match("^(%a+): (.*)$")
      if not key or not KEYS[key] then
        fail("line %d: not a known header: %s", i, row)
      elseif key == "note" then
        notes[#notes + 1] = value
      elseif header[key] then
        fail("line %d: %s given twice", i, key)
      else
        header[key] = value
      end
    end
  end
  if not lines then
    fail("no screen:")
  end
  for _, key in ipairs({ "name", "version", "source", "ready" }) do
    if not header[key] then
      fail("no %s", key)
    end
  end
  if header.source ~= "capture" and header.source ~= "variant" then
    fail("source is %s, not capture or variant", header.source)
  end
  if header.ready ~= "true" and header.ready ~= "false" then
    fail("ready is %s, not true or false", header.ready)
  end
  if header.busy and header.busy ~= "true" and header.busy ~= "false" and header.busy ~= "unknown" then
    fail("busy is %s, not true, false or unknown", header.busy)
  end
  if header.size and not header.size:match("^%d+x%d+$") then
    fail("size is %s, not <columns>x<rows>", header.size)
  end

  local ready = header.ready == "true"
  local input
  ---@type boolean|nil
  local busy
  if header.busy and header.busy ~= "unknown" then
    busy = header.busy == "true"
  end
  if ready then
    if header.reason then
      fail("a ready screen has no reason")
    elseif not header.input then
      fail("a ready screen needs input")
    end
    local a, b = header.input:match("^(%d+)%-(%d+)$")
    a = tonumber(a or header.input:match("^(%d+)$"))
    b = tonumber(b) or a
    if not a or a < 1 or b < a or b > #lines then
      fail("input %s is not a range of the screen's %d rows", header.input, #lines)
    end
    local shown = {}
    for k = a, b do
      shown[#shown + 1] = (lines[k]:gsub("%s+$", ""))
    end
    input = table.concat(shown, "\n")
  else
    if header.input then
      fail("a screen that is not ready has no input")
    elseif header.busy then
      fail("a screen that is not ready has no busy")
    elseif not header.reason then
      fail("a screen that is not ready needs a reason")
    end
  end

  return {
    file = path,
    slug = vim.fn.fnamemodify(path, ":t:r"),
    name = header.name,
    version = header.version,
    source = header.source,
    size = header.size,
    cwd = header.cwd,
    notes = notes,
    ready = ready,
    input = input,
    reason = header.reason,
    busy = busy,
    busy_given = header.busy ~= nil,
    lines = lines,
  }
end

---Every capture of `agent`, sorted by file name. Names are unique. An error if there is
---none, so a missing directory can't pass for a suite of no cases.
---@param agent string
---@return duet.test.Capture[]
function M.all(agent)
  local dir = vim.fs.joinpath(M.dir, agent)
  local files = {}
  for name, type in vim.fs.dir(dir) do
    if type == "file" and name:match("%.screen$") then
      files[#files + 1] = name
    end
  end
  if #files == 0 then
    error(("%s: no .screen file (a missing directory, or the wrong agent?)"):format(dir))
  end
  table.sort(files)
  local captures, names = {}, {}
  for _, name in ipairs(files) do
    local capture = M.load(vim.fs.joinpath(dir, name))
    if names[capture.name] then
      error(("%s: name %q is also the name of %s"):format(capture.file, capture.name, names[capture.name]))
    end
    names[capture.name] = capture.file
    captures[#captures + 1] = capture
  end
  return captures
end

---The capture `tests/captures/<agent>/<slug>.screen`.
---@param agent string
---@param slug string
---@return duet.test.Capture
function M.get(agent, slug)
  return M.load(vim.fs.joinpath(M.dir, agent, slug .. ".screen"))
end

return M
