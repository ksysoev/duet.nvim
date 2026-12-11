---@brief The review-pr protocol (|duet-prompts-review-pr|): how the agent guides the user through
--- a pull request, whoever wrote it, as a walkthrough (|duet-tools-walkthrough|) ordered by risk,
--- and turns the user's annotations into a PR review posted only once they approve it. One text:
--- the MCP prompt `review-pr` and |:Duet-review-pr| send prompt(), which is text() and the user's
--- request; the agent's skill `review-pr` (|duet-skills|) is skill(). text(), prompt() and skill()
--- are pure. cmd() and complete() are the command's handlers.

local M = {}

-- The protocol, one source for every entry point (the MCP prompt, :Duet review-pr and the
-- agent's skill). Based on the research in the PR review milestone: the riskiest code first,
-- concerns verified before they are shown, low-risk code last with reasons, nothing posted
-- before the user approves it.
local TEXT = table.concat({
  "Review a pull request with me: you do the groundwork, I read the code in my editor, in a tour you "
    .. "build with the MCP tools `walkthrough`, `show` and `review_document` of the `duet` server (tools, "
    .. "not skills). The code is someone else's: never edit it, and post nothing before I "
    .. "approve it. Copy this checklist and work through it:",
  "",
  "- [ ] 1. Resolve the PR",
  "- [ ] 2. Intent and triage",
  "- [ ] 3. Candidate concerns",
  "- [ ] 4. Verify them",
  "- [ ] 5. Build the tour",
  "- [ ] 6. Answer, then draft the review",
  "",
  '1. Resolve the PR. The request names a PR ("PR 123", a URL), a branch, or nothing: the current '
    .. "branch against the default one. With `gh`, read the PR's title, description and base "
    .. "(`gh pr view`) and fetch its head, without checking it out, into a ref of its own (e.g. `git "
    .. "fetch origin pull/123/head:refs/duet/pr-123`), never FETCH_HEAD; else use git alone. Fetch the "
    .. "base too and use its remote ref (e.g. `origin/main`), never a local branch that may be behind. "
    .. "Record the merge-base range `<base>...<head>`. When it cannot be resolved, or nothing differs, "
    .. "stop and tell me why.",
  "2. Intent and triage. From the description and the commits, state what the PR claims to do. Use "
    .. "cheap signals first (the diff stat, the directories touched, whether tests changed, generated, "
    .. "vendored or lock files), then read the diff. Scale the effort: a trivial PR gets one group and "
    .. "no subagents.",
  "3. Candidate concerns, in the high-risk areas: security (auth, input, crypto), concurrency, error "
    .. "and cleanup paths, public API, schema or wire format, migrations and config, behavior changes "
    .. "without tests. Do not flag: what the PR did not introduce, what a linter catches, style nits, a "
    .. 'generic "add tests".',
  "4. Verify each concern: unless the PR is trivial, one subagent per concern, in parallel; inline "
    .. "only when you cannot spawn subagents. Brief it with the location, the PR's intent and a neutral "
    .. 'question ("what does X do when Y?"), never your claim, and ask for evidence (file:line, a trace, '
    .. "or a test it ran) in a short answer. The worktree may not hold the PR: read the head's version "
    .. "(`git show <head>:<path>`), and run tests only in a separate worktree at the head (`git worktree "
    .. "add`). Drop every concern the evidence does not confirm.",
  '5. Build the tour: call the `walkthrough` tool with `purpose` "review", `base` the merge-base range '
    .. "and `untracked` false.",
  "   - `overview`, a few short lines: what the PR claims, whether it does that, the reading order and "
    .. 'why, and the tally "N concerns checked, M kept".',
  "   - Groups ordered by risk, the riskiest first; tests next to the code they cover. Every changed "
    .. "hunk belongs to a step. A group's `summary`, a line or two shown above its first step: what the "
    .. "group is for and the rule its steps are ordered by.",
  '   - Each step has a `title` that states what the chunk does and stands alone (never "Fix" or a '
    .. "file name) and a note (`body`, shown under the title in the diff; in the panel for a step "
    .. "without `line`): 1 to 3 sentences of prose, what the chunk does and why first, then, only "
    .. "when there is something to say, what to check or its link to another step; a step with nothing "
    .. "more to add stays one sentence. No code quoted from its lines, no "
    .. "restating of the diff, nothing the diff does not contain; when you only infer a reason, say so.",
  "   - Markdown in the overview, a `summary` and a `body` is drawn, its markers hidden: use it "
    .. "sparingly. `code` for identifiers (a function, a field, an option; naming one is not quoting "
    .. "code), **bold** for the one thing the reader must check, a few words rather than a sentence (a "
    .. "note with several bold phrases has none), a short list only for parallel points; no headings "
    .. "or tables, each span on one line. A diagram only when the control or data flow changes, only in "
    .. "the overview or a text-only step: a small ```mermaid fenced block (about a dozen nodes or "
    .. "participants at most, short labels), preferably a `flowchart` with a direction (e.g. "
    .. "`flowchart LR`) or a `sequenceDiagram`; one diagram per text is the norm.",
  '   - Each kept concern, about 5 at most, is a step at its range with `attention` "focus", a short '
    .. "`reason`, and a note of 1 to 3 sentences that gives, instead, what to check, the evidence and how "
    .. "sure you are; word an uncertain concern as a question. Concerns come first in their group.",
  "   - When a change only makes sense through code the PR leaves unchanged (the caller of a changed "
    .. "function, the interface it implements), add a step on those unchanged lines, or a context step "
    .. "on a file outside the diff, right before the change it explains, with a note that says what "
    .. "connects them; only where it explains a change.",
  '   - Last, a group with `attention` "skim" of the low-risk files (renames, formatting, generated, '
    .. "lock or vendored files): each a whole-file step (`file`, no `line`) whose `reason` and body say "
    .. "why it is probably safe. Its `summary` says I can skip it by marking the group reviewed.",
  "6. Answer, then draft the review. When the tour returns my annotations, answer my questions (`??`) "
    .. "with the `show` tool; for an annotation that asks you to verify something, verify it as in step 4 "
    .. "and report the result. Then draft the PR review from the other annotations (and a finding I "
    .. "had you verify, when it holds): a summary, then each comment with its path:line and body, in "
    .. "my words, tightened. Open the draft with the `review_document` tool and revise it until I "
    .. "approve it. Then post it as one review with `gh`, as comments only (never approve or request "
    .. "changes), each comment on its line (`gh api` `repos/{owner}/{repo}/pulls/{n}/reviews` with "
    .. "`event` COMMENT and `comments`: `(+)` and `( )` on side RIGHT, `(-)` on LEFT, a range with "
    .. "`start_line`; what cannot sit on a line of the diff goes into the summary), or, without `gh` or "
    .. "a PR, stop at the approved draft. When I "
    .. "leave no annotations, ask me whether to draft a review at all.",
}, "\n")

-- What the review covers when the request names nothing.
local DEFAULT_WHAT = "the current branch against the default one"

---The review-pr protocol: how to review a pull request with the user.
---@return string
function M.text()
  return TEXT
end

---The body of the agent's skill `review-pr` (duet.launch's register_skill()): text(), a blank
---line, then what to review when the user's request names nothing.
---@return string
function M.skill()
  return TEXT .. "\n\nReview what I asked about; when I named nothing, " .. DEFAULT_WHAT .. "."
end

---The prompt of a PR review: text(), a blank line, then the request to review `what` (free text,
---e.g. "PR 123"; nil or blank: the current branch against the default one).
---@param what? string
---@return string
function M.prompt(what)
  local request = (type(what) == "string" and vim.trim(what) ~= "") and vim.trim(what) or DEFAULT_WHAT
  return TEXT .. "\n\nReview: " .. request
end

---`:Duet review-pr [what]`: send prompt() with `what` to the current project's agent (started
---when it does not run), as |:Duet-walkthrough| does; with `!` (opts.bang) only paste it. An agent
---without MCP tools (capabilities.mcp) cannot show the tour: an error, nothing sent.
---@param args string[]
---@param opts? duet.CommandOpts
---@return boolean|nil ok
---@return string|nil err
function M.cmd(args, opts)
  opts = opts or {}
  local agent = require("duet.review.deliver").target_agent()
  if agent and not (agent.capabilities and agent.capabilities.mcp) then
    return nil, ("review-pr: %s cannot show a walkthrough: duet gives it no MCP tools"):format(agent.name)
  end
  local text = M.prompt(opts.rest or table.concat(args, " "))
  local ok, err = require("duet.send").send(text, { submit = not opts.bang })
  if not ok then
    return nil, "review-pr: " .. tostring(err)
  end
  return true
end

-- What :Duet review-pr completes: the shapes of a request.
local REQUESTS = {
  "the current branch against the default one",
  "PR ",
  "branch ",
}

---Completion of `:Duet review-pr`: the requests that start with the words typed so far (`args`,
---then `arglead`), each from the word being completed on, as the command line inserts it.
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
