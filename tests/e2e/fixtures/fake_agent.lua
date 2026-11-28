-- A fake agent TUI for the acceptance suite, written in Lua and run as
-- `nvim --clean -l tests/e2e/fixtures/fake_agent.lua` in duet's agent terminal.
--
-- It puts its tty in raw mode, draws a prompt line, `fake> ` followed by what has been typed
-- or pasted, and on Enter prints `echo: <input>` and the prompt again. Input is parsed as a
-- byte stream, so a paste and the Enter after it can arrive in one read, or a marker split
-- across two reads:
-- - `ESC [200~` … `ESC [201~` is a bracketed paste: its content goes into the input as is,
--   newlines included;
-- - `\r` outside a paste submits the input; a submitted `/exit` exits with code 0;
-- - DEL or Backspace deletes the last character of the input;
-- - other escape sequences (CSI, SS3, Alt+key, a lone ESC) and control bytes are ignored.
-- The prompt line wraps over as many rows as it needs; it is drawn again, over all of them,
-- when the input changes or the terminal is resized (SIGWINCH).
--
-- The test scripts it through the environment:
--   FAKE_AGENT_RECORD=<path>          append every byte read to <path>
--   FAKE_AGENT_EVENTS=<path>          append a line to <path> for each event: `ready`, `submit`,
--                                     `escape dropped` (an escape sequence that never ended),
--                                     `escape kept` (a start of the paste marker, waited for)
--   FAKE_AGENT_PRINT=<text>           print <text> at start ("\n" becomes "\r\n")
--   FAKE_AGENT_WRITE=<path>           write (replace) <path> at start, with
--   FAKE_AGENT_WRITE_CONTENT=<text>   this content (default empty)
--   FAKE_AGENT_EXIT=<code>            exit with <code> at start, after the print and the write
--   FAKE_AGENT_READY_DELAY_MS=<n>     wait <n> ms before drawing the prompt (being ready)
--   FAKE_AGENT_NEVER_READY=1          never draw the prompt
--
-- stdout belongs to the terminal: diagnostics go to stderr.

local uv = vim.uv
-- Read once: vim.env is not allowed in the fast callbacks below.
local env = {}
local NAMES = { "RECORD", "EVENTS", "PRINT", "WRITE", "WRITE_CONTENT", "EXIT", "READY_DELAY_MS", "NEVER_READY" }
for _, name in ipairs(NAMES) do
  env["FAKE_AGENT_" .. name] = os.getenv("FAKE_AGENT_" .. name)
end

local PROMPT = "fake> "
local PASTE_START = "\27[200~"
local PASTE_END = "\27[201~"

local input = "" -- the input box: what has been typed or pasted since the last submit
local pending = "" -- bytes read but not parsed yet: the start of an escape sequence
local pasting = false
local ready = false
local exit_code = nil ---@type integer|nil

local function out(text)
  io.write(text)
  io.flush()
end

---Report a problem on stderr: stdout is the terminal.
---@param msg string
local function warn(msg)
  -- selene: allow(incorrect_standard_library_use)
  io.stderr:write("fake_agent: " .. msg .. "\n")
end

local width = 80 -- the terminal's columns, read at start and on SIGWINCH
local drawn = 0 -- cells of the prompt line as drawn last: it wraps over several rows

---Read the terminal's width (`stty` reads stdin, the terminal).
local function read_width()
  local stty = io.popen("stty size 2>/dev/null")
  if not stty then
    return
  end
  local columns = tonumber((stty:read("*a") or ""):match("^%s*%d+%s+(%d+)"))
  stty:close()
  if columns and columns > 0 then
    width = columns
  end
end

---Cells `text` takes: its UTF-8 characters, all taken as one cell wide.
---@param text string
---@return integer
local function cells(text)
  return #text:gsub("[\128-\191]", "")
end

---`text` with its control characters, but newlines and tabs, in caret notation (`^[` for
---ESC, `^?` for DEL): written as is, they would act on the terminal.
---@param text string
---@return string
local function carets(text)
  return (text:gsub("[%z\1-\8\11-\31\127]", function(c)
    return "^" .. string.char((c:byte() + 64) % 128)
  end))
end

---The input as the prompt line shows it, one row of cells: newlines and tabs as spaces,
---other control characters in caret notation (see carets), so each cell is counted.
---@param text string
---@return string
local function display(text)
  return (carets(text):gsub("[\n\t]", " "))
end

---Draw the prompt line again, over all the rows it took: the prompt and the input (see
---display).
local function redraw()
  -- Exiting: drawing the prompt again would look ready.
  if not ready or exit_code ~= nil then
    return
  end
  local line = PROMPT .. display(input)
  local up = math.max(1, math.ceil(drawn / width)) - 1
  out("\r" .. (up > 0 and ("\27[" .. up .. "A") or "") .. "\27[J" .. line)
  drawn = cells(line)
end

---Note an event in the events file, for a test to wait on.
---@param name string
local function event(name)
  local path = env.FAKE_AGENT_EVENTS
  if not path or path == "" then
    return
  end
  local file = io.open(path, "ab")
  if file then
    file:write(name .. "\n")
    file:close()
  end
end

local function record(data)
  local path = env.FAKE_AGENT_RECORD
  if not path or path == "" then
    return
  end
  local file, err = io.open(path, "ab")
  if not file then
    warn("cannot record: " .. tostring(err))
    return
  end
  file:write(data)
  file:close()
end

local function submit()
  local text = input
  input = ""
  out("\r\n" .. "echo: " .. carets(text):gsub("\n", "\r\n") .. "\r\n")
  drawn = 0
  event("submit")
  if text == "/exit" then
    exit_code = 0
    return
  end
  redraw()
end

---How many bytes at the end of `data` could start `marker`.
---@param data string
---@param marker string
---@return integer
local function partial_tail(data, marker)
  for n = math.min(#marker - 1, #data), 1, -1 do
    if data:sub(-n) == marker:sub(1, n) then
      return n
    end
  end
  return 0
end

---Parse `pending` as far as it goes; an incomplete escape sequence stays in it.
local function parse()
  while pending ~= "" do
    if pasting then
      local s, e = pending:find(PASTE_END, 1, true)
      if s then
        input = input .. pending:sub(1, s - 1)
        pending = pending:sub(e + 1)
        pasting = false
      else
        local keep = partial_tail(pending, PASTE_END)
        input = input .. pending:sub(1, #pending - keep)
        pending = pending:sub(#pending - keep + 1)
        return
      end
    else
      local byte = pending:byte(1)
      if byte == 27 then
        if #pending == 1 then
          return
        elseif pending:sub(2, 2) == "[" then
          local seq = pending:match("^\27%[[0-?]*[ -/]*[@-~]")
          if not seq then
            if pending:match("^\27%[[0-?]*[ -/]*$") then
              return -- the rest of the sequence is still to come
            end
            seq = "\27["
          end
          pending = pending:sub(#seq + 1)
          pasting = seq == PASTE_START
        elseif pending:sub(2, 2) == "O" then
          if #pending < 3 then
            return
          end
          pending = pending:sub(4) -- SS3: ESC O and one byte, e.g. an arrow key or F1
        else
          pending = pending:sub(3) -- ESC and one byte, e.g. Alt+key
        end
      else
        pending = pending:sub(2)
        if byte == 13 then
          submit()
        elseif byte == 127 or byte == 8 then
          -- The last UTF-8 character: its lead byte and continuation bytes.
          local last = input:find("[%z\1-\127\192-\255][\128-\191]*$") or (#input + 1)
          input = input:sub(1, last - 1)
        elseif byte >= 32 then
          input = input .. string.char(byte)
        end
      end
    end
  end
end

-- An escape sequence that no more bytes complete soon (a lone ESC is the Escape key, or a
-- prefix such as `ESC [1;` or `ESC O`) is dropped then, so it doesn't swallow the next key.
-- A longer start of the paste marker (`ESC [`, `ESC [2`, …) is never dropped: a paste split
-- across reads on a slow machine must stay a paste. A lone ESC is still taken for the Escape
-- key; duet writes the marker and the text in one write, so a read rarely ends right after
-- its ESC.
local ESC_TIMEOUT_MS = 50
local esc_timer = assert(uv.new_timer())

---Whether the unparsed bytes are the start of an escape sequence (outside a paste).
---@return boolean
local function in_escape()
  return not pasting and pending:sub(1, 1) == "\27"
end

---When the timeout comes: drop the sequence, or keep a start of the paste marker (see
---above). Either is an event, so a test can wait past the timeout.
local function on_escape_timeout()
  if not in_escape() then
    return
  elseif pending == "\27" or PASTE_START:sub(1, #pending) ~= pending then
    pending = ""
    event("escape dropped")
  else
    event("escape kept")
  end
end

local function become_ready()
  ready = true
  redraw()
  event("ready")
end

-- stdin is read through a pipe handle, not a tty one: libuv opens a tty again by its name,
-- and that open never returns once the terminal has hung up (macOS), e.g. when the editor
-- stops the agent while it starts.
local stdin = assert(uv.new_pipe(false))

local function start()
  -- Exit on a hangup (the terminal closed), as a TUI does.
  local hup = assert(uv.new_signal())
  hup:start("sighup", function()
    exit_code = 129
  end)
  if env.FAKE_AGENT_PRINT then
    out((env.FAKE_AGENT_PRINT:gsub("\r?\n", "\r\n")))
    -- The prompt goes on a line of its own, below the text.
    if env.FAKE_AGENT_PRINT ~= "" and not env.FAKE_AGENT_PRINT:find("\n$") then
      out("\r\n")
    end
  end
  if env.FAKE_AGENT_WRITE then
    local file = assert(io.open(env.FAKE_AGENT_WRITE, "wb"))
    file:write(env.FAKE_AGENT_WRITE_CONTENT or "")
    file:close()
  end
  if env.FAKE_AGENT_EXIT then
    exit_code = tonumber(env.FAKE_AGENT_EXIT) or 1
    return
  end

  -- Raw mode: every byte as it comes, no echo, no line editing, no output processing.
  -- os.execute returns 0 (Lua 5.1) or true (LuaJIT with 5.2 compat) on success.
  local status = os.execute("stty raw -echo 2>/dev/null")
  if status ~= 0 and status ~= true then
    warn("cannot put the terminal in raw mode")
    exit_code = 1
    return
  end
  -- Resizes from now on, then the width now: a resize between the two is not missed.
  local winch = assert(uv.new_signal())
  winch:start("sigwinch", function()
    read_width()
    redraw()
  end)
  read_width()
  local opened, open_err = stdin:open(0)
  if not opened then
    warn("cannot open stdin: " .. tostring(open_err))
    exit_code = 1
    return
  end
  -- Ask the terminal to bracket pastes, as agent TUIs do.
  out("\27[?2004h")
  local reading, read_err = stdin:read_start(function(err, data)
    if err or not data then
      exit_code = exit_code or 0 -- the terminal is gone
      return
    end
    record(data)
    pending = pending .. data
    parse()
    if in_escape() then
      esc_timer:start(ESC_TIMEOUT_MS, 0, on_escape_timeout)
    else
      esc_timer:stop()
    end
    if not pasting then
      redraw()
    end
  end)
  if not reading then
    warn("cannot read the terminal: " .. tostring(read_err))
    exit_code = 1
    return
  end

  if env.FAKE_AGENT_NEVER_READY == "1" then
    return
  end
  local delay = tonumber(env.FAKE_AGENT_READY_DELAY_MS) or 0
  if delay > 0 then
    local timer = assert(uv.new_timer())
    timer:start(delay, 0, become_ready)
  else
    become_ready()
  end
end

local parent = uv.os_getppid()
start()
-- Also exit once the editor that started it is gone: a hangup that came while Neovim was
-- still starting up this script can be lost.
while exit_code == nil do
  vim.wait(60 * 60 * 1000, function()
    if uv.os_getppid() ~= parent then
      exit_code = exit_code or 129
    end
    return exit_code ~= nil
  end, 20)
end
os.exit(exit_code)
