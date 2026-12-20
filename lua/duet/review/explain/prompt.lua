---@brief The explain protocol (|duet-prompts-explain|): how the agent builds a good
--- explanation (|duet-tools-explain|), in one text. The MCP prompt `explain` and
--- |:Duet-explain| send prompt(), which is text() and the user's request; the agent's skill
--- `explain` (|duet-skills|) is skill(). text(), prompt() and skill() are pure. cmd() and
--- complete() are the command's handlers.

local M = {}

-- The protocol, one source for every entry point (the MCP prompt, :Duet explain and the
-- agent's skill). Based on the research in the Walkthrough milestone: order and
-- grouping of the changes matter to the reader. The notes (#547): short, what and why first,
-- nothing the diff does not hold, and unchanged code where it explains a change. Markdown
-- (#577): duet draws it; a page takes any (a markdown buffer), every other text the subset that
-- virtual lines draw, one line at a time (#783).
local TEXT = table.concat({
  "Explain the changes to me with the `explain` tool of the `duet` MCP server: an ordered, grouped "
    .. "tour of them that I step through in my editor and annotate. Build it this way:",
  "",
  "1. Read the diff first (git diff, or the files themselves). Quote code only from what a tool shows "
    .. "you, never from memory.",
  "2. Overview (`overview`, opened first as a page in the diff area, in place of a file): what the "
    .. "changes are for and why, "
    .. "the route the tour "
    .. "takes, where the risk is, what is mechanical, and what you verified and how (the tests or "
    .. "commands you ran).",
  "3. Groups: one concern each, untangled from the others. A group's `summary`, a line or two shown "
    .. "above its first step, says what the group is for and the rule its steps are ordered by (e.g. "
    .. '"the type, then its two callers, then the test"). Put mechanical or generated changes (renames, '
    .. 'formatting, generated files, lock files) in a last group marked `attention` "skim", with a '
    .. '`reason` (e.g. "generated", "rename").',
  "4. Order: group related changes together above all. Inside a group, what a part depends on before the part "
    .. "(an interface before its implementation, data before its use). Put the core or riskiest group "
    .. "as early as what it depends on allows, and tests next to the code they cover.",
  "5. Steps: small, with related hunks together, each pointed at its range (`file`, `line`, "
    .. '`end_line`; `side` "old" for removed lines). Mark what needs care with `attention` "focus" and '
    .. 'a short `reason` (a few words on why it needs care, e.g. "concurrency", "public API").',
  '   - `title`: a specific statement of what the chunk does that stands alone, never "Fix", "Part 2" '
    .. "or a file name.",
  "   - `body`, the note shown under the title in the diff (on its page for a text-only step, in the "
    .. "panel for a step on a whole file, `file` without `line`): "
    .. "1 to 3 sentences of prose. First what this chunk does and why it is needed; then, only when "
    .. "there is something to say, what to check (an assumption it makes, a risk, an edge case) or its "
    .. 'link to another step ("the caller is step 2.3"). A step with nothing more to add stays one '
    .. "sentence. No code quoted from the lines it points at (naming an identifier is not quoting). "
    .. "A page (a text-only step, item 7) is not held to 1 to 3 sentences: it runs to the few short "
    .. "paragraphs its concept needs.",
  "   - Markdown in the overview, a `summary` and a `body` is drawn, its markers hidden. `code` for "
    .. "identifiers (a function, a field, an option), **bold** for the one thing the reader must check, "
    .. "a few words rather than a sentence; italic, strikethrough and links work but are rarely needed. "
    .. "Emphasis is for the one thing that matters: a note with several bold phrases has none. Add "
    .. "structure (headings, tables, lists) only where it helps the reader.",
  "   - A page (the overview, a text-only step) takes any markdown: headings, tables (a markdown render "
    .. "plugin draws them aligned when the user has one; else they are shown as written, never wrapped), "
    .. "lists, nested ones too, block quotes, fenced code blocks, and spans across lines.",
  "   - Every other text is drawn one line at a time: a note on code, the note of a step on a whole "
    .. "file and every group's `summary` (on a page too, since it is shown with the group's code "
    .. "steps). There, no headings or tables, a short list only when a note has parallel points, and "
    .. "each span on one line.",
  "   - Do not restate the diff line by line, claim anything the diff does not contain, or praise the "
    .. "change. Give the reason you know from the task, an issue or the code; when you only infer it, "
    .. "say so. Never call something tested or safe without saying what you ran.",
  "6. Unmodified code: when a change only makes sense through code that did not change (the handler "
    .. "that calls a changed function, the interface it implements), add a step on those unchanged "
    .. "lines, or a context step on a file the changes leave unchanged, right before the change it "
    .. "explains, with a note that says what connects them; only where it explains a change. A context "
    .. "step (a step on a file outside the diff) shows that file read-only at the reviewed version, new "
    .. 'side only (no `side` "old"), and covers no change.',
  "7. Pages: the overview and every text-only step (no `file`) open as a page in the diff area, in "
    .. "place of a file, their markdown drawn and each Mermaid diagram drawn in place, so a diagram goes "
    .. "next to the text it supports. A text-only step is a page that can stand anywhere in the tour, to "
    .. "stop it and explain a concept where the reader needs it: before or after any step, the first and "
    .. "the last included, at the start or the end of a group, or between two groups, as a group of its "
    .. "own whose steps are all text-only. Before a step, a concept the reader needs to follow its code; "
    .. "after steps, what they did together. Add one only for a concept the notes cannot carry in 1 to 3 "
    .. "sentences (a protocol, a lifecycle, a data flow, an invariant across files), and sparingly: a "
    .. "trivial change needs none. Such a concept goes on a page where the reader needs it, not in the "
    .. "overview, which stays the big picture in a few lines. A page neither repeats the notes nor "
    .. "restates the diff.",
  "8. Diagrams: one may explain any concept on a page (the overview or a text-only step); never in a "
    .. "note on code. A diagram is a ```mermaid fenced block, preferably a `flowchart` with a direction "
    .. "(e.g. `flowchart LR`) or a `sequenceDiagram`, the kinds every renderer draws. Keep it small "
    .. "(about a dozen nodes or participants at most, short labels), since it is drawn as text; one "
    .. "diagram per text is the norm.",
  "9. Call `explain` on the diff you present, since every step is checked against it: no `base` "
    .. 'for the uncommitted changes, `staged` for the staged ones, `base` "HEAD~1" for the last commit, '
    .. '`base` "default" for this branch (against the default one), or another ref. When it returns my '
    .. "annotations, answer the questions among them with `show` and apply the change requests, as after "
    .. "a review (with `read_only`: answer them only).",
  "10. A pull request or a teammate's branch: the changes are not yours. With `gh`, read the PR's title, "
    .. "description and base (`gh pr view`) and fetch its head, without checking it out, into a ref of its "
    .. "own (e.g. `git fetch origin pull/123/head:refs/duet/pr-123`), never FETCH_HEAD; else use git alone. "
    .. "Fetch the base too and use its remote ref (e.g. `origin/main`), never a local branch that may be "
    .. "behind. The worktree does not hold the PR: read the head's version of a file (`git show "
    .. "<head>:<path>`) to choose ranges and write notes, and run anything only in a separate worktree at the "
    .. "head (`git worktree add`). Call `explain` with `base` the merge-base range `<base>...<head>`, `untracked` false and "
    .. "`read_only` true. Set `read_only` for any change that is neither yours nor mine to edit (a pull "
    .. "request, a teammate's branch), never for my own changes: then answer my annotations with "
    .. "`show`, never edit the code and never post anything. When it cannot be resolved, or nothing "
    .. "differs, stop and tell me why. When you are done (my annotations answered, or you stopped), "
    .. "remove what you created for the pull request, and only that: the worktree you added (`git "
    .. "worktree remove --force <dir>`) and the ref you fetched (`git update-ref -d refs/duet/pr-123`).",
}, "\n")

-- What the explanation presents when the request names nothing.
local DEFAULT_WHAT = "the uncommitted changes"

---The explain protocol: how to build an explanation and call the `explain` tool.
---@return string
function M.text()
  return TEXT
end

---The body of the agent's skill `explain` (duet.launch's register_skill()): text(), a blank
---line, then what to present when the user's request names nothing.
---@return string
function M.skill()
  return TEXT .. "\n\nPresent what I asked about; when I named nothing, " .. DEFAULT_WHAT .. "."
end

---The prompt of an explanation: text(), a blank line, then the request to walk the user through
---`what` (free text, e.g. "the last commit" or "PR 123"; nil or blank: the uncommitted changes).
---@param what? string
---@return string
function M.prompt(what)
  local request = (type(what) == "string" and vim.trim(what) ~= "") and vim.trim(what) or DEFAULT_WHAT
  return TEXT .. "\n\nPresent: " .. request
end

---`:Duet explain [what]`: send prompt() with `what` to the current project's agent (started
---when it does not run), as |:Duet-review| sends a prompt; with `!` (opts.bang) only paste it. An
---agent without MCP tools (capabilities.mcp) cannot show an explanation: an error, nothing sent.
---@param args string[]
---@param opts? duet.CommandOpts
---@return boolean|nil ok
---@return string|nil err
function M.cmd(args, opts)
  opts = opts or {}
  local agent = require("duet.review.deliver").target_agent()
  if agent and not (agent.capabilities and agent.capabilities.mcp) then
    return nil, ("explain: %s cannot show an explanation: duet gives it no MCP tools"):format(agent.name)
  end
  local text = M.prompt(opts.rest or table.concat(args, " "))
  local ok, err = require("duet.send").send(text, { submit = not opts.bang })
  if not ok then
    return nil, "explain: " .. tostring(err)
  end
  return true
end

-- What :Duet explain completes: requests a user often makes.
local REQUESTS = {
  "the uncommitted changes",
  "the staged changes",
  "the last commit",
  "this branch",
  "PR ",
}

---Completion of `:Duet explain`: the requests that start with the words typed so far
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
