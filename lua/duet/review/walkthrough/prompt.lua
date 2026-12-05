---@brief The walkthrough protocol (|duet-prompts-walkthrough|): how the agent builds a good
--- walkthrough (|duet-tools-walkthrough|), in one text. The MCP prompt `walkthrough` and
--- |:Duet-walkthrough| send prompt(), which is text() and the user's request; the agent's skill
--- `walkthrough` (|duet-skills|) is skill(). text(), prompt() and skill() are pure. cmd() and
--- complete() are the command's handlers.

local M = {}

-- The protocol, one source for every entry point (the MCP prompt, :Duet walkthrough and the
-- agent's skill). Based on the research in the Walkthrough milestone: order and
-- grouping of the changes matter to the reader.
local TEXT = table.concat({
  "Walk me through the changes with the `walkthrough` tool of the `duet` MCP server: an ordered, grouped "
    .. "tour of them that I step through in my editor and annotate. Build it this way:",
  "",
  "1. Read the diff first (git diff, or the files themselves). Quote code only from what a tool shows "
    .. "you, never from memory.",
  "2. Overview (`overview`): what the changes are for and why, the groups in reading order, where the "
    .. "risk is, and what is mechanical.",
  "3. Groups: one concern each, untangled from the others. Put mechanical or generated changes "
    .. '(renames, formatting, generated files, lock files) in a group marked `attention` "skim", last, '
    .. 'with a `reason` (e.g. "generated", "rename").',
  "4. Order: the core or riskiest group first. Inside a group, what a part depends on before the part "
    .. "(an interface before its implementation, data before its use). Tests come first, as the "
    .. "statement of intent, or right next to the code they cover. Say why the order is what it is, in "
    .. "the overview or the group's `summary`.",
  "5. Steps: small, with related hunks together. Each has a `title` and a `body` of 2 to 5 sentences: "
    .. "what changed, why, and what to check (risks, invariants, edge cases). Point it at its range "
    .. '(`file`, `line`, `end_line`; `side` "old" for removed lines) and mark what needs care with '
    .. '`attention` "focus", with a short `reason` (a few words on why it needs care, e.g. "concurrency", '
    .. '"public API"). Add a step on unchanged lines only where they explain a change. A step '
    .. "may also point at a file the changes leave unchanged (a context step), e.g. the caller or "
    .. "the interface a change relies on, placed right before the change that needs it; it shows "
    .. 'that file read-only at the reviewed version, new side only (no `side` "old"), and covers no '
    .. "change. Draw a markdown diagram in a body only when the control or data flow changes.",
  "6. Call `walkthrough` on the diff you present, since every step is checked against it: no `base` "
    .. 'for the uncommitted changes, `staged` for the staged ones, `base` "HEAD~1" for the last commit, '
    .. '`base` "default" for this branch (against the default one), or another ref. When it returns my '
    .. "annotations, answer the questions among them with `show` and apply the change requests, as after "
    .. "a review.",
}, "\n")

-- What the walkthrough presents when the request names nothing.
local DEFAULT_WHAT = "the uncommitted changes"

---The walkthrough protocol: how to build a walkthrough and call the `walkthrough` tool.
---@return string
function M.text()
  return TEXT
end

---The body of the agent's skill `walkthrough` (duet.launch's register_skill()): text(), a blank
---line, then what to present when the user's request names nothing.
---@return string
function M.skill()
  return TEXT .. "\n\nPresent what I asked about; when I named nothing, " .. DEFAULT_WHAT .. "."
end

---The prompt of a walkthrough: text(), a blank line, then the request to walk the user through
---`what` (free text, e.g. "the last commit"; nil or blank: the uncommitted changes).
---@param what? string
---@return string
function M.prompt(what)
  local request = (type(what) == "string" and vim.trim(what) ~= "") and vim.trim(what) or DEFAULT_WHAT
  return TEXT .. "\n\nPresent: " .. request
end

---`:Duet walkthrough [what]`: send prompt() with `what` to the current project's agent (started
---when it does not run), as |:Duet-review| sends a prompt; with `!` (opts.bang) only paste it. An
---agent without MCP tools (capabilities.mcp) cannot show a walkthrough: an error, nothing sent.
---@param args string[]
---@param opts? duet.CommandOpts
---@return boolean|nil ok
---@return string|nil err
function M.cmd(args, opts)
  opts = opts or {}
  local agent = require("duet.review.deliver").target_agent()
  if agent and not (agent.capabilities and agent.capabilities.mcp) then
    return nil, ("walkthrough: %s cannot show a walkthrough: duet gives it no MCP tools"):format(agent.name)
  end
  local text = M.prompt(opts.rest or table.concat(args, " "))
  local ok, err = require("duet.send").send(text, { submit = not opts.bang })
  if not ok then
    return nil, "walkthrough: " .. tostring(err)
  end
  return true
end

-- What :Duet walkthrough completes: requests a user often makes.
local REQUESTS = {
  "the uncommitted changes",
  "the staged changes",
  "the last commit",
  "this branch",
}

---Completion of `:Duet walkthrough`: the requests that start with the words typed so far
---(`args`, then `arglead`), each from the word being completed on, as the command line inserts it.
---@param arglead string
---@param args string[] the words before arglead
---@return string[]
function M.complete(arglead, args)
  local typed = table.concat(vim.list_extend(vim.list_slice(args), { arglead }), " ")
  local out = {}
  for _, request in ipairs(REQUESTS) do
    if vim.startswith(request, typed) then
      out[#out + 1] = request:sub(#typed - #arglead + 1)
    end
  end
  return out
end

return M
