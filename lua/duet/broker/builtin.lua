---@brief The built-in MCP tools, prompts and agent hooks, as specs that duet.broker registers the first time
--- its registry is used. Each handler `require`s its feature module only when it runs
--- (open_file #14, get_context #14, show #15, request_review #21, review_document #22, the hook
--- plan_review #24, explain #339, the prompt explain #343, the hook status #446, ask_user #454, the hook prompt_context #798, …), so loading this module loads no feature. It registers nothing itself. See |duet-tools|.

local M = {}

---@type duet.broker.ToolSpec[]
M.tools = {
  {
    name = "duet_ping",
    title = "Ping duet",
    description = "Check that duet's connection to the user's Neovim works. Returns pong and the Neovim version.",
    handler = function()
      return ("pong (Neovim %s)"):format(tostring(vim.version()))
    end,
  },

  {
    name = "open_file",
    title = "Open a file in the editor",
    description = "Show the user a file, or lines of it, in their Neovim editor. Call it when you point the "
      .. 'user at code ("the bug is here", "this is the function that handles X") so they see it '
      .. "without searching. The file opens in their code window with the cursor on `line`; "
      .. "`line`..`end_line` is highlighted for a few seconds. The user's focus stays where it was "
      .. "(e.g. in this terminal) unless `focus` is true; but when this terminal floats over the "
      .. "editor, it is hidden so the file can be seen, and the focus goes to the file (the user "
      .. "opens the terminal again to reply). Any other duet terminal floating over the editor is "
      .. "hidden too; when the user was in one, the focus goes to the file. `path` is relative to "
      .. "the project root, "
      .. "or absolute (a file outside the project opens too). Returns what was opened, e.g. "
      .. '"opened src/main.lua:10-20" (the lines clamped to the file), or an error for a missing '
      .. "file or a directory.",
    input_schema = {
      type = "object",
      properties = {
        path = { type = "string", description = "The file: relative to the project root, or absolute." },
        line = { type = "integer", minimum = 1, description = "1-based line to put the cursor on." },
        end_line = {
          type = "integer",
          minimum = 1,
          description = "Last line of the range to highlight (at least `line`; needs `line`).",
        },
        focus = {
          type = "boolean",
          description = "Move the user's focus to the file. Default false: only when they asked to go there.",
        },
      },
      required = { "path" },
    },
    handler = function(args, req)
      return require("duet.tools.open_file").call(args, req)
    end,
  },

  {
    name = "get_context",
    title = "Read the editor's context",
    description = "Read what the user is looking at in their Neovim editor: the file and cursor line of their "
      .. "code window, their selection and its file's diagnostics. Call it when the user refers to "
      .. 'the editor without details ("this", "here", "this function", "the selection", "fix '
      .. 'this error"). The selection is the one shown now, else the last one they made in that file, '
      .. "which may be old: check it fits what they ask. Returns one section per `include` name, "
      .. 'e.g. "this:" with a src/main.lua:L42 line and its code block, "selection:" with a path:L10-L20 line and a code block, '
      .. '"diagnostics:" with one line each; "(none)" when a section is empty. Paths are relative '
      .. "to the project root.",
    input_schema = {
      type = "object",
      properties = {
        include = {
          type = "array",
          items = { type = "string" },
          description = 'What to read (default ["this", "selection", "diagnostics"]): this (file '
            .. "and cursor line), file, selection, function (the function or method at the cursor), "
            .. "class (the class at the cursor), visible (the lines the window shows), diagnostics "
            .. "(the file's), diagnostics_all (every buffer's), diff (the file's changes since the "
            .. "last commit), quickfix, buffers (the open files), or a name the user registered.",
        },
      },
    },
    handler = function(args, req)
      return require("duet.tools.get_context").call(args, req)
    end,
  },

  {
    name = "show",
    title = "Show a document in the editor",
    description = "Show the user a document in a buffer of their Neovim editor, next to their code. Call it "
      .. "for longer content they should read in the editor rather than in this terminal: explanations, "
      .. 'tables, reports, summaries, or when they ask to see something "in a buffer". `content` is '
      .. "markdown by default (set `filetype` for another kind). A call with the same `title` replaces "
      .. "the document shown under it (unless `reuse` is false). Or give `path` instead of `content` to "
      .. "show a file read-only (relative to the project root, or absolute). The user's focus stays "
      .. 'where it was unless `focus` is true. Returns "shown" at once, or an error for bad '
      .. "arguments or a missing file. The user can reopen recent documents later.",
    input_schema = {
      type = "object",
      properties = {
        title = { type = "string", description = "The document's name, one line: the same title replaces it." },
        content = { type = "string", description = "The text to show (give content or path, not both)." },
        path = {
          type = "string",
          description = "A file to show read-only instead: relative to the project root, or absolute.",
        },
        filetype = { type = "string", description = 'Filetype of `content` (default "markdown").' },
        reuse = {
          type = "boolean",
          description = "Replace the document with the same title (default true); false opens another.",
        },
        focus = {
          type = "boolean",
          description = "Move the user's focus to the document. Default false: only when they asked to go there.",
        },
      },
      required = { "title" },
    },
    handler = function(args, req)
      return require("duet.tools.show").call(args, req)
    end,
  },

  {
    name = "request_review",
    title = "Ask the user to review changes",
    description = "Ask the user to review your changes in their Neovim editor, and wait for their "
      .. "review. Call it when the user asks you to request their review (or to make a change and "
      .. "then have it reviewed). A review of the changes opens in a new tab and the call blocks "
      .. "until the user submits it, which may take many minutes. By default the review shows the "
      .. "uncommitted changes, untracked files included; `base` (and `against`) or `staged` choose "
      .. "other changes, as git diff does. Returns the user's annotations in the revdiff format: "
      .. "each starts with a header line, `## path:43 (+)` for a line of the new file, `## path:43-67 "
      .. "(+)` for a range, `## path:18 (-)` for a removed line (old-file numbering) or `## path` for "
      .. "the whole file, followed by the comment. Apply every annotation, then call request_review "
      .. 'again, until it returns "No annotations. The user approved the changes." A result of '
      .. '"The user closed the review without comments." means they ended the review: stop and '
      .. "ask them how to go on. Only one review per session at a time, request_review and "
      .. "review_document alike: a second call while you still wait for one is an error; after a "
      .. "cancelled or timed-out call, a new call closes the earlier review.",
    input_schema = {
      type = "object",
      properties = {
        description = {
          type = "string",
          description = "What you changed and why, in a line or a few: shown at the top of the review.",
        },
        base = {
          type = "string",
          description = 'Review against this ref instead of the uncommitted changes: a ref, "A..B" or '
            .. '"A...B"; "default" is the default branch.',
        },
        against = { type = "string", description = "The second ref, with `base` (default: the worktree)." },
        staged = { type = "boolean", description = "Review the staged changes (the index) instead." },
        untracked = {
          type = "boolean",
          description = "Include untracked files when the worktree is reviewed (default true).",
        },
        files = {
          type = "array",
          items = { type = "string" },
          description = "Only these paths, relative to the project root.",
        },
      },
    },
    -- An agent that gives up on the call without cancelling it would block its later calls:
    -- past the agent's own timeout, the review stops waiting as after a cancel (the review
    -- stays open and `q` sends a prompt).
    timeout_ms = function()
      return require("duet.config").get().tool_timeout_ms
    end,
    on_timeout = "cancel",
    handler = function(args, req)
      return require("duet.tools.request_review").call(args, req)
    end,
  },

  {
    name = "review_document",
    title = "Ask the user to annotate a document",
    description = "Ask the user to review a document in their Neovim editor (a plan, a spec, a design, "
      .. "any text you wrote), and wait for their annotations. Call it when the user asks you to "
      .. "have a document reviewed, or to write one for their review. Give `title` and `content` "
      .. "(the text, e.g. markdown), or `path` to review a file (relative to the project root, or "
      .. "absolute; the title defaults to the path). The document opens read-only in a new tab and "
      .. "the call blocks until the user submits it, which may take many minutes. Returns the "
      .. "user's annotations in the revdiff format: each starts with a header line, `## title:12 ( )` "
      .. "for line 12 of the document, `## title:12-20 ( )` for a range or `## title (file-level)` for the "
      .. "whole document, followed by the comment. Apply every annotation (revise the document), then "
      .. 'call review_document again with the new text, until it returns "No annotations. The user '
      .. 'approved the document." A result of "The user closed the review without comments." means '
      .. "they ended the review: stop and ask them how to go on. Only one review per session at a "
      .. "time, request_review and review_document alike: a second call while you still wait for "
      .. "one is an error; after a cancelled or timed-out call, a new call closes the earlier review.",
    input_schema = {
      type = "object",
      properties = {
        title = {
          type = "string",
          description = "The document's name, one line, e.g. plan.md: the file name of the annotations "
            .. "(required with `content`; default with `path`: the path).",
        },
        content = { type = "string", description = "The text to review (give content or path, not both)." },
        path = {
          type = "string",
          description = "A file to review instead: relative to the project root, or absolute.",
        },
      },
    },
    -- As request_review: past the agent's own timeout, the review stops waiting as after a
    -- cancel (the review stays open and `q` sends a prompt).
    timeout_ms = function()
      return require("duet.config").get().tool_timeout_ms
    end,
    on_timeout = "cancel",
    handler = function(args, req)
      return require("duet.tools.review_document").call(args, req)
    end,
  },

  {
    name = "explain",
    title = "Walk the user through changes",
    description = "Walk the user through changes in their Neovim editor, as an ordered tour, and wait "
      .. "for their review. Call it when the user asks you to explain, present or walk them through "
      .. "changes: yours, or others' that you explain (see `read_only`). Give a `title`, an `overview` (opened "
      .. "first as a page in the diff area, in place of a file: what the changes are for and why, the route, "
      .. "the risk, what you verified; a few lines) and `groups` of `steps`, in the order to read them: "
      .. "related changes together, what a part depends on before it. A step points at a range of a file "
      .. "of the diff (`file`, `line`, "
      .. '`end_line`; `side` "old" for removed lines, old-file numbering), or is text only (no `file`). '
      .. "The overview and a text-only step open as a page in the diff area, in place of a file: markdown, "
      .. "with each Mermaid diagram drawn in place, next to the text it supports. A text-only step is a "
      .. "page that can stand anywhere in the tour: before or after any step, the first and the last "
      .. "included, at the start or the end of a group, or between two groups, as a group of its own "
      .. "whose steps are all text-only. Before a step, a concept the reader needs to follow its code; "
      .. "after steps, what they did together. Add one sparingly, only for a concept the notes cannot "
      .. "carry in 1 to 3 sentences (a protocol, a lifecycle, a data flow, an invariant across files), "
      .. "and never to repeat the notes or restate the diff. Such a concept goes on a page where the "
      .. "reader needs it, not in the overview, which stays the big picture. "
      .. "Every step explains itself in `body`, a note shown under the step's title in the diff (on its "
      .. "page for a text-only step, in the panel for a step on a whole file): 1 to 3 sentences of "
      .. "prose, what the chunk does and why "
      .. "first, then what to check, only when there is something to say; never a restatement of the "
      .. "diff. A page's `body` (a text-only step) runs instead to the few short paragraphs its concept "
      .. "needs. Markdown in `overview`, `summary` and `body` is drawn, its markers hidden: `code` for "
      .. "identifiers, **bold** for the one thing to check (a few words; a note with several bold phrases "
      .. "has none), structure (headings, tables, lists) only where it helps the reader. A page (the "
      .. "overview, a text-only step) takes any markdown: headings, tables, lists, nested ones too, block "
      .. "quotes, fenced code blocks, and spans across lines. A note on code, a step on a whole file and "
      .. "a `summary` are drawn one line at a time: no headings or tables, a short list only for "
      .. "parallel points, each span on one line. A diagram is a "
      .. "```mermaid fenced block, preferably a `flowchart` with a direction (e.g. `flowchart LR`) or a "
      .. "`sequenceDiagram`, small (about a dozen nodes or participants at most, short labels: it is "
      .. "drawn as text), one per text, only on a page, where it may explain any concept, never in a "
      .. "note on code. A step may also point at unchanged "
      .. "lines, or at a file the changes leave unchanged (a context step: e.g. the caller or the "
      .. "interface a change relies on), right before the change it explains: a context step is shown "
      .. "read-only at the reviewed version, new side only, and covers no change. Mark what deserves care with "
      .. '`attention` "focus", and what is routine with '
      .. '"skim", each with an optional short `reason` (e.g. "concurrency", "generated"). The changes are the uncommitted ones by default, untracked files included; '
      .. "`base` (and `against`) or `staged` choose others, as git diff does. Every step must fit "
      .. "the diff (its file in it, or at the reviewed version for a context step; its lines in range on "
      .. "its side). The arguments are checked first, "
      .. "then the steps against the diff: each error names every problem it found, each with its "
      .. "step, and nothing opens. The explanation opens in a new tab "
      .. "on a review of the changes and the call blocks until the user ends it, which may take many "
      .. "minutes. By default (your own changes) it returns as "
      .. "request_review does: the user's annotations in the revdiff format "
      .. '(apply them), "No annotations. The user approved the changes." or "The user closed the '
      .. 'review without comments." (stop and ask them how to go on). With `read_only` true (changes '
      .. "that are not yours to edit: a pull request, a teammate's branch) the annotations come after "
      .. "instructions to answer them with `show`, never editing the code or posting anything; "
      .. '"The user went through the changes and left no annotations. …" or "The user closed the '
      .. 'explanation without comments. …" Only one review per session '
      .. "at a time, with request_review and review_document: a second call while you still wait "
      .. "for one is an error.",
    input_schema = {
      type = "object",
      properties = {
        title = { type = "string", description = "The explanation's title, one line." },
        overview = {
          type = "string",
          description = "The big picture, opened first as a page in the diff area, in place of a file, in a few "
            .. "lines (may be empty): "
            .. "what the changes are for and why, the route the tour takes, where the risk is, what is "
            .. "mechanical, and what you verified and how. Markdown is drawn, its markers hidden, with the "
            .. "style of `body`: as a page, it takes any markdown (headings, tables, lists, nested ones too, "
            .. "block quotes, fenced code blocks, spans across lines), structure only where it helps the "
            .. "reader. A diagram, drawn in place, may explain any "
            .. "concept: a small ```mermaid fenced block, a `flowchart` with a direction (e.g. "
            .. "`flowchart LR`) or a `sequenceDiagram`, one per text. A concept that a step needs goes "
            .. "on a page (a text-only step) where the reader needs it instead: before or after any step, "
            .. "or between groups.",
        },
        groups = {
          type = "array",
          minItems = 1,
          description = "The groups of steps, in reading order.",
          items = {
            type = "object",
            properties = {
              title = { type = "string", description = "The group's title, one line." },
              summary = {
                type = "string",
                description = "Shown above the group's first step, in a line or two: what the group is for "
                  .. 'and the rule its steps are ordered by (e.g. "the type, then its two callers, then the test"). '
                  .. "Markdown is drawn, its markers hidden, as in a note on code (one line at a time, on a "
                  .. "text-only step's page too): no headings or tables, a short list only for parallel "
                  .. "points, each span on one line.",
              },
              attention = {
                type = "string",
                enum = { "focus", "skim" },
                description = '"focus": read it with care; "skim": routine.',
              },
              reason = {
                type = "string",
                maxLength = 40,
                description = 'Why the attention, a few words (e.g. "concurrency", "generated"); at most 40 '
                  .. "characters. Shown with it: [focus: concurrency].",
              },
              steps = {
                type = "array",
                minItems = 1,
                description = "The group's steps, in reading order.",
                items = {
                  type = "object",
                  properties = {
                    title = {
                      type = "string",
                      description = "One line, shown in the panel and above the step's first line: a specific "
                        .. 'statement of what the chunk does that stands alone (not "Fix" or a file name).',
                    },
                    body = {
                      type = "string",
                      description = "The note, shown under the step's title in the diff (on its page "
                        .. "for a text-only step, in the panel for a step on a whole file): 1 to 3 "
                        .. "sentences of prose, what the chunk does and why "
                        .. "first, then what to check, only when there is something to say; no code quoted "
                        .. "from its lines (naming an identifier is not quoting), no restating of the diff "
                        .. "(may be empty); on a page (a text-only step), the few short paragraphs its "
                        .. "concept needs instead. Markdown is drawn, its markers hidden: `code` for "
                        .. "identifiers (a function, a field, an option), **bold** for the one thing the "
                        .. "reader must check, a few words (a note with several bold phrases has none), "
                        .. "structure only where it helps the reader. On a page (a text-only step), any "
                        .. "markdown: headings, tables, lists, nested ones too, block quotes, fenced code "
                        .. "blocks, spans across lines. A note on code or on a whole file is drawn one line "
                        .. "at a time: no headings or tables, a short list only when the note has parallel "
                        .. "points, each span on one line. A diagram only on a page (a text-only step), where it may explain any "
                        .. "concept, drawn in place: a small ```mermaid fenced block, a `flowchart` with a "
                        .. "direction (e.g. `flowchart LR`) or a `sequenceDiagram`, one per text; never in "
                        .. "a note on code.",
                    },
                    attention = {
                      type = "string",
                      enum = { "focus", "skim" },
                      description = "As the group's, for this step.",
                    },
                    reason = {
                      type = "string",
                      maxLength = 40,
                      description = "As the group's, for this step.",
                    },
                    file = {
                      type = "string",
                      description = "A file of the diff, or an unchanged file at the reviewed version (a "
                        .. "context step, new side only), relative to the project root; none: a text-only step, "
                        .. "a page in the diff area, in place of a file, that explains a concept anywhere in the "
                        .. "tour: before or after any step, or between groups, in a group of its own.",
                    },
                    side = {
                      type = "string",
                      enum = { "new", "old" },
                      description = 'The side `line` is on: "new" (default) or "old" (removed lines; '
                        .. "not for a context step).",
                    },
                    line = {
                      type = "integer",
                      minimum = 1,
                      description = "The first line of the range (needs `file`).",
                    },
                    end_line = {
                      type = "integer",
                      minimum = 1,
                      description = "The last line of the range (at least `line`; needs `line`).",
                    },
                  },
                  required = { "title", "body" },
                },
              },
            },
            required = { "title", "steps" },
          },
        },
        read_only = {
          type = "boolean",
          description = "The changes are not yours to edit (a pull request, a teammate's branch): the "
            .. "annotations are questions and remarks to answer with `show`; never edit the code or post "
            .. "anything (default false).",
        },
        base = {
          type = "string",
          description = 'Walk through the changes against this ref instead of the uncommitted ones: a ref, "A..B" '
            .. 'or "A...B"; "default" is the default branch.',
        },
        against = { type = "string", description = "The second ref, with `base` (default: the worktree)." },
        staged = { type = "boolean", description = "The staged changes (the index) instead." },
        untracked = {
          type = "boolean",
          description = "Include untracked files when the worktree is walked through (default true).",
        },
      },
      required = { "title", "overview", "groups" },
    },
    -- As request_review: past the agent's own timeout, the review stops waiting as after a
    -- cancel (the review stays open and `q` sends a prompt).
    timeout_ms = function()
      return require("duet.config").get().tool_timeout_ms
    end,
    on_timeout = "cancel",
    handler = function(args, req)
      return require("duet.tools.explain").call(args, req)
    end,
  },

  {
    name = "ask_user",
    title = "Ask the user a question",
    description = "Ask the user to choose or decide something in their Neovim editor, and wait for "
      .. "the answer. If you have a tool of your own for asking the user questions, use that "
      .. "instead. Give 1 to 4 `questions`, each with the `question` (a full sentence), a short "
      .. "`header` (a few words) and 2 to 4 `options` (a `label` each, and an optional "
      .. "`description` of what it means); `multi_select` true lets the user pick several. The user "
      .. "may always type an answer of their own instead. duet shows the questions one at a time in "
      .. "a popup, and the call blocks until the user answers them all, which may take minutes. "
      .. "Returns one line per question, `<question> → <answer>`: the label picked, the labels "
      .. 'picked joined with ", ", or the text the user typed. "The user dismissed the question." '
      .. "means they chose not to answer: go on without it, or ask in your reply. Only one question "
      .. "per session at a time: a second call while you still wait for one is an error.",
    input_schema = {
      type = "object",
      properties = {
        questions = {
          type = "array",
          minItems = 1,
          maxItems = 4,
          description = "The questions, asked in this order.",
          items = {
            type = "object",
            properties = {
              question = { type = "string", description = "The question, a full sentence; unique in the call." },
              header = { type = "string", description = 'A short label, a few words (e.g. "Auth method").' },
              options = {
                type = "array",
                minItems = 2,
                maxItems = 4,
                description = "The choices; the user may also type an answer of their own.",
                items = {
                  type = "object",
                  properties = {
                    label = { type = "string", description = "The choice, a few words; unique in the question." },
                    description = { type = "string", description = "What the choice means, in a line." },
                  },
                  required = { "label" },
                },
              },
              multi_select = {
                type = "boolean",
                description = "The user may pick several options (default false).",
              },
            },
            required = { "question", "header", "options" },
          },
        },
      },
      required = { "questions" },
    },
    -- Past the agent's own timeout the question stops waiting as after a cancel: the popup closes.
    timeout_ms = function()
      return require("duet.config").get().tool_timeout_ms
    end,
    on_timeout = "cancel",
    handler = function(args, req)
      return require("duet.tools.ask_user").call(args, req)
    end,
  },
}

---@type duet.broker.PromptSpec[]
M.prompts = {
  {
    name = "review",
    title = "Review loop",
    description = "Ask for the user's review of the current changes and apply it until they approve.",
    handler = function()
      return "Call request_review for the current changes, apply every annotation, then call it again until "
        .. "there are none. If the user closes the review without comments, stop and ask them how to go on."
    end,
  },
  {
    name = "explain",
    title = "Explain",
    description = "Explain changes to the user with the explain tool: ordered, grouped steps; a pull request read-only.",
    arguments = {
      {
        name = "what",
        description = 'What to present, e.g. "the last commit" or "PR 123" (default: the uncommitted changes).',
        required = false,
      },
    },
    handler = function(args)
      return require("duet.review.explain.prompt").prompt(args.what)
    end,
  },
}

---Agent hooks, run by the hook bridge (`bridge/hook.lua`, launch.hook_command()).
---@type duet.broker.HookSpec[]
M.hooks = {
  {
    name = "plan_review",
    title = "Plan review",
    description = "The agent's plan, before it leaves plan mode, opens as a document review; the "
      .. "annotations deny the tool call (the agent's plan hook: capabilities.plan_hook).",
    -- No timeout of its own: the agent's hook timeout (plan.timeout, set in the session's
    -- settings when it starts) kills the hook process, the broker cancels the request ("bridge
    -- gone"), and the review stops waiting: it stays open and `q` sends a prompt.
    handler = function(payload, req)
      return require("duet.plan").call(payload, req)
    end,
  },
  {
    name = "ask_user",
    title = "Agent's question",
    description = "The agent's own question tool asks the user in duet's question popup; the answers "
      .. "answer the tool call (the agent's question hook: capabilities.question_hook).",
    -- No timeout of its own: the agent's hook timeout (ask.timeout, set in the session's
    -- settings when it starts) kills the hook process, the broker cancels the request ("bridge
    -- gone"), and the popup closes.
    handler = function(payload, req)
      return require("duet.ask.hook").call(payload, req)
    end,
  },
  {
    name = "status",
    title = "Agent status",
    description = "The agent reports what it does (it took a prompt, ended its turn, asks the user "
      .. "something, waits): duet's status of the session (capabilities.status). The agent does not "
      .. "wait for it.",
    handler = function(payload, req)
      return require("duet.status").hook(payload, req)
    end,
  },
  {
    name = "prompt_context",
    title = "Typed placeholders",
    description = "The user submitted a prompt: the context of the {name} placeholders typed in it, as "
      .. "get_context gives it, added to the prompt (capabilities.prompt_hook).",
    handler = function(payload, req)
      return require("duet.context.typed").hook(payload, req)
    end,
  },
}

return M
