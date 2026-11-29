-- Cross-feature journeys (issue #106): each case walks one path a user takes through several
-- features at once, from `:Duet` through the agent's terminal and back, against the real
-- Claude adapter and the fake agent's Claude-like mode. The features have cases of their
-- own (see tests/e2e/coverage.lua); these check that they work together.
--
-- The fake agent stands for the model: what it "does" (print a reference, rewrite a file,
-- crash) is scripted by what the user sends it, e.g. `:Duet send /write a.lua …` (see its
-- header).

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local ERROR = vim.log.levels.ERROR

local T = MiniTest.new_set()

-- Helpers ------------------------------------------------------------------------------

---Open the agent with `:Duet` and wait until its input box is up, in Terminal mode.
---@param child table
---@param ready? integer how many agents have been ready by then (default 1)
local function open(child, ready)
  e.cmd(child, "Duet")
  e.wait_for_event(child, "ready", ready)
  e.wait_for_terminal(child, "⏵⏵ auto mode on")
  e.wait_for_mode(child, "t")
end

---Leave the agent's terminal for the window used before it, in Normal mode, as the user does.
---@param child table
local function back_to_code(child)
  e.normal_mode(child)
  e.type(child, "<C-w>p")
  e.wait_for_mode(child, "n")
  eq(e.where(child).terminal, false)
end

---Write `rel` in the project with `lines` and open it in the current window.
---@param child table
---@param rel string
---@param lines string[]
local function edit(child, rel, lines)
  e.write_file(child, rel, lines)
  e.cmd(child, "edit " .. rel)
end

---The lines of the buffer of the file `path` (absolute); {} without one.
---@param child table
---@param path string
---@return string[]
local function buffer_lines(child, path)
  return child.lua(
    [[
    local buf = vim.fn.bufnr(...)
    return buf == -1 and {} or vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  ]],
    { path }
  )
end

---Wait until the buffer of `path` holds `lines`. Fails the case with what it holds.
---@param child table
---@param path string
---@param lines string[]
local function wait_for_buffer(child, path, lines)
  if not h.wait(function()
    return vim.deep_equal(buffer_lines(child, path), lines)
  end, e.TIMEOUT) then
    error(("buffer %s holds %s, not %s"):format(path, vim.inspect(buffer_lines(child, path)), vim.inspect(lines)), 2)
  end
end

---Wait until duet's watcher of the project reports changes (as in test_watch.lua): macOS
---starts watching a directory on another thread, so a change right after the watch starts
---can go unseen, where a real agent writes long after. A probe file is written until the
---directory is pending, then its check is waited out. Neovim 0.13+ watches files itself.
---@param child table
local function wait_watching(child)
  if child.lua_get("require('duet.watch').native()") then
    return
  end
  local dir = vim.fs.normalize(child.project)
  local function pending()
    return vim.tbl_contains(child.lua_get("require('duet.watch')._state().pending"), dir)
  end
  local n = 0
  eq(
    h.wait(function()
      return not pending()
    end, e.TIMEOUT),
    true
  )
  eq(
    h.wait(function()
      n = n + 1
      vim.fn.writefile({ tostring(n) }, vim.fs.joinpath(dir, ".probe"))
      return pending()
    end, e.TIMEOUT),
    true
  )
  eq(
    h.wait(function()
      return not pending()
    end, e.TIMEOUT),
    true
  )
end

---Whether a window of the current tab shows a duet terminal, split or float.
---@param child table
---@return boolean
local function terminal_shown(child)
  local found = false
  local function walk(node)
    if node[1] == "leaf" then
      found = found or node[2].duet
    else
      for _, kid in ipairs(node[2]) do
        walk(kid)
      end
    end
  end
  local layout = e.layout(child)
  walk(layout.layout)
  return found or #layout.floats > 0
end

---Select lines `first` and `first + 1` of the code window and run `:Duet ask explain` on
---them, typed as the user does: `:` in Visual mode puts `'<,'>` on the command line.
---@param child table
---@param first integer
local function ask_explain(child, first)
  e.type(child, first .. "GVj:")
  eq(child.fn.getcmdline(), "'<,'>")
  e.type(child, "Duet ask explain<CR>")
end

---In the agent's terminal, put the cursor on the reference in the agent's reply to the
---prompt `prompt` (its `⏺ echo: <prompt>` row, not the prompt itself), and type `gf`.
---@param child table
---@param prompt string
---@param ref string the reference, inside `prompt`
local function follow_reply(child, prompt, ref)
  e.normal_mode(child)
  e.search(child, "echo: " .. prompt)
  -- Onto the reference, on that row.
  local at = prompt:find(ref, 1, true)
  e.type(child, ("%dl"):format(#"echo: " + at - 1))
  e.type(child, "gf")
end

-- 1. Pair loop --------------------------------------------------------------------------

local pair, pair_child = e.new_set({ claude = true })
T["pair loop"] = pair

pair["ask about a selection, follow the reply's link, see the agent's rewrite, hide"] = function()
  local child = pair_child
  local file = vim.fs.joinpath(child.project, "a.lua")
  edit(child, "a.lua", e.numbered(6))
  local code = e.where(child).win
  open(child)
  back_to_code(child)

  ask_explain(child, 2)
  local prompt = "Explain @a.lua (lines 2-3)"
  eq(e.wait_for_prompts(child, 1), { prompt })
  e.wait_for_terminal(child, "echo: " .. prompt)
  eq(e.where(child).win, code)

  -- The agent's reply is a link: gf opens it in the code window at its line.
  e.cmd(child, "Duet open")
  e.wait_for_mode(child, "t")
  follow_reply(child, prompt, "@a.lua (lines 2-3)")
  local at = e.where(child)
  eq({ at.win, at.name, at.line, at.terminal }, { code, file, 2, false })

  -- The agent rewrites the file: its buffer shows the new text, without :edit.
  wait_watching(child)
  e.cmd(child, "Duet send /write a.lua rewritten by the agent")
  e.wait_for_event(child, "done write a.lua")
  wait_for_buffer(child, file, { "rewritten by the agent" })
  eq(child.lua_get("vim.bo.modified"), false)

  -- :Duet from the code window hides the terminal; the agent keeps running.
  eq(e.where(child).win, code)
  e.cmd(child, "Duet")
  local session = e.session(child)
  eq({ session.visible, terminal_shown(child) }, { false, false })
  eq(e.job_running(child, session.job), true)
  eq(e.notes(child), {})
end

-- 2. Background send --------------------------------------------------------------------

local background, background_child = e.new_set({ claude = true, agent_env = { FAKE_AGENT_READY_DELAY_MS = "1000" } })
T["background send"] = background

-- doc/duet.txt (|duet-send|): with no agent running, a send starts it and shows its terminal
-- without moving the cursor.
background["a send with no agent starts it, the user keeps editing, :Duet shows the prompt"] = function()
  local child = background_child
  local file = vim.fs.joinpath(child.project, "a.lua")
  edit(child, "a.lua", e.numbered(4))
  local code = e.where(child).win
  eq(e.session(child), nil)

  e.type(child, "2GVj:")
  e.type(child, "Duet send Refactor {selection}<CR>")
  -- At once: the agent is starting, its terminal shown, and the user is still in the code.
  local session = e.session(child)
  eq(session ~= nil, true)
  eq({ session.visible, terminal_shown(child) }, { true, true })
  local at = e.where(child)
  eq({ at.win, at.name, e.mode(child) }, { code, file, "n" })
  eq(vim.tbl_contains(e.events(child), "ready"), false)

  -- The user keeps editing while the agent starts.
  e.type(child, "Gonew line<Esc>")
  eq(buffer_lines(child, file), { "line 1", "line 2", "line 3", "line 4", "new line" })

  -- The prompt is delivered once the agent is ready, with the lines selected before.
  eq(e.wait_for_prompts(child, 1), { "Refactor\na.lua:L2-L3\n```lua\nline 2\nline 3\n```" })
  eq(vim.tbl_contains(e.events(child), "input before ready"), false)
  eq({ e.where(child).win, e.mode(child) }, { code, "n" })

  -- :Duet hides the terminal, and again shows the same session, the prompt submitted.
  e.cmd(child, "Duet")
  eq(e.session(child).visible, false)
  e.cmd(child, "Duet")
  local again = e.session(child)
  eq({ again.id, again.visible }, { session.id, true })
  e.wait_for_terminal(child, "❯ Refactor")
  e.wait_for_terminal(child, "⏺ echo: Refactor")
  eq(e.notes(child), {})
end

-- 3. Crash and recover ------------------------------------------------------------------

local crash, crash_child = e.new_set({ claude = true })
T["crash and recover"] = crash

crash["the agent exits with an error, the terminal stays, i restarts it, a send reaches it"] = function()
  local child = crash_child
  open(child)
  local old = e.session(child)
  local old_pid = e.wait_for_info(child).pid
  e.cmd(child, "Duet send hi")
  eq(e.wait_for_prompts(child, 1), { "hi" })

  -- The agent crashes mid-session: its terminal stays with its last output, and the error.
  e.cmd(child, "Duet send /exit 3")
  e.wait_for_agent_exit(child)
  local exited = e.session(child)
  eq({ exited.id, exited.exit_code, exited.visible, exited.window }, { old.id, 3, true, old.window })
  e.wait_for_mode(child, "nt")
  e.wait_for_terminal(child, "⏺ echo: hi")
  eq(
    h.wait(function()
      return #e.notes(child) > 0
    end, e.TIMEOUT),
    true
  )
  local notes = e.notes(child)
  eq(#notes, 1)
  eq(notes[1].level, ERROR)
  eq(vim.startswith(notes[1].msg, "[duet] claude exited with code 3: see the terminal output\n"), true)
  eq(notes[1].msg:find("In the terminal, press i to restart the agent", 1, true) ~= nil, true)

  -- i restarts it in the same window: a new process.
  e.type(child, "i")
  e.wait_for_event(child, "ready", 2)
  local new = e.session(child)
  eq(new.id ~= old.id, true)
  eq({ new.window, new.visible, new.job ~= nil }, { old.window, true, true })
  local new_pid = e.wait_for_info(child).pid
  eq(new_pid ~= old_pid, true)
  e.wait_for_terminal(child, "⏵⏵ auto mode on")

  -- A send reaches the new process.
  e.cmd(child, "Duet send again")
  eq(e.wait_for_prompts(child, 3), { "hi", "/exit 3", "again" })
  e.wait_for_terminal(child, "⏺ echo: again")
  eq(table.concat(e.terminal_lines(child), "\n"):find("echo: hi", 1, true), nil)
  eq(#e.notes(child), 1)
end

-- 4. Two projects -----------------------------------------------------------------------

local projects, projects_child = e.new_set({ claude = true })
T["two projects"] = projects

---Make a git root `rel` under the project with an `a.lua` of its own lines.
---@param child table
---@param rel string
---@return string root, string file
local function project(child, rel)
  local root = e.git_repo(child, rel)
  local file = vim.fs.joinpath(root, "a.lua")
  vim.fn.writefile({ rel .. " 1", rel .. " 2", rel .. " 3" }, file)
  return root, file
end

projects["each tab's send reaches its own agent, and its links resolve in its own root"] = function()
  local child = projects_child
  local one, one_file = project(child, "one")
  local two, two_file = project(child, "two")

  -- Tab 1: project one.
  e.cmd(child, "tcd " .. one)
  e.cmd(child, "edit a.lua")
  open(child, 1)
  local first = e.session(child)
  eq(first.root, one)
  eq(e.wait_for_info(child).cwd, one)
  back_to_code(child)

  -- Tab 2: project two.
  e.cmd(child, "tabnew")
  e.cmd(child, "tcd " .. two)
  e.cmd(child, "edit a.lua")
  open(child, 2)
  local second = e.session(child)
  eq(second.root, two)
  eq(second.id ~= first.id, true)
  eq(e.wait_for_info(child).cwd, two)
  back_to_code(child)

  -- A send from each tab reaches its own agent.
  e.cmd(child, "Duet send see a.lua:2 from two")
  eq(e.wait_for_prompts(child, 1), { "see a.lua:2 from two" })
  e.cmd(child, "tabprevious")
  eq(e.session(child).id, first.id)
  e.cmd(child, "Duet send see a.lua:2 from one")
  eq(e.wait_for_prompts(child, 2)[2], "see a.lua:2 from one")
  e.wait_for_terminal(child, "⏺ echo: see a.lua:2 from one")
  eq(table.concat(e.terminal_lines(child), "\n"):find("from two", 1, true), nil)

  -- In each tab, the link opens that tab's project's file.
  e.cmd(child, "Duet open")
  e.wait_for_mode(child, "t")
  follow_reply(child, "see a.lua:2 from one", "a.lua:2")
  local at = e.where(child)
  eq({ at.name, at.line, at.terminal }, { one_file, 2, false })
  eq(child.fn.tabpagenr(), 1)

  e.cmd(child, "tabnext")
  eq(e.session(child).id, second.id)
  e.wait_for_terminal(child, "⏺ echo: see a.lua:2 from two")
  eq(table.concat(e.terminal_lines(child), "\n"):find("from one", 1, true), nil)
  e.cmd(child, "Duet open")
  e.wait_for_mode(child, "t")
  follow_reply(child, "see a.lua:2 from two", "a.lua:2")
  at = e.where(child)
  eq({ at.name, at.line, at.terminal }, { two_file, 2, false })
  eq(child.fn.tabpagenr(), 2)

  eq(#child.lua_get("require('duet.terminal').list()"), 2)
  eq(e.notes(child), {})
end

-- 5. Float layout -----------------------------------------------------------------------

local float, float_child = e.new_set({ claude = true, config = { terminal = { layout = "float" } } })
T["float layout"] = float

float["the pair loop in a float: a link hides it, :Duet brings it back"] = function()
  local child = float_child
  local file = vim.fs.joinpath(child.project, "a.lua")
  edit(child, "a.lua", e.numbered(6))
  local code = e.where(child).win
  open(child)
  eq(#e.layout(child).floats, 1)
  -- :Duet from the float hides it, back in the code.
  e.cmd(child, "Duet")
  eq({ e.layout(child).floats, e.where(child).win }, { {}, code })
  e.wait_for_mode(child, "n")

  ask_explain(child, 2)
  local prompt = "Explain @a.lua (lines 2-3)"
  eq(e.wait_for_prompts(child, 1), { prompt })

  -- :Duet brings the float back; the link in the reply hides it and opens the file.
  e.cmd(child, "Duet")
  eq(#e.layout(child).floats, 1)
  e.wait_for_mode(child, "t")
  e.wait_for_terminal(child, "echo: " .. prompt)
  follow_reply(child, prompt, "@a.lua (lines 2-3)")
  local at = e.where(child)
  eq({ at.win, at.name, at.line, at.terminal }, { code, file, 2, false })
  eq({ e.layout(child).floats, e.session(child).visible }, { {}, false })

  -- The agent rewrites the file while the float is hidden.
  wait_watching(child)
  e.cmd(child, "Duet send /write a.lua rewritten by the agent")
  e.wait_for_event(child, "done write a.lua")
  wait_for_buffer(child, file, { "rewritten by the agent" })

  -- :Duet shows the float again, with the conversation.
  e.cmd(child, "Duet")
  eq({ #e.layout(child).floats, e.session(child).visible }, { 1, true })
  e.wait_for_terminal(child, "echo: /write a.lua rewritten by the agent")
  eq(e.notes(child), {})
end

return T
