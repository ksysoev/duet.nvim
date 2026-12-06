-- Acceptance tests of a walkthrough's purpose (issue #396): the agent calls the MCP tool
-- `walkthrough` through the real bridge (`nvim -l bridge/mcp.lua`), the case being the agent,
-- with an optional `purpose`. "review" (changes the user reviews, not the agent's to edit) words
-- the answers, and the prompt `q` sends once the agent stopped waiting, for a review; "changes"
-- (the default) answers as without it. The history records "review" (#408), so `:Duet history
-- resend` keeps its wording. The agent's terminal runs the Claude-like fake. The rest
-- of the walkthrough is in tests/e2e/test_walkthrough.lua and its siblings.

local MiniTest = require("mini.test")
local e = dofile("tests/e2e/helpers.lua")
local h = dofile("tests/helpers.lua")
local eq = MiniTest.expect.equality

local APPROVED = "No annotations. The user approved the changes."
local CLOSED = "The user closed the review without comments."
local QUESTIONS = "Some annotations below are questions, not change requests. First answer every question: call "
  .. "`show` once with a markdown document, one section per question, each headed by the place it refers to "
  .. "(file:line, or the file). Then apply the change requests."

local REVIEW_APPROVED = "The user reviewed the changes and left no annotations."
local REVIEW_CLOSED = "The user closed the review without comments. Do not edit the code under review."
local REVIEW_INSTRUCTIONS = "These annotations are the user's review of changes that are not yours to change: "
  .. "never edit the code under review. First answer every question among them: call `show` once with a "
  .. "markdown document, one section per question, each headed by the place it refers to (file:line, or the "
  .. "file). Then turn the other annotations into review comments, each with its file:line and a body, and "
  .. "open them as a draft with `review_document`, revising it until the user approves it."
local REVIEW_HEADER = "The user's review of the changes you walked them through. Line refs: (+) new file, "
  .. "(-) old file, ( ) unchanged or document line."

-- The revdiff text of the two annotations annotate() adds.
local TEXT = "## zeta.lua:2 (+)\nwhy upper??\n\n## zeta.lua:3 (+)\nfine\n"

-- The project, on main: zeta.lua (z1 z2 z3 z4) is committed; the worktree changes z2 z3 to Z2 Z3.
local function project(child)
  h.git_repo({
    { files = { ["zeta.lua"] = { "z1", "z2", "z3", "z4" } }, message = "initial" },
    { files = { ["zeta.lua"] = { "z1", "Z2", "Z3", "z4" } } },
  }, { root = child.project })
end

---The walkthrough's arguments, with `purpose` when given.
---@param purpose? any
---@return table
local function walk(purpose)
  return {
    title = "Upper-case",
    overview = "Upper-cased some lines.",
    purpose = purpose,
    groups = {
      {
        title = "Core",
        steps = { { title = "The change", body = "Z2 and Z3.", file = "zeta.lua", line = 2, end_line = 3 } },
      },
    },
  }
end

-- The child of the case running: the set's hook sets it.
local child
-- The bridge of the case running: connect() starts it before a case talks to it; nil between cases.
---@type duet.e2e.Bridge
local bridge

local T = MiniTest.new_set()

local set, own
set, own = e.new_set({
  claude = true,
  -- The cases type the review's keys right after it opens: without the key guard.
  config = { review = { key_guard_ms = 0 } },
  hooks = {
    pre_case = function()
      child = own
      project(own)
    end,
    post_case = function()
      if bridge then
        local b = bridge
        ---@diagnostic disable-next-line: cast-local-type -- nil only between cases: connect() sets it before a case uses it
        bridge = nil
        b:assert_clean()
      end
    end,
  },
})
T["walkthrough purpose"] = set

---Run `:Duet`, wait for the agent's input box, then start the bridge for its session. The new
---side of the uncommitted changes is the file's own buffer, where the review's annotation keys
---follow <LocalLeader>, here `,`.
local function connect()
  e.cmd(child, "let maplocalleader = ','")
  e.open_claude(child)
  e.wait_for_mode(child, "t")
  bridge = e.start_bridge(child, { session = e.session(child).id })
  bridge:initialize()
end

---Call walkthrough with walk(purpose), no wait for the answer.
---@param id integer
---@param purpose? any
local function call(id, purpose)
  bridge:request(id, "tools/call", { name = "walkthrough", arguments = walk(purpose) })
end

---The answer of call `id`: `{ text, is_error }`.
---@param id integer
---@return table
local function answer(id)
  local response = bridge:wait_response(id)
  assert(response.result, "not a result: " .. vim.inspect(response))
  return { response.result.content[1].text, response.result.isError == true }
end

---The file the current review shows: "" before it shows one, nil without a review.
---@return string|nil
local function shown()
  local got = child.lua([[
    local view = require("duet.review.ui").current()
    return view and (view.shown or "") or vim.NIL
  ]])
  return got ~= vim.NIL and got or nil
end

---Wait until a review shows a file.
local function wait_review()
  if not h.wait(function()
    local file = shown()
    return file ~= nil and file ~= ""
  end, e.TIMEOUT) then
    error("no review shows a file", 2)
  end
end

---Wait until no review is open.
local function wait_closed()
  if not h.wait(function()
    return shown() == nil
  end, e.TIMEOUT) then
    error("the review is still open", 2)
  end
end

---Wait until a notification has `msg` in it.
---@param msg string
local function wait_note(msg)
  if
    not h.wait(function()
      for _, note in ipairs(e.notes(child)) do
        if note.msg:find(msg, 1, true) then
          return true
        end
      end
      return false
    end, e.TIMEOUT)
  then
    error(("no notification has %q: %s"):format(msg, vim.inspect(e.notes(child))), 2)
  end
end

---Go to the first step (zeta.lua:2, the file's own buffer) and annotate its two lines: a
---question on line 2, a remark on line 3.
local function annotate()
  e.type(child, "]s")
  if not h.wait(function()
    return shown() == "zeta.lua"
  end, e.TIMEOUT) then
    error("the review does not show zeta.lua", 2)
  end
  e.type(child, "2G", ",a", "why upper??", "<C-s>")
  e.type(child, "3G", ",a", "fine", "<C-s>")
end

set["review: the annotations after the review instructions; approved and closed worded for a review"] = function()
  connect()
  call(1, "review")
  wait_review()
  annotate()
  e.type(child, ",q")
  eq(answer(1), { REVIEW_INSTRUCTIONS .. "\n\n" .. TEXT, false })

  call(2, "review")
  wait_review()
  e.type(child, "q")
  eq(answer(2), { REVIEW_APPROVED, false })

  call(3, "review")
  wait_review()
  e.cmd(child, "tabclose")
  eq(answer(3), { REVIEW_CLOSED, false })
  eq(e.prompts(child), {})
end

set["changes, and no purpose: the answers of a walkthrough of the agent's own changes"] = function()
  connect()
  -- "none": no purpose argument.
  for i, given in ipairs({ "changes", "none" }) do
    local purpose = given ~= "none" and given or nil
    local id = 3 * (i - 1)
    call(id + 1, purpose)
    wait_review()
    annotate()
    e.type(child, ",q")
    eq(answer(id + 1), { QUESTIONS .. "\n\n" .. TEXT, false })

    call(id + 2, purpose)
    wait_review()
    e.type(child, "q")
    eq(answer(id + 2), { APPROVED, false })

    call(id + 3, purpose)
    wait_review()
    e.cmd(child, "tabclose")
    eq(answer(id + 3), { CLOSED, false })
  end
  eq(e.prompts(child), {})
end

set["an unknown purpose fails the call and opens nothing"] = function()
  connect()
  for id, purpose in ipairs({ "mine", 1 }) do
    call(id, purpose)
    eq(answer(id), { 'walkthrough: purpose must be "changes" or "review"', true })
  end
  eq(#child.api.nvim_list_tabpages(), 1)
  eq(shown(), nil)
  -- Not refused as a second review.
  call(3, "review")
  wait_review()
  e.type(child, "q")
  eq(answer(3), { REVIEW_APPROVED, false })
end

---The project's one history entry, once saved: its file's text and its purpose (nil: none).
---@return { content: string, purpose?: string }
local function history_entry()
  local got
  if
    not h.wait(function()
      got = child.lua([[
      local entries = require("duet.history").list(require("duet.terminal").root())
      if #entries ~= 1 then
        return vim.NIL
      end
      local fd = assert(vim.uv.fs_open(entries[1].path, "r", 0))
      local data = vim.uv.fs_read(fd, vim.uv.fs_fstat(fd).size, 0)
      vim.uv.fs_close(fd)
      return { content = data, purpose = entries[1].purpose }
    ]])
      return got ~= vim.NIL
    end, e.TIMEOUT)
  then
    error("no history entry was saved", 2)
  end
  return got
end

---Resend the project's one history entry with `:Duet history resend` (the picker's first item).
local function resend()
  if e.mode(child) == "t" then
    e.normal_mode(child)
  end
  e.type(child, ":Duet history resend<CR>")
  e.wait_for_screen(child, "Resend which review?")
  e.type(child, "1<CR>")
end

-- #408: the history records a review walkthrough's purpose, and a resend words it as a review.
set["review: q saves purpose review in the history, and :Duet history resend sends the review wording"] = function()
  connect()
  call(1, "review")
  wait_review()
  annotate()
  e.type(child, ",q")
  eq(answer(1), { REVIEW_INSTRUCTIONS .. "\n\n" .. TEXT, false })
  local entry = history_entry()
  eq(entry.purpose, "review")
  eq(
    entry.content:match("^%-%-%-\n.-\noutcome: submit\ndate: [^\n]*\nkind: walkthrough\npurpose: review\n%-%-%-\n\n")
      ~= nil,
    true
  )
  resend()
  local prompt = e.wait_for_prompts(child, 1)[1]
  eq(prompt, REVIEW_HEADER .. "\n\n" .. REVIEW_INSTRUCTIONS .. "\n\n" .. TEXT)
  eq(prompt:find(child.lua_get("require('duet.config').get().review.header"), 1, true), nil)
  eq(prompt:find("apply the change requests", 1, true), nil)
end

set["changes, and no purpose: no purpose in the history, and a resend as a review's"] = function()
  local header = child.lua_get("require('duet.config').get().review.header")
  connect()
  -- "none": no purpose argument.
  for i, given in ipairs({ "changes", "none" }) do
    call(i, given ~= "none" and given or nil)
    wait_review()
    annotate()
    e.type(child, ",q")
    eq(answer(i), { QUESTIONS .. "\n\n" .. TEXT, false })
    local entry = history_entry()
    eq(entry.purpose, nil)
    eq(entry.content:find("purpose", 1, true), nil)
    resend()
    eq(e.wait_for_prompts(child, i)[i], header .. "\n\n" .. QUESTIONS .. "\n\n" .. TEXT)
    -- The next round's entry is the only one.
    child.lua("vim.fn.delete(require('duet.history').repo_dir(require('duet.terminal').root()), 'rf')")
  end
end

set["review: once the agent stopped waiting, q sends the annotations with the review wording"] = function()
  connect()
  call(1, "review")
  wait_review()
  bridge:notify("notifications/cancelled", { requestId = 1, reason = "user interrupted" })
  wait_note("the agent stopped waiting")
  annotate()
  e.type(child, ",q")
  eq(e.wait_for_prompts(child, 1), { REVIEW_HEADER .. "\n\n" .. REVIEW_INSTRUCTIONS .. "\n\n" .. TEXT })
  wait_closed()
  -- A cancelled call gets no response.
  eq(bridge:response(1), nil)
end

set["review: after an O that answered, q sends further annotations with the review wording"] = function()
  connect()
  call(1, "review")
  wait_review()
  annotate()
  e.type(child, ",O")
  eq(answer(1), { REVIEW_INSTRUCTIONS .. "\n\n" .. TEXT, false })
  wait_note("q now sends further annotations as a prompt")
  e.type(child, "4G", ",a", "and z4", "<C-s>")
  e.type(child, ",q")
  eq(
    e.wait_for_prompts(child, 1),
    { REVIEW_HEADER .. "\n\n" .. REVIEW_INSTRUCTIONS .. "\n\n## zeta.lua:4 ( )\nand z4\n" }
  )
  wait_closed()
end

return T
