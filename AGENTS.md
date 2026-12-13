# AGENTS.md

Guidance for AI agents (and humans) working on **duet.nvim**. Read this before you start an issue.
The full design and roadmap live in [issue #1](https://github.com/ksysoev/duet.nvim/issues/1). Each work item is a
GitHub issue with scope, interfaces, acceptance criteria and dependencies.

## What duet is

A Neovim plugin for pairing with AI coding agents. It combines three things:

1. **Agent terminal + context** (like [sidekick.nvim](https://github.com/folke/sidekick.nvim)): run the agent CLI in a
   Neovim terminal and send it the current file, selection, diagnostics or prompt templates.
2. **Agent → editor channel**: the agent can open files, show documents in buffers, and read editor context, through an
   MCP server that duet provides.
3. **Review loop** (like [revdiff](https://github.com/umputun/revdiff)): a diff/document review UI with line
   annotations. The output uses the revdiff annotation format. A review is started by the user (results are sent as a
   prompt) or by the agent (a blocking tool call that returns the annotations). Plan review hooks into the agent's plan
   mode.

**duet is agent-agnostic.** Claude Code, Codex CLI, opencode and GitHub Copilot CLI are the built-in adapters; others
follow. Never let agent-specific knowledge leak into core modules.

## Status

Early development. Work through the issues in milestone order: M0, M1, M1.5 Stability (tracked in #95), then M2 to
M5. Before you start an issue, check that its dependencies are merged. If the code disagrees with this file or #1, the
merged code wins. Update this file in the same PR when you change architecture or conventions.

## Architecture

```
┌──────────────────────── Neovim (parent) ────────────────────────┐
│ terminal  send  context  links  show  review/*  plan            │
│      │ chansend (bracketed paste)                               │
│      ▼                                                          │
│  [agent TUI]            broker: pending requests by id          │
│      │                     ▲   (resolved when the user acts)    │
│      │                     │ msgpack-RPC over $NVIM socket      │
└──────┼─────────────────────┼────────────────────────────────────┘
       │ stdio MCP           │                    hook (stdin JSON)
       ▼                     │                          │
  nvim -l bridge/mcp.lua ────┘     nvim -l bridge/hook.lua ◄── agent hooks
```

- **Editor → agent**: text is written to the agent's terminal job with bracketed paste (`send.lua`).
- **Agent → editor**: duet starts the agent with a **per-session MCP config** pointing at `bridge/mcp.lua`, run with
  `nvim -l` (Neovim as a Lua interpreter, so there are no Node/Python/Go dependencies). The bridge speaks MCP
  (newline-delimited JSON-RPC) on stdio and talks to the parent editor through `$NVIM`, which duet sets in the agent's
  environment.
- **Blocking calls never block the editor.** The bridge submits a request to `duet.broker`, which returns an id at
  once. The handler resolves it later, e.g. when the user submits a review, and the bridge polls or is notified. The
  agent's tool timeout is raised through the adapter's env.
- **Hooks** (plan review) use the same RPC/broker path through `bridge/hook.lua`.
- **No global side effects**: all agent config (MCP config, hook settings, system prompt) is generated per session in
  `stdpath("run")/duet/<session-id>/` (mode 0600) and passed with CLI flags. Never write to the user's
  `~/.claude.json`, `~/.claude/settings.json`, or any other agent's global config.

## Module map

A module marked *planned* does not exist yet: the marker gives the milestone and the issue that add it. Every other
path below exists. `tests/test_doc.lua` checks both, so the PR that adds a module drops its marker.

```
plugin/duet.lua            -- defines :Duet and the <Plug>(duet-…) mappings; loads no duet module at startup
lua/duet/
  init.lua                 -- setup(), public API (send, review, …)
  config.lua               -- defaults, merge, validation; walkthrough_keys() (review.walkthrough with the leaders
                           --   of now: a group default the user did not set left out, silently, while a step key
                           --   the user set overlaps it, and the diagram default while a step or group key the
                           --   user set does (YIELDS_TO); a key that clashes left out, with why)
  commands.lua             -- :Duet <sub> dispatcher and completion registry
  health.lua               -- :checkhealth duet, with a check registry
  util.lua  log.lua        -- notify, one line of a caught error, shorten (a reason in a message), paths, git
                           --   root, a private directory (mkdir_private, uv-based), poll (cancellable timer check), recent code windows per
                           --   tab, restore_focus (back to a window and its mode after a tool moved the focus),
                           --   has_numbers (a window shows line numbers); file logger
  buf.lua                  -- duet's own buffers: a unique name (`name (2)`, …), a scratch buffer, the lines of
                           --   a read-only buffer (set_lines), text split into lines, word wrap; a file's own
                           --   buffer loaded, unless it has a swap file (load_file, swap_file: no prompt);
                           --   away_from_terminal (scratch, load_file and show's content run from a window that
                           --   shows no terminal: Neovim's autocmd window would resize the current terminal's pty)
  utf8.lua                 -- UTF-8 for the JSON duet writes: repair (U+FFFD), find_invalid, encode (pure; the bridge
                           --   loads it too)
  version.lua              -- duet's version: parse (`rocks-*/duet.nvim/<ver>-<rev>` in a path → `<ver>`, pure), get
                           --   (the bridge dir's path resolved, else "dev"; the bridge loads it too)
  agents/init.lua          -- adapter registry and user overrides; mcp_json (spec.mcp as the `mcpServers` JSON
                           --   most CLIs read, pure; the Claude adapter's mcp.json, the manual's adapter recipe);
                           --   skill_md (a skill's SKILL.md: YAML frontmatter, then its content; pure; the Claude
                           --   and Copilot adapters' plugins)
  agents/claude.lua        -- Claude Code adapter; its plan hook's formats (read_plan: tool_input.plan or
                           --   planFilePath; plan_decision: the PreToolUse hookSpecificOutput JSON, an
                           --   allow with tool_input as updatedInput); hook_events (plan_review:
                           --   PreToolUse of ExitPlanMode; status: UserPromptSubmit, Stop, Notification,
                           --   SessionStart, PostToolUse (busy, every tool: needs you clears once a granted tool
                           --   has run), StopFailure only from 2.1.78 and PostToolUseFailure only from 2.1.119,
                           --   has_stop_failure and has_post_tool_use_failure of spec.version); spec.hooks in one settings.json (hooks.<event>);
                           --   no settings.json of its own when its cmd or args pass --settings (hook_off:
                           --   every hook);
                           --   its health warns about that, about other ExitPlanMode hooks in Claude's settings
                           --   (plan_hook_conflicts, pure; the user's and the project root's files, each read once,
                           --   never written) and about a settings file it cannot read; the sign-in
                           --   (`auth status`, from 2.1.40: has_auth_status; auth_report, pure; the method only);
                           --   skills as a plugin `duet` in the run dir (`--plugin-dir`, SKILL.md with YAML
                           --   frontmatter), its health: `--help` lists `--plugin-dir` (has_plugin_dir, pure)
  agents/claude/screen.lua -- Claude Code's screen: classify lines, parse the input box, busy (the spinner row
                           --   above the box, `esc to interrupt` in its footer; nil: no footer row, a
                           --   menu or picker open (rows in their layout), or a footer row cut with `…`) (pure)
  agents/codex.lua         -- Codex CLI adapter: everything as `-c` TOML overrides (MCP server, its tool timeout,
                           --   env_vars the bridge needs, developer_instructions), no files; a small TOML value
                           --   encoder (M.toml); an MCP name that is not a bare key refused; no plan hook;
                           --   the hook `status` as `-c notify=[…]` (status: done only; read_status,
                           --   read_conversation: `thread-id`; hook_off: a `-c notify` of the user's in cmd or
                           --   args); screen_busy (#484: a turn no notify ends ends as idle); an outer Codex
                           --   session's variables (SESSION_ENV) and tmux's (TERMINAL_ENV, #503) unset in the
                           --   agent's env and its health's; its health: the sign-in (`login status`:
                           --   auth_report, pure), the status off
  agents/codex/screen.lua  -- Codex's screen: the composer (the last `› ` row), its input rows, dialogs, busy (the
                           --   footer's `esc to interrupt`, else the nearest first-column row above the composer:
                           --   the status row `(0s • esc to interrupt)`; nil: without the hint or cut with `…`) (pure)
  agents/copilot.lua       -- GitHub Copilot CLI adapter: duet's MCP server as `--additional-mcp-config @<run
                           --   dir>/mcp.json` (mcp_config, pure: a `local` server, tools `*`, tool_timeout_ms as
                           --   its timeout), the skills as a plugin `duet` (`--plugin-dir`, plugin.json at its
                           --   root), the system prompt as `.github/instructions/duet.instructions.md` of a run
                           --   dir directory named in `COPILOT_CUSTOM_INSTRUCTIONS_DIRS` (instructions_dirs: after
                           --   the user's from agents.copilot.env); tmux's variables unset in the agent's env and
                           --   its health's (TERMINAL_ENV); no read_screen, no hooks; its health: the version
                           --   (parse_version), the sign-in not checked, the variable only in the editor's env
  agents/opencode.lua      -- opencode adapter: duet's MCP server and the system prompt's file (`instructions`) in
                           --   `OPENCODE_CONFIG_CONTENT` (config_content, pure: the user's value from
                           --   agents.opencode.env merged in; not a JSON object: an error), the prompt in the run
                           --   dir; no read_screen, no hooks; its health: the version (parse_version: v1 and v2),
                           --   the user's value (check_user_config), one only in the editor's env
  terminal.lua             -- agent sessions (spawn, show/hide, toggle, exit); session.skills and session.hooks (the
                           --   skills and duet hooks given at start), session.conversation_id (duet.status sets it)
  terminal/screen.lua      -- screen snapshot (pty height, screen lines) for the adapter's read_screen; last_line
                           --   (the end of the output, where an unseen exited terminal opens)
  terminal/exec.lua        -- whether a just-started job's process has run exec (watch, on util.poll; wait before a wipe)
  terminal/exec_guard.lua  -- ExecGuard (session.exec_guard): the process until it has run exec (pending, watch,
                           --   hidden start float); stop (SIGKILL before exec), settle (BufWinLeave wait)
  terminal/repaint.lua     -- after a tab close that took the tabline away (TabClosed, showtabline=1, one tab
                           --   left): the pty a row smaller, then its size, so the agent redraws (#207),
                           --   each once the agent answered (the first once it was quiet: #505);
                           --   session:repainting(), which a send's ready step waits for
  terminal/size.lua        -- split and float sizes, window configs (pure)
  terminal/layout.lua      -- terminal windows: layout options, recorded sizes, hand sizes, re-layout on resize
  terminal/lifecycle.lua   -- what open, toggle, ensure and send do in each session state (pure)
  terminal/keys.lua        -- the terminal key actions: one table read by config, the mappings and links
  terminal/exit.lua        -- the agent's exit: reason, output tail, message and hint (pure); handle() closes or
                           --   keeps the exited terminal (close_on_exit, restart/close keys) and reports it
  terminal/windows.lua     -- window and buffer plumbing: last window, empty buffer, close a terminal's windows
                           --   (or give a lent one back), wipe its buffer (settled writes, a retry), run a
                           --   function once no cmdwin is open
  send.lua                 -- bracketed paste, submit, readiness; the queue per session
  send/box.lua             -- decisions on the input box: paste shown, Enter taken (pure)
  send/delivery.lua        -- one send as named steps (ready, paste, shown, enter, settle), each checking the session
  context/init.lua         -- provider registry, editor(), target(), capture(), render() of {name}
  context/providers/*.lua  -- built-in providers ({file},{this},{selection},…)
  context/prompts.lua      -- prompt templates and :Duet ask
  links.lua                -- path:line links in terminal output: lookup in buffers, open, follow, jump, highlight
  links/parse.lua          -- parse references in text (pure)
  links/resolve.lua        -- resolve a path against the root and the git root
  links/find.lua           -- references in terminal rows, with the wrap rules (pure given a resolver)
  links/osc8.lua           -- OSC 8 hyperlinks the agent prints
  links/mouse.lua          -- open links with a mouse click; its health report
  open.lua                 -- open a location in the best code window (links, tools): one loop over the candidates
  open/plan.lua            -- the window choice over a snapshot of window facts (pure)
  open/facts.lua           -- that snapshot, the target file and file ids, read from the editor
  open/txn.lua             -- state captured once per open, one rollback after a failed attempt
                           --   (the tab's recorded code windows included)
  open/edit.lua            -- `:edit` in a window, with its outcome (opened, left, interrupted, quit, kept,
                           --   closed)
  watch.lua                -- auto checktime; queries of its state (is_active, watched_dirs, pending_dirs, …)
  launch.lua               -- session options (bridge command, system prompt parts, skills, tool timeout), LaunchSpec
                           --   (parts gated on capabilities), plan check, $NVIM, $DUET_SESSION, $DUET_LUA_DIR and
                           --   $DUET_LOG_LEVEL, run dir files, the bridge lookup (bridge_dir: next to lua_dir(), else
                           --   'runtimepath'; none: a session without MCP, hooks or skills, one notification), argv redaction, the job's env (job_env: clear_env when the plan unsets a variable),
                           --   hook_command (an adapter's command of a duet hook),
                           --   agent_version (cmd + the adapter's version_args, once per editor for a command, env and root,
                           --   in that root, 1 s at most: spec.version)
  broker.lua               -- MCP tool and prompt registry, agent hook registry, plus pending requests by id
                           --   (tools and hooks, one lifecycle); timeouts (fail or cancel); registers the built-in
                           --   specs on the registry's first use; list_prompts(session_id) leaves out a session's
                           --   skills (reads duet.terminal's session.skills)
  broker/builtin.lua       -- the built-in tool, prompt and hook specs (duet_ping, open_file, get_context, show,
                           --   request_review, review_document, walkthrough; the prompts review, walkthrough and
                           --   review-pr; the hooks
                           --   plan_review and status), handlers that require their module when they run
  tools/common.lua         -- shared by the tool handlers: arg (JSON null as nil), check (arguments against a small
                           --   type spec), session (the call's session and root, strict or with a fallback),
                           --   review_spec (base, against, staged, untracked → a review spec)
  tools/open_file.lua      -- MCP tool open_file: open a file at lines (duet.open), highlight them, keep focus
  tools/get_context.lua    -- MCP tool get_context: context providers over the code window, last selection
  tools/show.lua           -- MCP tool show: arguments to duet.show, the session's root
  tools/request_review.lua -- MCP tool request_review: its arguments and the changes, a review on duet.review.waiting
  tools/review_document.lua -- MCP tool review_document: its arguments (content or a file), a document review on
                           --   duet.review.waiting
  tools/walkthrough.lua    -- MCP tool walkthrough: its arguments, the changes, the tour checked against them (paths
                           --   made the diff's; both sides of every file read, 8 at a time; a step on a file not in
                           --   the diff a context step: its repo path, the source's set_context() and
                           --   spec.context, its new side read), the changes no step covers (diff.hunks),
                           --   duet.review.walkthrough on duet.review.waiting; `purpose` ("changes", or "review":
                           --   changes the agent must not edit) picks the answers and the fallback prompt
  show.lua                 -- documents shown: scratch buffers or read-only files (a copy when the file has a
                           --   swap file), one window per tab, the recent ones (list, reopen, complete: :Duet
                           --   history lists them; a show with `{ listed = false }` is not one)
  review/source.lua        -- git ranges → files and old/new contents (git plumbing, no UI; a worktree side
                           --   read from a regular file or a symlink only, else `not a regular file`, #619), the git
                           --   duet.review.SourceLike (scope, labels, real path); repo_state() for the default;
                           --   context files (spec.context, set_context()) listed after the changes;
                           --   context_files(paths) (the annotated files the review does not list that the
                           --   new side has: in the worktree a readable file (lstat) not through a symlinked
                           --   directory out of the repo, else one `cat-file --batch-check`; no `.git` segment)
  review/store.lua         -- annotation model (add replaces at the same place), saved as JSON in stdpath("state")
                           --   (debounced, flushed on exit), one Store per key; key(root, scope) names a review;
                           --   comment text repaired to UTF-8, a file name that is not UTF-8 refused (on load:
                           --   that annotation left out, with a warning); indexed by id and place: get/at give
                           --   copies, find/each the stored records (read-only, for loops); restore(list);
                           --   a file changed on disk by another editor (stat: mtime, size, inode) merged in
                           --   before a save, a clear and a reopen (refresh, on_merge); each annotation saved
                           --   with a uid (the same in every editor), ids local to each editor; clear(handed?)
                           --   removes only the annotations handed over
  review/store/merge.lua   -- three-way merge of two editors' annotations by uid against the last synced
                           --   version (text and position apart, places checked on the merged set); this
                           --   editor's wins a conflict, its ids never change; place_key (pure)
  review/format.lua        -- revdiff annotation format: format (byte-identical to revdiff) and parse (pure);
                           --   is_question/has_questions (revdiff's "ask instead of instruct", rules given)
  review/args.lua          -- :Duet review arguments → a source spec (--annotations=<file>, the revdiff file
                           --   session.lua preloads); smart_default(repo state) (pure)
  review/diff.lua          -- hunks of two versions (vim.diff, linematch as diff mode pairs lines), a window line →
                           --   side and line, hunk_end, across (the other window's gap in line with one) (pure)
  review/pad.lua           -- blank virtual lines in the other diff window in line with the virtual lines of a
                           --   namespace (an annotation's text), through the renderer's across(); at paired gaps
                           --   (across() round-trips) only what the other side's own lines there lack; one Pad per
                           --   owner; where the owner has lines below a line, after them in its own mark (its
                           --   fit(); highlight DuetPadBlank, left out of the heights: own()); each pad's rows
                           --   tagged (Pad.tag), so pads of two owners share a note's mark (refit); a block of
                           --   lines facing filler lines (block(), #506) is its Layer's (one per view,
                           --   view:layer()): drawn filler lines and blank rows after everything else at the
                           --   filler's gap (a mark above the next line at its end), blank rows after the block
                           --   (below its last line at its end); the lines above the next line stay right
                           --   above it, facing filler (a blank row each on the filler side)
  review/ui.lua            -- review tab (internal to review/session.lua, its one owner): lifecycle, keys,
                           --   reviewed marks, reload; open_store() and the owner's access to the annotations
                           --   (annotations, clear, restore); the triggers of on_relined (edits of a shown
                           --   buffer, 'diffopt', 'fillchars'), after the annotator's pad
  review/keys.lua          -- the review's keys: one table (data only, no requires) read by the view, the review
                           --   session, the walkthrough and config (the walkthrough-key check): each key's
                           --   lhs, on the file's own buffer as typed or after <LocalLeader> (every key but
                           --   the panel's <CR>: one rule, #617), the owner keys
                           --   (q, Q, O, r), the panel's only, the panel's mouse keys, the walkthrough's key names
                           --   (step, group and diagram keys)
  review/panel.lua         -- the review's file panel (REVIEWED: the reviewed mark, also the walkthrough outline's):
                           --   its buffer, window and lines, drawn from the view's model:
                           --   the state line, then an outline (entries with a label, marks, an indent, a file
                           --   and an optional side and line); the file list is one, built by the view; the
                           --   description's markdown drawn while the model's `markdown` is on (a walkthrough's,
                           --   #576: review/markdown.lua, spans over DuetReviewDescription); in the model's
                           --   `parts` also while it is off (each as written, a part's `hl` its group: a
                           --   walkthrough's diagram placeholder, #579)
  review/icons.lua         -- the file list's icons (#598): the provider found now (mini.icons once set up, else
                           --   nvim-web-devicons, pcall(require)), lookup(cache?) (path → icon and highlight group;
                           --   nil with review.icons off or no provider; never throws; with the view's cache,
                           --   each path asked once while the provider's module table stays; a view's load() clears it, #612), health (`review` section)
  review/header.lua        -- the header of a review without a panel: a window across the top of its tab; the
                           --   state line and the description, which the owner sets with view:set_description()
                           --   (its markdown and parts drawn as the panel's, wrapped to the window's width; drawn
                           --   again, its height fitted, on a WinResized that changed its width, #582)
  review/overlay.lua       -- a key overlay on buffers not the overlay's own (the file's own buffer in a review):
                           --   holders, the buffer's own mappings saved and put back
  review/document.lua      -- a document to review: check, its source (one file, the title; scope: title and a
                           --   hash of the text; own_buffer() false: the help lists no keys of a file's own
                           --   buffer), filetype, read a file (BOM and dos line ends dropped); no UI
  review/render/native.lua -- the native renderer (diff mode) behind duet.Renderer, the view's default;
                           --   a file in one pane (alone(): a context file and an added file, the old window
                           --   closed, every line "+", or a deleted one, the new window closed, every line "-";
                           --   an added or deleted file's lines colored with
                           --   DuetReviewFileAdded/Deleted, a mark of its own namespace that grows with edits,
                           --   gone when the file leaves); an `auto`
                           --   'signcolumn' of the diff windows fixed at its widest while they show a file
                           --   (fix_signcolumn/restore_signcolumn; `number` without line numbers `yes:1`,
                           --   following 'number' and 'relativenumber'; a window split from one gets its
                           --   own value; a value the user set meanwhile left alone); a 'winbar' on each diff window that shows a
                           --   file, `<path> · <label>` (winbar(), pure; `context` for a context file), its own
                           --   value back before the buffer leaves (set_winbar/restore_winbar); a window split
                           --   from a diff window into another tab, alone in a diff there, gets 'diff' off at
                           --   once (WinNew: split_off_diff; one that joins a diff of its tab left alone), and
                           --   every other window of the review's tab that diffs when another file is shown, a
                           --   file shown alone, or on close (place, close: diffoff_splits); those splits tracked
                           --   by window id (track_splits), so one moved later into another tab, alone in a diff
                           --   there (nvim_win_set_config: no event), gets 'diff' off on a file shown, on close
                           --   and on TabEnter (check_moved_splits)
  review/render/document.lua -- the document renderer: one read-only window `duet://doc/<title>`, every line " "
  review/annotate.lua      -- annotations in a review: add/edit/delete/list/navigate, input float, signs and
                           --   virtual lines, extmark anchors synced to the store; generic over an AnnotateTarget
  review/session.lua       -- review session: q submit / Q discard / O flush over a view, on_submit; events
                           --   (on: handed, discarded, closed, shown, relined, ended); :Duet review (smart default, sends to the
                           --   agent), :Duet annotate (a document); the resume prompt of those two; history
                           --   records (a listener); statusline()
  review/deliver.lua       -- the send path of a review's annotations: review_prompt(), send_review(),
                           --   send_review_to(agent_of), the order of the sends, the restore after a failed send;
                           --   questions_block/with_questions (review.questions.instructions), target_agent()
  review/waiting.lua       -- a review an agent waits on: one per agent session, answered once (the owner's
                           --   answers), a prompt once the agent stops waiting; state() for tests
  review/walkthrough.lua   -- a walkthrough on a review session: its outline, description and keys (step keys,
                           --   r, group keys: next/previous group, mark a group reviewed), the position and
                           --   reviewed steps (the description: the overview's, a step's with no line; none for
                           --   a step on code), the current step's range marked by its line numbers, else
                           --   (no 'number' nor 'relativenumber', again on their OptionSet) a sign-column
                           --   bar, no background on its text (mark(), while the view shows its file; in the
                           --   review's window only); the session's events and its autocmds, handed to its
                           --   markers (review/walkthrough/markers.lua: draw on each `shown` and step, the pad
                           --   on `relined`, cleared on `ended`, the scroll, resize, option and wheel events);
                           --   a step's lines follow the edits typed in the file's own buffer (`relined` with
                           --   `typed`: an extmark of its own tracks them while its file is shown, set for the
                           --   steps the markers drew; markers, range and step keys read them), not the file
                           --   read again from disk (FileChangedShellPost: its tracks put back, its line number
                           --   kept); the description in parts with a placeholder per ```mermaid fence of the
                           --   overview and a text step's body, those fences given to its diagram float
                           --   (review/walkthrough/diagram.lua; the diagram key `gm`), closed on `ended`
  review/walkthrough/diagram.lua -- a walkthrough's Mermaid diagrams (#579): placeholders (a description's parts, each
                           --   fence of a part with `diagrams` a line `[diagram: <first line>] gm` in its place in
                           --   that part, its indent or bullet kept, its `hl_lines` DuetDiagramHint (#588), and the
                           --   sources), content (rendered lines, `rendering…`, a failure's
                           --   reason in DuetDiagramError and its source, a rule between two), title
                           --   (`· <key>, zl/zh scroll` when cut), geometry (wider than the diff area: widened to the left
                           --   into `room`, its right edge kept, #602), cut and markers (a cut row's `→`, a
                           --   scrolled one's `←`) (pure); Diagram: a float (`duet://diagram`, not entered,
                           --   `relative = "editor"`) over the review tab's diff windows, sized to its content
                           --   (over the panel, up to the editor's width, when wider), its markers virtual text at
                           --   window columns (DuetDiagramHint; again on its WinScrolled), unscrolled for another
                           --   position; the renders of the position current (duet.diagrams; a result of another position dropped), laid out again on
                           --   VimResized, WinResized, TabEnter and the session's `shown`; only in the review's
                           --   tab; the key: focus it, back (also `q` in it), hide it until the key shows it again;
                           --   no review window, no code window
  review/walkthrough/markers.lua -- a walkthrough's step markers (Markers.new), reaching the review only through
                           --   the target it is given (the view's windows, across, fit and layer, the steps'
                           --   lines read only, the position and the file shown, the owner's redraw): a sign and
                           --   a virtual line above (the steps on one line in
                           --   one mark, their lines in step order, #518; the current step's: its attention and
                           --   reason after its title (under it, wrapped as the note, when wider than the
                           --   window's text), then its note, model.note()'s lines indented and wrapped
                           --   to its window's text width, 20 columns at least, the body's (not the context
                           --   line's) and the summary's inline markdown drawn (review/markdown.lua, while
                           --   review.walkthrough.markdown is on; it failing: plain, logged once, #575)
                           --   (DuetWalkthroughNote; again on
                           --   WinResized, a turn later, and an OptionSet of 'number', 'relativenumber',
                           --   'numberwidth', 'foldcolumn', 'signcolumn' or 'statuscolumn' (that one again once
                           --   drawn: its width), only while there is something to
                           --   wrap, #545), before the next step's title; above the title of a group's first
                           --   step on code, its heading (model.heading(): `Group i/n: <title>` with the
                           --   group's attention and reason, DuetWalkthroughGroup, always; the summary under it,
                           --   wrapped as the note, DuetWalkthroughSummary, while that step is current, #546); in a
                           --   namespace of each walkthrough's own), padded
                           --   in the other window with a Pad of its own (review/pad.lua), after a note there
                           --   (view:fit()), and for the markers at the top of a window, where no pad is (above
                           --   its first line, and among or right below the lines the other window has only
                           --   filler lines for above its own first line), blank lines
                           --   of its own above the other window's first line (draw_top(), with the pad), both
                           --   windows scrolled alike above their first lines in line while they show them
                           --   (sync_top() on WinScrolled: diff mode syncs 'topfill' to the filler lines only;
                           --   it follows the window a mouse wheel scrolled, else the current one,
                           --   and never undoes a scroll of the user's; nothing while a first line in line is
                           --   past its buffer's end, an edit since, and never an error: caught, logged once);
                           --   only that pad drawn again on `relined` (an edit, a 'diffopt',
                           --   a 'fillchars'), the markers too once their marks no longer match the steps'
                           --   lines (stale(): an edit put steps on one line, or apart)
  review/markdown.lua      -- inline markdown of a short text drawn as virtual lines (render: rows of runs, each with
                           --   its DuetMarkdown* group or none, wrapped as buf.wrap on the text shown; Neovim's
                           --   markdown_inline parser and its highlights query decide spans and hidden markers; a
                           --   list item's bullet as written, a hanging indent; a fenced block not parsed, its
                           --   lines as written (spaces kept, tab stops of 4), cut into rows only when wider; nil and
                           --   why without the parser) (pure); to_lines (rows → buffer lines and spans, pure);
                           --   lines_of (a description's lines), render_logged (a failure logged once); define_highlights (the DuetMarkdown* groups);
                           --   draw_parts (a description's parts: markdown or as written, a part's `hl` its group,
                           --   its `hl_lines` drawn in their group in place, not parsed: render()'s hl_lines);
                           --   fence_open (a line that opens a fenced block: char, length, info string, indent) and
                           --   fence_closes, which render() and duet.diagrams share (pure)
  review/walkthrough/model.lua -- a walkthrough's model: parse (shape, every problem named by its step), check
                           --   (against the diff's line counts; context steps: missing (and why), outside the repo
                           --   or in .git, old side), uncovered (the hunks and files no step covers) and
                           --   add_uncovered (the last group "Not covered by the walkthrough", the count), steps,
                           --   files, outline (+ entry kinds; a group's reviewed mark once all its steps are reviewed; a
                           --   step's entry has no `line`: on_select goes to the step's line as edits moved it),
                           --   group_steps, description (the overview's; a step's with no line, a text step or
                           --   one on a whole file; "" for a step on code), note (a step on code's, while
                           --   current: its attention and reason, the context line and the body's lines, not
                           --   wrapped, the blank ones at its end dropped; nil for the others), heading (a
                           --   group's above its first step on code: name, attention and reason, the summary's
                           --   lines while that step is current; nil for the others) (pure)
  review/walkthrough/prompt.lua -- the walkthrough protocol, one text (text, prompt(what): pure), for the MCP prompt
                           --   walkthrough and :Duet walkthrough (cmd: MCP agents only; complete), and the agent's
                           --   skill walkthrough (skill(): pure)
  review/review_pr.lua     -- the review-pr protocol (a PR, anyone's, as a walkthrough ordered by risk, concerns
                           --   verified first, a draft review posted once approved), one text (text, prompt(what),
                           --   skill(): pure), for the MCP prompt review-pr, :Duet review-pr (cmd: MCP agents only;
                           --   complete) and the agent's skill review-pr
  status.lua               -- agent status (#446): each session's status (lifecycle, else the agent's last report
                           --   through the hook `status`, read by the adapter's read_status), a done seen (shown in
                           --   the current tab while Neovim has focus: FocusLost, FocusGained) turned idle, a
                           --   notification for a done not seen or a needs you not shown, turns
                           --   (a busy or a send starts one, a done or idle ends it; a send makes an agent that
                           --   reports done but not busy busy), the conversation id of a payload
                           --   (session.conversation_id), on(changed|turn_started|
                           --   turn_ended) and `User DuetStatus`; lifecycle (the terminal's first ready read, exit
                           --   and release: changed, an exit ends a turn); text() for a statusline; check_ready (a
                           --   status that disagrees with a send's screen read: logged, debug); the screen
                           --   check (#479: busy or needs you that the screen no longer shows → idle)
  diagrams.lua             -- Mermaid diagrams as text (#578): fences (the closed ```mermaid blocks of a text: source
                           --   with the fence's indent dropped, first and last line of the text as given;
                           --   markdown.lua's fence functions) (pure); resolve (diagrams.cmd, read at each render,
                           --   else the first of mmdflux and mermaid-ascii on PATH); render (async vim.system: the
                           --   source on stdin, NO_COLOR=1; at diagrams.timeout_ms (a util.poll, not vim.system's
                           --   timeout) SIGKILL and a failure, the run's later exit ignored; its stdout as lines
                           --   without escape sequences, UTF-8 repaired; cached by command and source, failures
                           --   not; nil and why, logged (off and none found at info, the rest at warn), never notified;
                           --   the callback always on a later turn); health (the `diagrams` section, runs nothing)
  title.lua                -- terminal title (#535, title.enabled): 'title' and 'titlestring' as `<icon> <task>` of
                           --   the most urgent session (pick: needs you > done > exited > busy > idle > running >
                           --   starting, then the last status change), the task its b:term_title without the
                           --   spinner (strip; is_default: `term://…`, Neovim's own) else `<agent> · <folder>`, cut
                           --   with `…` (text, pure); the user's values put back once no session is left (an
                           --   OptionSet meanwhile kept); status `changed`, TermOpen and a 1 s util.poll while it
                           --   holds them; duet.setup() loads it only while the option is on, or was on
  plan.lua                 -- plan review: the hook plan_review's handler (the payload, read by the session's
                           --   adapter's read_plan → a document review on duet.review.waiting → deny with the
                           --   annotations, no decision, or allow with plan.approve, worded by its plan_decision);
                           --   result, deny, approved, plan_text
  history.lua              -- review history: each review handed over saved as a revdiff markdown file (front
                           --   matter: scope, agent, outcome, `kind: plan` or `kind: walkthrough` (the session's
                           --   `kind`; none: a review, or a walkthrough when `purpose: review`), and `purpose:
                           --   review` for a walkthrough with that purpose, which resend words as that
                           --   walkthrough's prompt) under stdpath("state")/duet/history/<repo>/ (the root
                           --   resolved), pruned by mtime (history.keep_days); list (newest mtime first, `time`),
                           --   read, parse (pure: front matter and text; :Duet review --annotations reads a history
                           --   file with it); :Duet history: one picker of the documents duet.show lists and the
                           --   project's reviews, newest first, labelled by kind (a review's file shown unlisted);
                           --   :Duet history {title} (a document), :Duet history resend (reviews only)
bridge/                    -- the bridge processes, run with `nvim -l`
  protocol.lua             -- MCP JSON-RPC over stdio: messages → tool/prompt providers (pure); duet/utf8.lua by dofile
                           --   from <plugin>/lua, else package.path
  rpc.lua                  -- RPC client of the parent via $NVIM: broker calls, all return values; closed check
  boot.lua                 -- a bridge process's start and end: package.path (<plugin>/lua with duet's modules, else $DUET_LUA_DIR), log tag, $DUET_SESSION, connect,
                           --   failure policy (exit 1, or fail open: exit 0, no output), main loop, flush, cquit
  call.lua                 -- one broker request in flight: submit, poll with backoff, cancel, withdraw, transport errors
  mcp.lua                  -- MCP entry point, run with `nvim -l`: stdio framing and the MCP glue over boot and call
  hook.lua                 -- hook entry point, run with `nvim -l` and the hook's name: payload (its second argument,
                           --   else stdin) → broker
                           --   hook → its stdout and exit code; fails open
doc/duet.txt
scripts/selene_std.lua     -- writes selene's Neovim std (nvim.yml) from the pinned Neovim: `mise run std`
scripts/release.sh         -- the release workflow's checks (POSIX sh): classify a tag, on main, CI succeeded (waits)
scripts/site.lua           -- builds the documentation site from doc/duet.txt and README.md (`mise run site`, into
                           --   .site/): reads the manual, the README and $VIMRUNTIME/doc/tags, writes the pages; the
                           --   link check's errors and the README's: exit 1
scripts/site/              -- the site generator's modules (pure) and assets, loaded with dofile()
  vimdoc.lua               -- the manual parsed (vimdoc tree-sitter) into sections, blocks and inline runs; the
                           --   parser's problems (a code span wrapped onto the next line: unclosed)
  tags.lua                 -- the tag index (page, anchor id: neovim.io's encoding), links resolved (duet's anchors,
                           --   else neovim.io), the link check (no target, duplicate tag or anchor)
  html.lua                 -- the pages: index (the landing page), one per section (sidebar, previous/next),
                           --   relative links
  readme.lua               -- the README parsed (markdown and markdown_inline tree-sitter) into the landing page's
                           --   content as HTML: title, tagline (a bold paragraph), hero clip (the first `<img>`),
                           --   caption (a `<sub>` paragraph), intro, the `##`/`###` sections (a `<details>`'s
                           --   `<img>`: the clip); `<!-- landing: skip -->` … `<!-- landing: end -->` left out;
                           --   anything else it cannot render, an error naming the README line
  landing.lua              -- the landing page: the README's content in its frame (buttons, the hero, a feature
                           --   per `###` beside its clip, the `##` sections, Read on, footer); link (a README link:
                           --   a site page made relative, checked against the build's pages and anchors; a repo
                           --   file on GitHub)
  search.lua               -- the search index (sections, headings, tags) as search-index.js; find: search.js's
                           --   ranking in Lua, for the tests (keep the two alike)
  style.css  search.js     -- the stylesheet (light and dark) and the search box (no other JS)
demo/                      -- the README's clips (replay and record them: CONTRIBUTING.md): VHS tapes
                           --   (<clip>.tape), the editor's config (init.lua), the scenes (project.sh: duet.nvim before
                           --   a PR, its change uncommitted; the plan clip's: before an issue, Claude Code's
                           --   plansDirectory in it; the review-pr clip's: at a PR's base, a local origin with its
                           --   head, the fake gh first on the PATH of Claude's commands through a SessionStart hook),
                           --   the pins (deps.sh: plugins, font, Claude Code's version, mmdflux: the walkthrough's
                           --   diagrams)
  render.sh                -- mise run demo [<clip>] (replay; demo:ci: every clip with a fixture, vhs and ttyd
                           --   pinned, the Site workflow's) and demo:record <clip>: the pinned Claude
                           --   Code, a seeded Claude home, the mock, vhs; a failed take stops, naming the clip
                           --   (and the request; on GitHub Actions an error annotation too)
  mock.lua                 -- the mock of the Messages API (`nvim -l`, vim.uv TCP): replay a fixture
                           --   (demo/fixtures/<clip>/), or record one through the real API (curl)
  mock/http.lua            -- its HTTP/1.1: request parser, responses (pure)
  mock/fixture.lua         -- fixtures: parse, load, encode; request signatures; the replay's order per kind
                           --   and its errors; SSE events; a request's plan file and a reply retargeted to the
                           --   take's (plan mode names it at random; a block's cut deltas joined) (pure but for
                           --   reading files)
  gh.lua                   -- the fake gh of a take (`nvim -l`): record runs the real gh for a read and saves
                           --   its output (demo/fixtures/<clip>/gh.json), replay prints it again; anything else
                           --   (a write) refused, failing the take; check: every recorded call replayed
  gh/calls.lua             -- the reads it lets through (check), a call's lookup, gh.json parse/encode (pure)
tests/                     -- unit and integration tests; tests/run.sh runs a suite (tests/runner.lua: files,
                           --   times); terminal_helpers.lua, links_helpers.lua, review_ui_helpers.lua: per-area
                           --   child set-up
  captures/                -- agent screens, one per file (load.lua, capture.lua)
  e2e/                     -- acceptance tests, helpers.lua, fixtures/fake_agent.lua
  e2e/test_journeys.lua    -- cross-feature journeys, one case each, against the Claude-like fake
  e2e/coverage.lua         -- coverage map: each user-facing name and its case (test_coverage.lua checks it)
  linecov.lua              -- line coverage (luacov) with DUET_COVERAGE=1: start() per process, the stats merge,
                           --   the report (coverage.sh runs both suites with it)
```

## Core contracts

These are the main interfaces. Change them only deliberately, and update #1 and this file when you do.

**Agent adapter** (`lua/duet/agents/*.lua`):

```lua
---@class duet.Agent
---@field name string
---@field cmd string[]                                              -- before any arguments duet adds
---@field args? string[]                                            -- extra arguments after cmd (agents.<name>.args)
---@field env? table<string,string>                                 -- extra environment (agents.<name>.env)
---@field version_args? string[]                                    -- cmd + these print its version: spec.version
---@field capabilities { mcp: boolean, plan_hook: boolean, system_prompt: boolean, skills?: boolean, status?: duet.StatusEvent[], screen_busy?: boolean }  -- duet.Capabilities
---@field hook_events? table<string, duet.HookEvent[]>             -- per duet hook, the agent events that run it
---@field launch fun(self, spec: duet.LaunchSpec): duet.LaunchPlan   -- pure: argv, env, files to write
---@field read_screen? fun(self, lines: string[]): duet.ScreenState  -- one call per read of the screen
---@field format_ref? fun(self, path: string, range?: integer[]): string  -- e.g. "@path (lines 10-20)"
---@field submit_text? fun(self, text: string): string                 -- text to paste before Enter submits it
---@field health? fun(self)                                            -- extra vim.health reports
---@field read_plan? fun(self, payload: any): duet.HookPlan|nil, string|nil  -- pure; required with plan_hook
---@field plan_decision? fun(self, decision?: "allow"|"deny", reason?: string, payload?: any): duet.broker.HookResult  -- pure; ditto
---@field read_status? fun(self, payload: any): duet.StatusEvent|nil, string|nil  -- pure; required with capabilities.status
---@field hook_off? fun(self, name: string): string|false|nil          -- pure: why this instance can't run duet hook `name`
---@field read_conversation? fun(self, payload: any): string|nil      -- pure: the conversation id in a `status` payload

---@alias duet.StatusEvent "busy"|"done"|"needs_you"|"idle"

---@class duet.HookEvent              -- an agent event that runs a duet hook (hook_events[name])
---@field event string                  -- e.g. Claude's "PreToolUse"
---@field matcher? string               -- e.g. "ExitPlanMode"

---@class duet.HookPlan                -- returned by read_plan: the plan in the hook `plan_review`'s payload
---@field text? string
---@field path? string                  -- a file that holds it (absolute, or relative to the session's root)

---@class duet.ScreenState             -- returned by read_screen
---@field ready boolean                 -- the TUI accepts input (its prompt, not a dialog)
---@field input? string                 -- input box as shown; send waits for it to change. nil: can't read it
---@field reason? string                -- why not ready: logged, and in the error, when a wait times out
---@field busy? boolean                 -- the agent shows it works (true), shows it does not (false); nil: can't
                                        --   tell. Read with capabilities.screen_busy only

---@class duet.LaunchSpec              -- built by the core
---@field cwd string
---@field session_id string
---@field run_dir string                -- stdpath("run")/duet/<session-id>; all plan files live here
---@field mcp? { name: string, command: string[], env: table<string,string> }
---@field hooks? { name: string, event: string, matcher?: string, command: string[], timeout_s?: integer, async?: boolean }[]  -- duet.HookSpec[]
---@field system_prompt? string
---@field skills? { name: string, description: string, content: string }[]  -- duet.LaunchSkill[]
---@field tool_timeout_ms? integer
---@field version? string               -- what cmd + version_args printed, trimmed (launch.agent_version())

---@class duet.LaunchPlan              -- returned by the adapter
---@field argv string[]
---@field env? table<string,string|vim.NIL>   -- over the editor's env; vim.NIL unsets one. missing: none
---@field files? { path: string, content: string }[]   -- duet.LaunchFile[], written by duet.launch (0600) before spawn
```

These blocks restate the annotations in `lua/duet/agents/init.lua`, field by field; change both together.
`register` rejects an adapter with `is_ready` or `read_input` (removed: `read_screen` replaced them), with an error
that names `read_screen`, one with a malformed `hook_events`, and one with `capabilities.plan_hook` but without
`read_plan`, `plan_decision` and a non-empty `hook_events.plan_review`, and one whose `capabilities.status` is not a
non-empty list of status events (`duet.StatusEvent`) or that lacks `read_status` and a non-empty `hook_events.status`,
and one whose `hook_off` or `read_conversation` is not a function, and one whose `capabilities.screen_busy` is not a
boolean or is true without `read_screen` (`agents.reads_busy(agent)`: both). `agents.hook_off(agent, name)` (nil for an adapter
without it, for nil or false, and for a throw or a value that is not a string, logged) leaves a hook out of
`launch.spec()` (the Codex adapter: `status` when the user's `cmd` or `args` set `notify`; the Claude adapter:
`plan_review` and `status` when they pass `--settings`), and `agents.read_conversation(agent, payload)` gives only a
non-empty string. The core
calls those through `agents.read_plan(agent, payload)` (`nil, "plan: …"` for an adapter without it, one that throws or
gives neither a non-blank `text` nor a non-empty `path`) and `agents.plan_decision(agent, decision?, reason?,
payload?)` (`payload`: the hook's, which the Claude adapter's allow echoes as `updatedInput`, since Claude Code shows
its own dialog for ExitPlanMode after an allow without it; an adapter that throws or gives no hook result:
`{ exit_code = 0 }`, logged), so the hook's payload and answer stay in the adapter's format and `plan.lua` knows
neither.

The core branches on `capabilities`, never on `agent.name`. `if agent == "claude"` must not appear outside
`agents/claude.lua`. `agents.get(name)` returns a fresh instance with the user's `config.agents[name]` overrides
(`cmd`, `args`, `env`) already applied, so adapters read `self.cmd`, `self.args` and `self.env` rather than their
defaults. `launch` must stay pure: what it needs from the CLI comes in the spec, such as `spec.version`
(`launch.agent_version(agent, root)`, for an adapter with `version_args`; the Claude adapter names the hook event StopFailure
only from 2.1.78 on, `has_stop_failure`, and PostToolUseFailure only from 2.1.119 on, `has_post_tool_use_failure`, as a Claude Code before 2.1.101 ignores a settings file with an event it does
not know). `duet.launch` builds the spec (`mcp`, `hooks`, `system_prompt`, `skills` and
`tool_timeout_ms` only when `capabilities` allow them; `hooks`: each duet hook the session offers (`duet.HookOffer`
`{ name, command, timeout_s?, async? }`) whose capability the agent has (`HOOK_GATES` in `launch.lua`, `plan_review`:
`plan_hook`; a hook without a gate is left out), once per event of the adapter's `hook_events[name]` (none: no
entry), so agent event names stay in the adapter), checks the plan, writes `files` (0600, in a run dir with mode
0700) and adds `$NVIM`, `$DUET_SESSION`, `$DUET_LUA_DIR` (`launch.lua_dir()`, the directory that holds
`duet/launch.lua`) and, unless the plan sets it, `$DUET_LOG_LEVEL` (the MCP bridge's level,
below) to `env` (the agent's hooks inherit them: `launch.hook_command(name)`
gives an adapter `{ vim.v.progpath, "-l", <bridge_dir>/hook.lua, name }`); the terminal only spawns the prepared plan. `jobstart()` passes `vim.NIL` on as
"v:null", so a plan that unsets a variable the editor has is spawned with `clear_env` and the environment the job
would inherit (`launch.job_env(env, vim.fn.environ())`: without `TERM`, `NVIM`, `COLUMNS` and the others Neovim sets
or drops for a terminal job, and `COLORTERM=truecolor` with `'termguicolors'`). The Claude adapter unsets the variables an outer Claude Code session sets
(`CLAUDECODE`, `CLAUDE_PID`, …: its `SESSION_ENV`) unless the user sets them in `agents.claude.env`. What a session
offers comes from `launch.options(agent, id, cwd)`: `mcp = { name = "duet", command = { vim.v.progpath, "-l", <bridge_dir>/mcp.lua },
env = { NVIM, DUET_SESSION, DUET_LOG_LEVEL, DUET_LUA_DIR } }` (the level from `agent.env`, else `log.level_name()`;
`launch.bridge_dir()`: `<root>/bridge` when it has `mcp.lua`, `<root>` the parent of `lua_dir()`, made absolute when
`launch.lua` loads (a git install), else the `bridge/` of the first 'runtimepath' entry that is duet's (`bridge/mcp.lua`,
`bridge/hook.lua`, `bridge/boot.lua` and `plugin/duet.lua`; a LuaRocks
install: modules in `share/lua/5.1`, bridge/ in the rock's dir, which rocks.nvim links into `site/pack/luarocks/opt`
and `:packadd`s), else nil: then `options()` logs and notifies once and offers no `mcp`, `hooks` or `skills`, and of
the system prompt only the option's string), `hooks = { { name = "plan_review", command = launch.hook_command("plan_review"), timeout_s = plan.timeout } }`
while `plan.enabled`, `tool_timeout_ms` (config) and, only for an agent with `capabilities.system_prompt`, `system_prompt` (the config's string, none for
`false` or `""`, else the parts registered with `launch.register_system_prompt(name, text)`, the built-in one at the
bottom of `launch.lua`; a feature adds its part there and describes only tools that exist) and, only for an agent
with `capabilities.skills` and `capabilities.mcp` while the `skills` option is on, `skills` (the skills registered with
`launch.register_skill(name, { description, content })`, a name of words of `a-z` and `0-9` joined by `-`; the built-in ones,
`walkthrough` and `review-pr`, whose bodies are `review/walkthrough/prompt.lua`'s and `review/review_pr.lua`'s
`skill()`, at the bottom of `launch.lua`). The Claude
adapter writes them as a plugin `duet` in the run dir (`plugin/.claude-plugin/plugin.json`,
`plugin/skills/<name>/SKILL.md`, `agents.skill_md()`) passed with `--plugin-dir`, so Claude Code shows `/duet:<name>`;
the Copilot adapter the same with `plugin/plugin.json`, which Copilot shows as `/duet:<name>` too. The session keeps the
plan's `argv` and file paths for `:Duet info`, which shows them through `launch.redact()`.

**Agent status** (`lua/duet/status.lua`, #446): `status.get(session)` is `"exited"` once the session no longer runs,
else the agent's last report, else the lifecycle state (`"starting"`, `"running"`). An adapter with
`capabilities.status` (the events it reports) gets the hook `status` in the spec (`launch.options()` offers it always,
async, 30 s; `HOOK_GATES.status`), and `read_status` maps its payload to an event; `agents.read_status(agent,
payload)` wraps it (`nil, "status: …"` for none, a throw or an event the adapter does not list) and
`agents.reports(agent, event)` reads the capability. The Claude adapter's events (`hook_events.status`):
UserPromptSubmit, PostToolUse and PostToolUseFailure (busy; the last two, after every tool, clear the needs you of a
granted permission, as no event comes with the user's answer), Stop and StopFailure (done), Notification (needs you,
or idle for `idle_prompt`) and SessionStart (idle). The hook's handler (`builtin.lua` → `status.hook`) ignores an
unknown or ended session and always returns `{ exit_code = 0 }`; it sets `session.conversation_id` from
`agents.read_conversation()` (the last payload that has one; `:Duet info` shows it). `status.report(session, event,
{ at? })` (the hook gives `req.started`) drops a report whose `at` is before the last applied one's (async hooks, each
its own process, may arrive out of order), and keeps the state per
session (a weak table, never on the session), starts a turn on busy and ends it on done or idle, makes a done idle
when the terminal is shown in the current tab while Neovim has focus (#534: one flag per editor, false from a FocusLost
until a FocusGained, true at start, so a terminal that reports no focus is focused; tracked once `duet.status` has
loaded, which `duet.terminal` does when a session starts), and on a later BufWinEnter, TabEnter, WinEnter or
FocusGained when both hold; a done not seen notifies, a needs you only while not shown; keeps an unseen done
through an idle report, and on a change (from the status the last `changed` gave) runs
the `changed` listeners (`status.on(event, fn)`: `changed`, `turn_started`, `turn_ended`; data `{ session_id, agent,
root, status, source? }`) and `User DuetStatus`, and notifies a done (once) or each needs you not shown. A send calls
`status.sent(session)` on the turn after Enter is written (for an agent whose hook `status` is wired, `session.hooks`,
and that reports done but not busy (Codex): busy, and a turn unless it is in one, ended by its done; else
a turn, `source = "send"`, unless one runs that the agent's reports end;
for an agent that cannot report done or has reported nothing yet, every send ends the previous send's turn and starts
one; a busy in a turn starts none; a local command that runs no hook leaves the turn open: a known limit). Each spawn
starts a poll of the first ready read (`running` without a send; it stops once any read has seen the agent ready, skips
a loop turn whose screen was read already (`session.read_at`), and starts again after a timeout while the agent runs).
The terminal calls `status.lifecycle(session)` (under pcall; the first ready read's on a later turn) on the first
ready read, the exit and the release: `changed` when the status changed, `turn_ended` for a turn the exit ended. A send
also calls `status.check_ready(session, state)` at its ready read, which only logs a disagreement:
readiness stays the screen's. **The screen check** (#479: an interrupt runs no hook): while the status is busy or
needs you and `agents.reads_busy(agent)` (`capabilities.screen_busy`: the adapter's `read_screen` gives `busy`),
a `util.poll` (`state.check`, first read one interval after the start; after a needs you report on the next loop
turn, `first_ms = 0`, a running check started again) reads `session:read_once()` every `status.screen_check_ms`
(config, default 2000, read when a check starts). Two ready reads in a row with `busy == false` (nil: can't tell, not
quiet) turn the status idle and end the turn (`turn_ended`), with no notification; `state.stale_at` (the first of
the two reads' time, `state.quiet_at`) then drops a busy or needs you whose hook started before it, while a late done
or idle applies by `state.at` as usual (a late Stop still notifies). A needs you counts them only when the first
read after it saw the screen not ready (its dialog, `state.dialog`); one whose first read saw it ready is left alone
(the check stops). A busy or needs you report resets the count. A read that fails or a check that throws (caught in
the check: the poll never sees it) while the agent runs is logged (debug) and the check goes on. The check stops (no read) as soon as the status is anything else, on a
report, the exit or the release (`status.lifecycle`), starts again when the poll ends on a status a listener
reported meanwhile, and only ever moves a status to idle. `require("duet").status(opts?)` gives the current session's `status.text()` of
`status.current()` (`""` without one; it loads nothing before `duet.terminal` has loaded, and keeps the cwd's root
until a DirChanged).

**Session readiness** (`lua/duet/terminal.lua`, `terminal/screen.lua`): `session:read()` takes one snapshot of the
screen (the pty height read once; the screen's rows when the height is known, never the scrollback above them, else
the last 50 lines down to the last non-blank one) and makes one adapter call, through `agents.read_screen()` (an
adapter without `read_screen` is ready and its screen is not read). `ended()` says why the agent no longer runs in its terminal (nil while it does), without reading
the screen. `is_ready()` and `input()` are one read each; `read_once()` reuses a read of the same loop turn
(`read_at`, `read_state`, and the terminal's changedtick `read_tick`: output since reads again; dropped by `write()`); `when_ready(ms, cb, opts?)` polls `read_once()`, gives `cb` the
ready state, and on a timeout the last `reason` (also in the error and logged, debug); no session field keeps it; `poll(ms, check, cb, opts?)` checks every 50 ms, from
the first interval on with `{ later = true }`, on `util.poll`. Both return the poll's handle (`cancel()`,
`pending()`, `fail(err)`); releasing a session ends its pending polls at once (timers closed, `cb` gets why on the next
turn) unless the caller cancelled them. Other timed checks use `util.poll` rather than a timer of their own, except in the bridge processes
(`bridge/*`), which do not load `duet.util` and use luv timers and `vim.defer_fn`. Read the screen at most once per event-loop turn: `send/delivery.lua`
takes readiness and the box from the same read and reuses the read a poll ended on, and `send.lua` starts the
next item on a new turn. `session:read_once()` gives the state a read in this loop turn gave (`session.read_state`, kept with `read_at` and `read_tick`),
else reads: the status's screen check, `when_ready()` and the delivery's reads use it. `session:repainting()` is true from a `TabClosed` that took the tabline away (marked in that turn) until the agent has
redrawn (`terminal/repaint.lua`); the delivery's ready step waits for it, at most `grace_ms`, before its first read.

**Session lifecycle** (`lua/duet/terminal.lua`, `terminal/lifecycle.lua`): `session:state()` is the one reader of the
lifecycle fields (`job`, `exit_code`, `exit_seen`, `released`, `stopped`, `seen_ready`) and gives `"starting"`,
`"running"`, `"exited"` (not seen since), `"exited_seen"` or `"released"`, with the exit code and how it got there;
`session:is_running()` is `starting` or `running`. Other code asks these, and writes to the agent with
`session:write(data)` (fails with `ended()`'s wording once the agent no longer runs), never `nvim_chan_send` on
`session.job`. `session:hide_restorable(win)` hides a window and gives a function that shows it again (a float the
session is also shown beside comes back with its own config, else through `show()`), so no module outside
`duet.terminal` reads or sets a terminal window's config or calls the layout module. `lifecycle.decide(request, state, visible)` (pure) says what `open`, `toggle`, `ensure` and `send` do in each
state; `terminal.open`/`toggle`/`ensure` carry it out. A restart releases the old session in the same step that
registers the new one, so a lookup by agent and project never finds both. Every wipe of a terminal polls libuv
twice first (fast events only, no wait), so the writes the agent takes in complete: wiped with a write pending, the
terminal makes Neovim spin forever inside a nested event loop such as `vim.wait()` (#195). A write to an agent that
does not read stays pending (see `terminal/windows.lua`'s `settle_writes()`). The agent's process until it has run
exec is not lifecycle state: the session has no field for it, only its `exec_guard` (`terminal/exec_guard.lua`),
which the session tells of the start, a show (BufWinEnter), a window leaving (BufWinLeave: `settle()`), a stop, a
restart's hand-over and the release; tests read `exec_guard:pending()` and `exec_guard:float()`.

**Broker** (`lua/duet/broker.lua`): `register_tool{name, title?, description?, input_schema?, timeout_ms?,
on_timeout?, handler(args, req)}` and `register_prompt{name, title?, description?, arguments?, handler(args)}` keep a copy of the
spec; names follow MCP's tool-name rule (1 to 128 of `A-Za-z0-9_.-`) for tools and prompts alike. `list_tools()` and
`list_prompts(session_id?)` give the shapes `bridge/protocol.lua`'s providers list (`list_prompts` leaves out a prompt
named like a skill the session's agent was given, `session.skills`: the bridge passes `$DUET_SESSION`), and `get_prompt(name, args)` runs a prompt at
once. `submit` and `get_prompt` fail with `nil, err, kind`: kind `"unknown"` (no such tool or prompt),
`"invalid_params"` (a required prompt argument missing, or one that is not a string; the handler does not run), the
kind a prompt handler returned as its third value, or nil, so the bridge can pick the JSON-RPC error. Both take
`vim.NIL` (JSON null) arguments as none (a prompt argument that is `vim.NIL` too); a cancel reason is a string or
`vim.NIL`. A tool handler runs on the main loop, on the turn after `submit`; it returns the text, `nil, err`, or nothing
and settles later with `req:resolve(text)`, `req:reject(err)` or, from the editor's side, `req:cancel(reason?)` (a
throw is an error `"<tool>: <msg>"`; an error table gives its `message`, else `"<tool>: failed"`), and reacts to
`req:on_cancel(fn)`, which runs on the turn after the cancel, never inside it. `req:connected()` is pending with its channel open
(or none); it finds a closed channel at once and cancels that channel's requests ("bridge gone"), before the watch
(below) would. `resolve()` with a non-string fails the
request, then raises. A second resolve, reject or cancel is ignored with a log warning. The bridge calls
`submit(session_id, tool, args, { chan, started? })` (an integer id at once; `started`, the hook bridge's start as
an hrtime, kept as `req.started`), `poll(id)` (`{ state, result? }`: `pending`,
`done`, `error`, `cancelled` with the reason; a settled result is given once, then the request is dropped) and
`cancel(id, reason?)` (the bridge withdraws it: dropped at once, `on_cancel` runs). `timeout_ms` (a `util.poll` from `submit`, before the handler runs; an
integer, or a function of the call's arguments that gives one or nil, called at `submit`: one that throws or gives
another value fails the call before the handler runs) ends a request still pending, kept until polled, as
`on_timeout` says: `"fail"` (default) makes it an error `"<tool>: timed out after N ms"`, `"cancel"` cancels it with
the reason `"timeout"` (a tool that carries on without the agent, as `request_review` does); `on_cancel("timeout")`
runs either way. The built-in specs live in `broker/builtin.lua` (specs only; it registers nothing), which the broker requires and registers
the first time any registry function runs, so a user's registration of the same name, earlier or later, replaces
the built-in one. **Hooks** share the request lifecycle in a namespace of their own:
`register_hook{name, title?, description?, timeout_ms?, on_timeout?, handler(payload, req)}` (the tool rules for the
name, timeout and copy) and `unregister_hook(name)`; the hook bridge submits `"hook:<name>"` (an unknown one: `"broker:
unknown hook: <name>"`, kind `"unknown"`), `list_tools()` does not list hooks, and `req.tool` is the submitted key,
`req.kind` `"tool"` or `"hook"`. The kind checks the result: a tool's is a string, a hook's a table `{ stdout?: string,
exit_code: integer 0..255 }` (`stdout = vim.NIL` is none; copied, other fields dropped; `poll` gives it as the result); a handler that returns
another value fails the request (`"<key>: the handler returned …"`), and `resolve()` with one fails it, then raises.
`builtin.lua`'s `hooks` are registered with the tools. `chan` is the
bridge's RPC channel, a positive integer (Lua in the editor cannot see which channel called it, so the bridge
learns its own when it connects: see Bridge): while requests have one, a watch on `util.poll` checks the channels every second and
`cancel_channel(chan, "bridge gone")` the closed ones; a check that fails is logged and the watch goes on. A request
without `chan` stays until polled or cancelled, so a bridge always passes it. Handlers must never wait synchronously
for the user.

**MCP protocol** (`bridge/protocol.lua`, pure): `Server.new{ name, version, instructions?, tools?, prompts? }`;
`server:handle_line(line, send)` decodes one line and gives `send` each response as an encoded line, and
`server:handle(msg, respond)` takes a decoded message and returns its response, except for a `tools/call`, which
answers through `respond`, now or later. A tool provider has `list()`, `call(name, args, ctx, done)` and optional
`cancel(id, reason)`; `done(text)` or `done({ text, is_error })`, `done(nil, "message")` (an `isError` result) or `done(nil, rpc_error(code, msg))`
(a JSON-RPC error, e.g. an unknown tool). A prompt provider has `list()` and `get(name, args)`. A cancelled call gets
no response. `encode(msg)` writes every line as valid UTF-8: `duet.utf8`'s `repair(s)` turns each invalid sequence in a
string (keys included) into U+FFFD, since `vim.json.encode` passes invalid bytes through. protocol.lua loads
`lua/duet/utf8.lua` with `dofile()` from its own path (else the `duet/utf8.lua` on `package.path`, a LuaRocks install,
where `boot.lua` put `$DUET_LUA_DIR` first), so it registers no module.

**JSON files** (`lua/duet/utf8.lua`): every JSON text duet writes is valid UTF-8. A writer repairs text that may be
lossy (`utf8.encode`: comments, protocol messages) and refuses a value that must stay byte-exact, such as a path
(`utf8.find_invalid`), with an error that names it: the review store refuses an annotation on a file whose name is not
UTF-8; the Claude adapter's `launch` throws (`error(msg, 0)`) for an MCP config or settings value that is not, which
`duet.launch.prepare` reports as `launch: adapter error: …`.

**Bridge** (`bridge/rpc.lua`, `bridge/boot.lua`, `bridge/call.lua`, `bridge/mcp.lua`): `rpc.connect(address?, { timeout_ms?, connect_timeout_ms? })`
(default `$NVIM`, 5000 ms per call, 4 times that to connect)
gives a client or `nil, err`; `client:call(fn, ...)` runs `require("duet.broker")[fn](...)` in the parent with
`nvim_exec_lua` and returns every value, nils in place (`{ n, ... }`), or `nil, "rpc: <fn>: <err>", kind` (`gone`,
`timeout`, `closed`, `error`); call it on the main loop, never in a luv callback. Every exchange has the deadline
`timeout_ms`, because `vim.rpcrequest` cannot be bounded: a call is an `rpcnotify` that the parent answers with an
`rpcnotify` back (connect learns its channel id the same way, through `nvim_set_client_info`), waited for with
`vim.wait()`; the parent skips a call past its deadline (an hrtime: bridge and editor on one machine), does not answer
one that ends past it (and cancels a `submit`'s request), and a late answer is dropped (a `submit`'s withdraws its
request). After a timeout the client pings the editor; until it answers (`client:responding()`, which pings again
when no ping is out), a call waits 200 ms for that, then fails at once, so calls queued behind a timeout do not each wait out a deadline. That wait runs the main loop,
so work that must keep its order or not nest goes through `client:when_idle(fn)`; `client:notify(fn, ...)` does
not wait. `client.remote_chan` is the channel id the parent sees (for `submit`'s `chan`); `client:closed()` and
`client:on_close(fn, ms?)` (a 200 ms check) tell the parent is gone; after `client:close()`, calls fail with `"rpc: <fn>: the client is closed"` and `on_close` never runs.

Every bridge process starts with `boot.start{ fail_open? }` (`dofile(<root>/bridge/boot.lua)`, which puts
`<root>/lua` when it holds `duet/launch.lua` (a git install: modules that match the bridge, whatever
`$DUET_LUA_DIR` an agent's shell inherited), else `$DUET_LUA_DIR`, the directory of duet's modules the editor gives
it (a LuaRocks install), first on `package.path`; `boot.lua_dir`; protocol.lua's order for `duet/utf8.lua` too): it tags the log `bridge:<pid>`, needs `DUET_SESSION` (the session id calls submit
with) and connects to `$NVIM` with the deadline `$DUET_RPC_TIMEOUT_MS` (default 5000), and gives a process
(`client`, `session_id`, `started`). A failure at start, or `process:fail(msg)`, follows the failure policy: strict
(the MCP bridge) writes `duet bridge: <msg>` to stderr and exits 1 (a connect that times out too); `fail_open` (a
hook) logs it and exits 0 with no output. `process:run{ on_end?, flush? }` is the main loop, `vim.wait()` in rounds of
`0x7fffffff` ms (`math.huge` does not fit every build's int), until `process:shutdown(code, why)` (the first wins;
`process:finished()`); then `on_end`, the `flush` pipe shut down (1 s at most), the client closed, and the exit with
`cquit <code>`, not `os.exit()`, so Neovim removes the server socket `nvim -l` listens on. From duet's modules a bridge
requires only `duet.log` and (the MCP bridge) `duet.version`, whose `get(<bridge dir>)` is `serverInfo.version`
(the rock's version, else `"dev"`); `duet.log` loads `duet.config` for the level when `$DUET_LOG_LEVEL` is unset (no `setup()` runs
there, so that is the default level), and `duet.util` to create the log directory when it is missing
(`util.mkdir_private`, mode 0700). `call.submit(process, tool, args, { label?, on_settle })` submits a broker
request and polls it on its own (25 ms, doubling to 200 ms, each poll through `when_idle`) until it settles once with
`on_settle(result?, err?)` (`"cancelled: <reason>"` for a request the editor cancelled); it fails with `nil, err,
kind` (`"transport"`, or the broker's kind, `"unknown"` for no such tool). A poll that times out keeps its request,
and the call is polled again once `client:responding()` (no poll is sent before), so a blocked editor (a prompt, a
`:!` command) does not end a waiting call; a poll that fails otherwise withdraws the request (`notify("cancel")`).
`call:cancel(reason?)` withdraws it for the caller with `notify`, without a settle; `call:fail(err)` settles it at
once. `call.transport_error(client, err, kind)` words an RPC failure: `"duet: the editor is gone"` once it is,
`"duet: the editor is not responding"` for a timeout, else `"duet: <err>"`.

`mcp.lua` holds the stdio framing and the MCP glue: it reads stdin and writes stdout through luv pipes on fd 0/1
(stdout: protocol lines only), handles each line on the main loop in order through `when_idle`, and keeps a `Call`
per tool call by JSON-RPC id. A call whose submit (or a list, or a prompt) the editor does not answer in time gets
the `isError` result `"duet: the editor is not responding"`; an unknown tool is a JSON-RPC INVALID_PARAMS error, and
so is a name with the hook prefix `"hook:"`, refused before any submit (hooks run through `hook.lua` only). The
agent's cancel is `call:cancel`. stdin closed: exit 0 (the broker cancels its requests once the channel closes).
Parent gone: each call in flight gets the `isError` result `"duet: the editor is gone"`, then exit 1.

`hook.lua` (`nvim -l bridge/hook.lua <name> [<payload>]`, `launch.hook_command(name)`) takes the payload from its
second argument when it has one (Codex's `notify` appends it; stdin is not read then), else reads its stdin to EOF
with `io.stdin:read("*a")` (PUC Lua 5.1 too), before it boots (the payload: a JSON object, or empty for none; JSON null is
`vim.NIL`), boots with `fail_open`, submits `"hook:<name>"` through `call.submit` with `started` (its hrtime taken
first, before the read: the order the agent ran its hooks in, #477), and on the settle writes the
result's `stdout` with `io.stdout` (flushed) and exits with its `exit_code`. Everything else fails open (exit 0,
nothing on stdout or stderr, logged): no hook name, a payload that is not a JSON object, an unknown hook, an error, a
cancel or timeout of the request, a result that is not a hook's, the parent gone (`client:on_close`), and a throw of
the script itself (its body runs under `xpcall`, the settle's work under `pcall`; exit with `cquit 0`).

**Review source** (`duet.review.SourceLike`, the class in `review/ui.lua`; git's is `review/source.lua`'s
`Source`): what a review shows, given to the review session (`source`; a `document` is made one), which gives it to
its view; no public API takes one. `root` (the store key's, and the review's directory in messages), `scope()` (what is
reviewed: `store.key(root, scope)` names the annotation store, so a git source's scope stays byte-identical for saved
stores), `describe(cb)` (`{ label }`; git adds `commits`, which the view does not read), `files(cb)`
(`duet.review.File[]`, review order; the view and renderer read `path`, `status`, `added`, `removed` and the optional
`old_path`, `binary` and `context`: an unchanged file listed for a walkthrough's context step, from the git source's
`spec.context` or `set_context(paths)`, after the changes, not part of the scope; old side `{}`, no `real_path`),
`old_lines(file,
cb)`, `new_lines(file, cb)`, `labels()` (the old and new side's buffer labels) and `real_path(file)` (the file's own
path for an editable new side, or nil; git's: `review.worktree_buffer`, a worktree side, a regular file), and the
optional `context_files(paths, cb)` (#382: of the files the store has annotations on that `files()` does not list,
those the new side has as a file, as context files in the order given; the view asks it each time it lists the files,
adds them after the files (in the panel: no status nor counts, ` [context]` after the path), keeps the others as
gone and, when it fails, warns and lists none; a source without it lists none), and the optional `own_buffer()` (#624:
false when `real_path()` gives nil for every file, so the help (`?`) leaves out the keys of the file's own buffer;
git's: `review.worktree_buffer` and a worktree side; a document's: false; a source without it: true). Callbacks
run on the main loop, on a later turn. The view (`review/ui.lua`) and the review session call these only and read no
other field (no `mode`, refs, `filter` or side `kind`), so a document review is another source, not a branch
(`review/document.lua`'s: one file, the title, with no old lines).

**Renderer** (`lua/duet/review/render/*.lua`, the class in `review/ui.lua`; the review session's `renderer`
option, which it gives its view, the only way one is chosen): made by a factory from `{ win,
on_buffer, on_release }` (the window to take over; callbacks for each buffer shown, so the view maps its keys, and
for a real buffer that leaves); a factory may lay out its own windows from `win`. `open(file, old, new, ctx)`
(`ctx`: `old_label`, `new_label`, `real_path?`), `location_at(win, row) -> {side, line}` (from
`review/diff.lua`'s hunks, context in new-file numbering; no cursor move; nil for a window not its own and on a side
with no lines),
`cursor_location()` (location_at of the current window's cursor), optional `alone_side(file)` (`"+"`/`"-"`: the
side a file it shows alone is on, whose other side's annotations the view's `hidden()` reports; native's:
`alone()` with the option read now), optional `hunk_end(side, line)`
(`diff.hunk_end` over its hunks; without it the "hunk" keyword sets no range), optional `across(win, gap) ->
{win, gap}` (the other window's gap in line with gap `gap` of `win`, gap g below line g: `diff.across` over its hunks;
nil above the first line, where diff mode's 'topfill' sync would hide a pad; without it nothing is padded),
`goto(side, line)` (a Lua keyword:
`r["goto"](r, side, line)`), `windows()` (`{ old?, new? }`: the document renderer, `render/document.lua`, has no
`old`, nor has the native one while it shows a context file: `file.context` is shown alone in the
new window, read-only, every line `"+"` in `location_at`, no `hunk_end` nor `across`; the same for an added file
(status `A`), its lines colored `DuetReviewFileAdded` (the file's own buffer for a worktree file, still editable);
and a deleted file (status `D`) alone in the old window, no `new`, every line `"-"`, colored `DuetReviewFileDeleted`;
`goto` goes to the one window for any side; the next file of the diff opens the other window again) and `close()`.
Diffs are always drawn by the native renderer
(`render/native.lua`'s `new`, `ui.open`'s default factory); a document review gives `render/document.lua`'s. A
factory and `open()` may throw: the view calls them under `pcall`. Annotations must not depend on which renderer
is in use.

**Annotator** (`lua/duet/review/annotate.lua`): `Annotator.new(store, target)` works on a `duet.review.AnnotateTarget`
the view gives, never on the renderer or `review/ui.lua`, so a document review can reuse it: `file()` (the file shown),
`location(row?)` (`{side, line}` of a row of the current window, the cursor's by default), `windows()` (`{ old?, new? }`:
"-" is drawn in old, "+" and " " in new), `files()` (review order, for `]a`/`[a`), `show(file, side?, line?, done?)`,
optional `hunk_end(side, line)` (the "hunk" keyword), `changed()` (after each change, e.g. the panel's counts),
`hidden(a)` (why an annotation cannot be shown, nil when it can: the view's says the files still being listed, a
file not listed, one the reviewed version does not have as a file it can show, or a line of the side a file shown
alone (the renderer's `alone_side()`: a context or added file's old side, a deleted file's new side) does not show;
`]a` skips it, `@` says why, the view counts them in a message
when it lists its files; without it: shown when its file is in `files()`) and
`across(win, gap)` (the renderer's). A "-" annotation is drawn only when there is an old window. Neovim lines up a diff's windows by lines and filler only, so the annotator's
`Pad` (`review/pad.lua`) draws blank virtual lines in the other window in line with each annotation's text, after
each render and each edit of a shown buffer (where `across()` round-trips, only the rows the other side's own text
at that gap lacks, so both sides show the taller note's rows; where they meet the shorter note, they go after its text in
the note's own mark, through the annotator's `fit`, since Neovim does not keep two marks at one place in the order
they were made, #390); another owner of virtual lines in the diff (the walkthrough's step
markers) uses a `Pad` of its own, placed with `view:across(win, gap)`: the pads of two owners add up. Its blank rows
go through `view:fit(buf, row, blank, tag)` too (#418): the annotator takes them as a guest's, after the note's text
at that row, else in a mark of their own, keeps them until that pad drops them, and puts them back after the text
each time it draws the annotations (a note added, edited or deleted there). Each pad's blank rows carry its `tag`
(a highlight of its own before `DuetPadBlank`), so one pad's `fit` or `clear` replaces or removes only its own rows
in a note (`pad.refit`). Neovim draws every virtual line at a gap before that gap's filler lines, so a pad leaves
the gaps of a block of lines facing filler lines (`pad.block()`, #506) to the view's filler layer
(`view:layer()`, a `pad.Layer`, nil without the renderer's `across()`; the target's optional `layer()`, the third
argument of `Pad.new`), which each pad draws again after itself and its `clear()` redraws: for the virtual lines
of all its pads' namespaces at once, the filler side gets, after everything else at its gap, a drawn filler line
(DiffDelete, the 'fillchars' `diff` character) per line of the block down to the last with virtual lines, each
followed by a blank row per virtual line there, and the lines' side gets as many blank rows after the block (below
its last line at a column past its end, before the lines above the next line). The virtual lines above the line after
the block (a walkthrough's marker) stay right above that line, so they face filler lines (the row right above the
filler side's line in line with it is always filler): the layer ends the filler side's rows with a blank row for each
of them, not counted for the drawn filler lines, so the lines below stay in line. Its marks are above the line after the gap at a column past its end, after the other marks there; on an
empty line the order of the marks at one place is Neovim's. A block above the first line gets none (diff mode's 'topfill').

**Review session** (`lua/duet/review/session.lua`): `ReviewSession.new{ source | document, spec?, renderer?,
description?, panel?, outline?, keys?, on_submit, exclusive?, guard_ms?, agent? }` (`keys`: the owner's, after
`q`, `Q` and `O`) opens the annotation store first
(`ui.open_store(source)`: the store, or nil and why) and then a view (`ui.open` with `store` or `store_error`, `keys` and
`on_teardown`, `on_shown` (each time the renderer has shown a file, after its annotations are drawn) and `on_relined`
(while it shows one, each time its sides may pair other lines: TextChanged, InsertLeave and FileChangedShellPost of a
buffer the diff's windows show that can be edited, an OptionSet of 'diffopt' or 'fillchars' (the filler layer's drawn
filler lines); the view owns those triggers
(`watch_relines()`, armed when a file is shown, the buffer checked when the event comes), so it fires without a store
too, and calls the annotator's `relined()` first: the annotations' lines written back on TextChanged and their pad
drawn again; the annotator itself keeps only TextChangedI and WinResized; `on_relined(view, path, { buf?, typed })`:
`typed` for TextChanged and InsertLeave, false only for FileChangedShellPost: a reading may also come as a typed one,
a `:checktime` of the current buffer's TextChanged after it, `:edit!`'s alone, the extmarks' rows kept), the view's only
hooks for owners).
The view (`review/ui.lua`) is internal: the review session is its one owner, and no public API opens one. `ui.open()`
without `store` and without `store_error` throws, naming them (a programmer error), and the view maps no close key of
its own: its owner gives `q` (the session's submits and closes). Tests that open a view without a session use
`_G.open_view` (`tests/review_ui_helpers.lua`'s `install(child)`), which opens the store first and gives a `q` that
closes the view.
Owners reach the annotations only through the view's methods, never `view.store` or
`view.annotator`: `view:annotations()` (synced with edits of the file's own buffer; nil and why without a store),
`view:clear_annotations()`, `view:restore_annotations(list)` (put back after a failed send, not over a place annotated
since: `Store:restore(list)`, which gives how many it skipped), `view:root()`, `view:title()` and `view:describe(cb)` (the title once the source has described itself).
The panel lists an outline (`duet.review.Outline`: `entries`, `current?`, `on_select?`; each `duet.review.OutlineEntry`
has a `label`, `marks?`, `indent?`, `highlights?`, `line_hl?`, the `file?` it targets and an optional `side` (default
`"+"`) and `line`); the file list is the one the view builds. An owner gives its own with `outline` (a `ui.open` and
`ReviewSession.new` option; ignored with `panel = false`) and changes it with `view:set_outline(outline?, { keep_cursor? })` (nil: the
files again) and `view:set_current(index?)`; `<CR>` on an entry makes it current, asks the view to show its file at
its line (that happens once the file is read; a file not in the review: an error; files not listed yet: a warning)
and then calls `on_select(index, { focus = true })` at once; an entry without a file (a heading) is made current and
`on_select` called, nothing shown. A left click on an entry (`<LeftRelease>` in Normal mode, on a line of the panel's
text, not after a drag: `view:click()`) does the same with `{ focus = false }`: the cursor moves in the diff's window
and the focus stays in the panel, and an owner's `on_select` shows its file with `view:show(…, { focus = false })`.
`view:entry_under_cursor()` is the owner's entry under the panel's cursor (the panel focused).
`view:set_description(text?, { markdown? })` changes the description at any time, in the panel or the header (`markdown`:
its markdown drawn, as the `description_markdown` option of `ui.open` and `ReviewSession.new`; without opts, as before).
`view:show(path, side?, line?, done?, opts?)` shows a listed file with the cursor on a line (`done(ok)`; with
`opts.focus = false` the cursor moves in that side's window and the focus stays, as when a walkthrough opens on its
first step's file; at once only when no other file is being read; before the files are listed, once they are, the
latest call winning), and `view:windows()` gives the diff's windows, and `view:across(win, gap)` the renderer's
`across()` (nil without it), and `view:fit(buf, row, blank, tag)` the annotator's `fit` for an owner's `Pad` (false
without a store: the pad draws a mark of its own), and `view:layer()` the diff's filler layer for an owner's `Pad`
(nil without `across()`). A view's help (`?`) lists the owner's keys after `?` and drops the
line of a single key an owner key replaces (`r`). Every review key works on the file's own buffer (#617): `<Tab>`,
`<S-Tab>`, `]a` and `[a` as typed, those Vim uses there (to edit, move or search) after <LocalLeader> (`a A e d @ R f
F ?`, `q Q O r`); the panel's keys there (`f F r`) act only in a view with a panel, else they are what they were. On
the file's own buffer, `<LocalLeader>q/Q/O/r` and the walkthrough's step keys as typed
(`review.walkthrough`, read when the overlay first maps the buffer) run the owner's key of that lhs, else (`r` with a
panel: the view's, mark the file reviewed) they are what they were.
`on_submit` is the one decider of what becomes of the annotations; owners hear the rest through events:
`session:on(event, fn)` (an unknown event is a programmer error; gives `off()`, which stops `fn` at once, also
during an emit), each listener under pcall (an error is shown and logged), in the order added: `handed` (`{ final,
ok, err?, text, annotations }`, after an `O`, or a `q` that closed the view, once `on_submit` has decided, before the
store is cleared; on `q` it comes after `ended`, as the view closes first; a copy of the annotations), `discarded` (`{ text, annotations }`, after `Q` closed
the view and cleared the store; after `ended` too), `closed` (the view went away without `q` or `Q`, e.g. `:tabclose`; never when
`new()` fails), `shown` (`{ path }`, each time the view has shown a file: an owner's own marks, such as a
walkthrough's step markers, are drawn on it), `relined` (`{ path, buf?, typed }`, from `on_relined`, after the annotator has
drawn its pad again: an owner's own pad, such as the walkthrough's markers', is drawn again) and `ended` (however it went, after `closed`). The history is a listener of `handed` and `discarded`
the session adds in `new()`: each hand-over with annotations is saved in the review history (`duet.history.record`,
unless `history.enabled` is false): outcome `submit` (`q`), `flush` (`O`), `failed` (`on_submit` failed) or `discard` (`Q`, or Start fresh, which records it directly: no event), as
the key ended (a send that fails later keeps `submit`/`flush`), with `view:title()` (the label, or the source's scope
while it loads or when describe failed; Start fresh waits for the label) as the scope and the name `agent()` gives (an
option: `:Duet review` and `:Duet annotate` give the current agent's, `review/waiting.lua`'s hooks the asking
session's, taken when the review opens). `:Duet review` and `:Duet annotate` open through `open_resumable`: a store
with saved annotations and no open view of it asks "Resume N annotations" / "Start fresh" first (Start fresh: the
session opens, then `session:start_fresh()` clears them and, once that worked, records them as `discard` with the
label `view:describe(cb)` gives; a failed open, or a view of the store opened meanwhile, keeps them), cancel opens nothing; the agent's
reviews never ask (`ui.store_in_view(store)` tells an open view). It maps `q`
(submit and close), `Q` (discard, confirmed when there are annotations; the view closes before the store is cleared)
and `O` (submit, keep open); on the file's own buffer they are `<LocalLeader>q/Q/O` (`REAL_EXTRA` in `ui.lua`: a
view without such a key leaves them to what they were). `q` closes the view first, then calls
`on_submit(text, annotations, { final, session })`, which gets the revdiff text and returns true or `nil, err` (then
the annotations stay in the store; for `O` the view stays too); once it takes them they are removed from the store (`view:clear_annotations(annotations)`, `Store:clear(handed)`: only those, so one another editor saved meanwhile stays) and every
view of it is drawn again (`ui.redraw_store(store)`). `:Duet review` and the agent's review
(`tools/request_review.lua`) differ only in their `on_submit`: `:Duet review`'s is `deliver.send_review`
(`review/deliver.lua`: a prompt to the
current project's agent); the agent's review (any review an agent waits on: `review/waiting.lua`, see below) switches
(`session:set_on_submit()`), once the agent stops waiting or after an `O` with annotations, to
`deliver.send_review_to(agent_of)`, the same prompt to the session that asked only (gone or exited: the send fails,
the annotations are kept). The waiting review answers on `discarded` and `closed`, so a waiting agent is always
answered, and stops listening to both once the agent no longer waits; `description` is shown in the panel under the label. With `panel = false` (document and plan
review) the view has no file panel: a header window across the top of the tab (`review/header.lua`) shows the label and the description, and `f`, `F`, `r`
and `<CR>` are not mapped. `document` (`{ title, lines, filetype?, root? }`, `duet.review.Document`) in place of
`source` reviews a text without a diff: the session makes its source (`review/document.lua`) and renderer
(`render/document.lua`, unless `renderer` is given) and sets `panel = false`, so `:Duet annotate` and the agent's
`review_document` are owners like any other. With `exclusive`
(the agent's review while it waits; `session:set_exclusive(false)` lifts it) no other view of the same annotation
store (the same scope: refs and flags) opens, and it does not open next to one (`ui.open` fails naming the tab;
`ui.conflict(source, exclusive, alongside?)` asks first and gives the view in the way, so a waited review fails,
telling the user, before it closes or supersedes the earlier review (`alongside`) or leaves Terminal mode). A view
that could not close when a newer review of its agent opened is superseded (`view:supersede()`) and stands in no
one's way. `guard_ms` (a `ui.open` option) swallows every key typed while the view's tab is current (a `vim.on_key`
handler that returns `""`, with one notice), mapped or not, that long after opening, and goes with the view (the
agent's review taking the focus from typing: `review.key_guard_ms`).

**Waiting review** (`lua/duet/review/waiting.lua`): the state machine of a review an agent waits on, for any tool or
hook (`request_review`, `review_document`, `walkthrough` and the hook `plan_review`). The owner parses its arguments and resolves
what to review; the module keeps which agent sessions wait (by session id, one at a time across owners) and the
reviews they no longer wait for. `busy(session_id)` (the owner refuses a second request; a held request no longer `connected()` is cancelled
there and the session is free), `hold(req)` (waiting from
now on; a cancel or the broker's timeout frees the session), `reject(req, err)` (before the review opens) and
`open(req, { name, source, answers, open })`: `open(hooks)` makes the review session from the owner's options plus
`hooks` (`exclusive`, `guard_ms`, `on_submit`, `agent`; it listens to the session's `discarded`, `closed` and
`ended` itself), and `answers` are `approved`, `closed`,
`no_store(err)` and optional `annotated(text, annotations)` (default the text; the tools' give
`deliver.with_questions`, a walkthrough with `purpose = "review"` its review instructions), each a tool's text or a hook's result
(`duet.broker.HookResult`), given to `req:resolve()` as is, and the optional `prompt(text, annotations, agent?)` the
fallback sends (`deliver.send_review_to(agent_of, prompt?)`; default `deliver.review_prompt`); a request no longer pending opens nothing. It
answers `req` once; once the agent stops waiting (cancel, timeout, or an `O` that handed annotations over) the review
is no longer exclusive and `q` sends a prompt to the session that asked (so does a `q` whose request is no longer
`connected()`: its bridge went before the channel watch saw it); that session's next review closes it, or
supersedes one that cannot close. Tests read the state with `state()` (`{ pending, prompting }`, session ids; a
review in `prompting` is still open).

**Annotation format** (revdiff-compatible, `review/format.lua`):

```
## path/file.go (file-level)
## path/file.go:43 (+)        -- added line, new-file numbering
## path/file.go:43-67 (+)     -- range
## path/file.go:18 (-)        -- removed line, old-file numbering
```

Each header is followed by the comment body. Body lines that start with `## ` get a leading space. The output must stay
byte-compatible with revdiff (`format.parse` round-trips it), so check revdiff's source when unsure.

**Questions** (#25): an annotation is a question when `format.is_question(text, config.review.questions)` (revdiff's
rule: contains `??`, or starts with explain, what is, …). The annotator draws it with `review.questions.sign` and
`DuetAnnotationQuestion`. A hand-over with a question gets `review.questions.instructions` and a blank line before the
revdiff text, once, which stays byte-identical: `deliver.review_prompt(text, annotations, agent)` (after the header;
only for an agent with `capabilities.mcp`, which has `show`) for prompts (`:Duet review`, `:Duet annotate`, a waiting
review's fallback, `:Duet history resend`), and `deliver.with_questions` for the `request_review`,
`review_document` and `walkthrough` answers. A walkthrough with `purpose = "review"` has its own instructions in its
answers and fallback prompt instead (`tools/walkthrough.lua`). The plan hook's deny reason never has it.

## Conventions

- **Neovim >= 0.11**. Use `vim.system`, `vim.uv`, `jobstart({ term = true })`. No hard plugin dependencies. Optional
  integrations (snacks, telescope) are detected at runtime, with a fallback to `vim.ui.*`.
- **Clear over clever.** Small modules with one responsibility. Prefer pure functions (parsing, formatting, protocol,
  launch planning) and keep UI code thin around them.
- **Errors**: functions that can fail return `nil, err` (a string with context, e.g. `"source: invalid ref 'foo': …"`).
  Throw only on programmer errors. User-facing messages go through `duet.util.notify`. Debug detail goes through
  `duet.log` to `stdpath("log")/duet.log`. A caught error (pcall) shown to the user or returned to the agent goes
  through `util.error_line(context, err)`: `context: <one line>` (`util.error_message()`, no stack traceback), with
  the full error logged. Never `print` in the bridge: **stdout belongs to the MCP protocol**, so
  diagnostics go to stderr or the log.
- **Don't block the editor.** Run git and other subprocesses through `vim.system` with callbacks. Schedule UI work
  with `vim.schedule`. Sync wrappers are for tests only. The exceptions: health checks, which may run short
  synchronous subprocesses with a timeout (e.g. `claude --version`), the terminal's BufWinLeave, which waits at
  most 500 ms (`terminal/exec.lua` `wait()`) for a just-started agent to run exec before Neovim can hang it up,
  and `launch.agent_version()`, which runs an adapter's `cmd` plus `version_args` once per editor (per command,
  version arguments, env and session root, in that root, cached) before the first session there, 1 s at most (#478).
- **Registries and lazy loading.** Nothing under `duet.*` loads at startup, so never rely on a module registering
  itself when it loads. Built-in subcommands go in the built-in section at the bottom of `commands.lua`, and health
  checks at the bottom of `health.lua`, each with a closure that `require`s the feature module when it runs. The same
  rule applies to the broker's tools, prompts and hooks, whose specs are in `broker/builtin.lua`, registered by the
  broker (at its bottom) on the registry's first use. `register()` stays public for runtime and third-party use.
- **Classifying buffers and windows**: ask one function per question. `terminal.session_of(buf)` tells a duet
  terminal and its session, `terminal.layout_of(win)` the layout of its window (only `duet.terminal` reads
  `b:duet_session`; only `duet.terminal.layout` reads `w:duet_layout` and the other `w:duet_*` variables, and
  `b:duet_hand`, the last hand size, kept on the terminal buffer), `util.is_float(win)` a floating window,
  `util.is_code_window(win)` a window that shows code (not a terminal, list or document of `duet.show`), and
  `util.file_path(buf)` / `util.path_of_name(name)` the real file a buffer names (the one place with the URI-scheme rule). Build extra conditions on top of them rather than copying
  their checks. `review.ui.is_review_window(win)` tells a review's diff window: one that shows the file's own buffer
  is a code window (the context reads it), but `duet.open` never opens a file in it (the `review` fact in
  `open/facts.lua`, checked by `open/plan.lua`'s `accepts()`).
- **Subcommands**: `impl(args, opts)` gets the words after the subcommand name and the user-command options;
  `opts.rest` is the raw text after the subcommand name, for free text such as `:Duet send`. Return `nil, err` (or
  `false, err`) to show an error.
- **Fail open toward the agent.** If duet breaks (parent gone, bad payload), a hook exits 0 with no output, and a tool
  returns an `isError` result instead of hanging.
- **Naming**: module tables are `M`; classes are `PascalCase` with `Class.new`; private helpers are `local function`.
  Highlight groups are `Duet*`, linked to standard groups with `default = true`. Filetypes are `duet_*`. Buffer names
  are `duet://…`.
- **Docs**: LuaLS annotations (`---@class`, `---@param`, `---@return`) on every public function and type. Each new
  command, option or tool goes into `doc/duet.txt` in the same PR.
- **Config**: every new option gets an entry in `config.schema` (the source of truth for allowed keys), a default in
  `config.defaults` when it has one, and a vimdoc entry. In the schema, mark maps keyed by the user with
  `open = true`, use `*` for per-entry fields (`["agents.*.cmd"]`), and `optional = true` for options with no default.
  Read options with `config.get()` at call time rather than caching them. Some options set something up when a session
  starts, and a later `setup()` does not reach sessions already running: `terminal.keys` (the terminal's own
  mappings), `links.highlight` (the highlighter), `watch.enabled` (read when a session starts or ends),
  `watch.autoread` (read when watching starts, i.e. when a session starts while none runs), `tool_timeout_ms`,
  `system_prompt`, `skills` and `log_level` (given to the agent and its bridge when its session starts), and `plan.enabled` and
  `plan.timeout` (the plan hook and its timeout in the agent's settings, written when its session starts), and
`review.walkthrough` (a walkthrough's keys, read when it opens; on the file's own buffer, when a review first shows
it; checked at `setup()` and again then, with the leaders of that moment: `config.walkthrough_keys()` leaves out a key
that clashes, and the walkthrough warns once). Their vimdoc entries say
  so; a new option of this kind does too.
  `tests/test_doc.lua` checks that every schema key has a help tag (`duet-config-<path>`, `*` segments dropped, `.`
  as `-`) and that the vimdoc's Defaults block equals `config.defaults`.
- **Logging**: `log.lua` is shared with the bridge processes, so it must not depend on UI code or other duet modules
  at load time (it requires `duet.util` only when it creates a missing log directory). `$DUET_LOG_LEVEL` overrides `log_level`.
- **Site**: the manual's one source is `doc/duet.txt`; the site on GitHub Pages (https://ksysoev.github.io/duet.nvim/)
  is generated from it, one page per numbered section, and a landing page as its index, generated from `README.md`
  (`scripts/site/readme.lua` parses it, `scripts/site/landing.lua` frames it), so the README is the one source of the
  features, install and quick start: the README's own parts (badges, the early-development note, the pointers to
  the manual and the contributing guide) sit between `<!-- landing: skip -->` and `<!-- landing: end -->`. `mise run
  site` builds it into `.site/` (ignored; open
  `.site/index.html`) with `scripts/site.lua`, which fails, naming the line, on a `|tag|` or `'option'` with no target
  (duet's tags, else Neovim's from `$VIMRUNTIME/doc/tags`, linked to neovim.io), on a duplicate tag or anchor and on
  a code span the parser cannot close (keep a code span on one line of the manual), and on a README link to a page or
  anchor of the site the build does not have and a README construct the landing page cannot render. The
  workflow `site.yml` builds it on a PR that changes the manual, the README, the generator, duet (`lua/`, `bridge/`, `plugin/`),
  the demo (`demo/`) or the tools' pins (`mise.toml`, `mise.lock`), and builds and deploys it on such a push to main. The generator's modules are pure and tested
  by `tests/test_site.lua`. **The demo GIFs** are part of each deploy: the workflow's job Render runs `mise run
  demo:ci` (every clip that has a fixture, replayed with the pinned Claude Code; vhs and ttyd pinned as tools of that
  task, ffmpeg Ubuntu 24.04's, the font by `mise run demo:font`, and `/private/tmp` linked to `/tmp`: the fixtures
  are recorded on macOS, and render.sh refuses a replay where `/private/tmp/duet-demo` is not the scene) and uploads them as the artifact `demo-gifs`; on main, Build puts
  them in `.site/demo/<clip>.gif` before the Pages upload. `mise run site` does not render them. A clip that fails
  fails the run, naming the clip, and nothing is deployed, the manual's changes included: a change that
  breaks a replay (a new or renamed MCP tool changes the requests the mock matches) records the fixtures again
  (`mise run demo:record <clip>`; how to replay and record: `CONTRIBUTING.md`) in the same PR. The README (its
  hero and the feature sections' collapsed clips, each `<img>` with its width and height), and so the landing page,
  shows `https://ksysoev.github.io/duet.nvim/demo/<clip>.gif` (`landing.DEMO_URL`); a test checks each such clip has a
  fixture, and a clip with no fixture yet keeps its user-attachments URL, listed in `tests/test_site.lua`'s
  `WAITING_FOR_FIXTURE`, which leaves that list with its fixture. The workflow uses no cache: a PR's run could poison the one main uses.
- **Tooling**: [mise](https://mise.jdx.dev) (`mise.toml`) pins StyLua, selene, lua-language-server, actionlint and
  zizmor and defines the tasks. Run `mise trust && mise install` once.
- **Workflow lint**: `mise run lint` (so `check` and CI's lint job) runs `mise run lint:workflows` on `.github/`:
  [actionlint](https://github.com/rhysd/actionlint) checks the workflows' syntax, `${{ }}` expressions, contexts and
  `needs` (its shellcheck and pyflakes passes off, so the result does not depend on what is on `PATH`), and
  [zizmor](https://docs.zizmor.sh) their security (template injection, unpinned actions, permissions, persisted
  credentials) with its offline audits, failing on any finding. Actions are pinned by commit SHA with the version
  in a comment (`uses: actions/checkout@<sha> # v7.0.1`); Dependabot (`.github/dependabot.yml`) proposes updates
  weekly, a week after a release. A zizmor finding that stays gets an ignore with its reason, inline
  (`# zizmor: ignore[<audit>] <why>`) or in a `zizmor.yml`; none does today. Each job of `release.yml` has its own
  permissions (`permissions: {}` at the top).
- **Coverage**: `mise run coverage` runs both suites with line coverage and writes `.tests/coverage/lcov.info`
  (LCOV, paths from the repo root) and `.tests/coverage/summary.txt` (per file and total, also printed). Its
  `deps:coverage` task installs luacov 0.17.0 and luacov-reporter-lcov 0.2 as pinned rocks into `.tests/rocks/`,
  with Lua 5.1.5 (and the luarocks mise installs with it) as that task's own tool, so `mise install` and the other
  tasks install none of it. `DUET_COVERAGE=1` turns coverage on in every process the tests run: the runner and each
  child Neovim (`tests/minimal_init.lua`) and each bridge (a guarded hook at the top of `bridge/boot.lua`, silent on
  stdout). Without it nothing is loaded and no stats file is written. Each process saves its own stats file under
  `.tests/coverage/stats/` on `VimLeave`, after duet's own exit handlers (a killed process loses its stats), and `nvim -l tests/linecov.lua
  report` merges them (`tests/coverage.sh`). Only `lua/`, `bridge/` and `plugin/` count, a file no process loaded
  with no hits; the lines a bridge runs before the hook in `boot.lua` (the first lines of `bridge/mcp.lua`, `bridge/hook.lua`
  and `bridge/boot.lua`) are never counted.
  The line hook makes a run about 1.4 times slower than a normal one, so `test` and `check` leave it off.
- **Formatting and lint**: StyLua (`stylua.toml`) and selene (`selene.toml` + `vim.yml`). Run `mise run fmt`, then
  `mise run lint`, before committing. Test files `require("mini.test")` instead of using the `MiniTest` global.
  selene's std knows Neovim's names, so a misspelled `vim.api.*`, `vim.fn.*` or `vim.fs.*` fails lint (as do the
  wrong number of arguments to a `vim.api` function, too many to a Lua one, and a deprecated API function):
  `nvim.yml` is generated from the pinned Neovim (the one CI's lint job installs, v0.12.6) by
  `scripts/selene_std.lua`; `vim.yml`, kept by hand, bases on it and adds the names it misses, such as one only
  nightly or 0.11 has, each with a comment. Never edit `nvim.yml`: on a bump of the pinned Neovim, change `PIN` in
  the script with the CI pin and run `mise run std` with that nvim (`$DUET_NVIM_BIN`; the script refuses another
  version), then fix what `mise run lint` finds. A test that stubs a `vim` function (`vim.system = …`) says
  `-- selene: allow(incorrect_standard_library_use)` on the line before.
- **Type check**: `mise run typecheck` runs lua-language-server over the whole repo (plugin code and tests) at
  Hint level, with `.luarc.json`, and fails on any finding; `mise run lint` runs it, so `check` and CI's lint job
  do too. `.luarc.json` turns on the opt-in groups `luadoc`, `strict`, `unused`, `await` and `conventions`
  (`strong`, i.e. `no-unknown`, stays off): a function with any `@param` or `@return` annotates every parameter and
  return value (`incomplete-signature-doc`; an unused parameter is `_`, left out of the annotations), no unused
  locals, and a function that yields through `coroutine.yield` (`review/source.lua`'s `await`), and each one that
  calls it, is `---@async`. The Neovim runtime it checks against comes from `nvim` on `PATH`, or `$DUET_NVIM_BIN`,
  and the findings depend on its annotations (CI pins Neovim v0.12.6 for it). Libraries (the Neovim runtime, mini.test) come in
  through `.luarc.json`. Fix a finding (the annotation, a `---@cast`, an `assert()` on a helper's result in a test)
  rather than suppress it; a genuine false positive is suppressed at the line only, with its reason:
  `---@diagnostic disable-next-line: <code> -- <reason>`. Never file-wide, never in `.luarc.json`.
- **Convention checks**: `tests/test_conventions.lua` (part of `mise run test`) scans `lua/`, `bridge/` and `plugin/`
  as text, line by line (comments and the inner lines of long strings left out), and fails with the file, the line
  and the rule on each violation of: `agent-name` (a comparison with a built-in agent's name outside that agent's
  adapter modules, or `agent.name ==`/`~=` outside the adapter modules), `bridge-stdout` (`print(`, `io.write(` or
  `io.stdout:write(` in `bridge/`), `terminal-plumbing` (`nvim_chan_send`/`chansend` outside `duet.terminal`;
  `b:duet_session` outside `duet.terminal`, `b:duet_hand` and `w:duet_*` outside `duet.terminal.layout`, through
  `vim.b`/`vim.w`, `b:`/`w:`, the `nvim_*_var` API or `getbufvar`/`getwinvar`), `load-time` (a registry call,
  `register…(` or through `pcall`, on a module's top level: an unindented line, or one in a top-level block outside a
  function, as StyLua indents them; allowed after the built-in section's header comment of `commands.lua`,
  `health.lua` and `launch.lua`, which the test checks is there) and `sync-wait` (any `:wait(`, `fn.system`,
  `systemlist`, `jobwait`, `io.popen`, `os.execute` outside `health.lua` and `terminal/exec.lua`). A line that must
  break one ends with the comment `-- convention-ok: <rule>: <why>`, naming that rule (one per line); a marker for
  another rule, or without a reason, does not count. Text matching misses aliases (`local f = vim.fn.chansend`), which
  review still catches. A new rule gets a name, its table-driven cases (a violation caught, a marked line accepted)
  and a line here.

## Testing

- Use `mini.test`, bootstrapped by `tests/minimal_init.lua`. Tests come at two levels:
  - **Unit and integration tests**, `tests/**/test_*.lua` outside `tests/e2e/`, run by `mise run test`: modules and
    their seams, in process or in a child Neovim.
  - **Acceptance tests**, `tests/e2e/**/test_*.lua`, run by `mise run test:e2e`: a feature walked the way a user does
    it, from `:Duet` through the agent's terminal and back (see "Acceptance tests" below).

  `mise run check` runs lint (with the type check and the workflow lint) and both suites. The tasks use `nvim` on
  `PATH`, or `$DUET_NVIM_BIN`; never `$NVIM`, which holds the parent socket inside a Neovim terminal. CI runs both suites, as
  the "Test" and "E2E" jobs, alongside "Lint & format" (not after it), in one of two matrices. A PR runs ubuntu ×
  {v0.11.7, stable, nightly} and macOS × stable. The full matrix, ubuntu and macOS × {v0.11.7, stable, nightly}, runs
  on every push to main, daily (a schedule on main), on a manual run (`workflow_dispatch`) and on a PR with the
  `ci:full` label (when it is added, and on each push while it is there; label a PR that touches macOS- or
  version-specific code; a re-run of an earlier run keeps that run's matrix). Nightly cells run but are not required checks: the required ones are Lint & format, and
  Test and E2E on ubuntu v0.11.7, ubuntu stable and macOS stable. A newer push cancels a PR's run; a run on main is
  never cancelled.
  The ubuntu stable cell of Test and E2E, and no other, also runs its suite with coverage (`DUET_COVERAGE=1`, after
  `mise run deps:coverage`), writes the report and uploads `.tests/coverage/lcov.info` to Codecov with the flag
  `unit` or `e2e` (`codecov/codecov-action`, the `CODECOV_TOKEN` repo secret); an upload that fails, e.g. on a
  fork's PR without the secret, leaves the job green, and so does a failed luacov install or report. `codecov.yml` at the repo root keeps Codecov's statuses
  informational (nothing fails on coverage), declares the two flags, and has Codecov comment on the PR once both
  uploads are in (`after_n_builds: 2`).
- **Running part of a suite**: `mise run test tests/test_send.lua …` (or `test:e2e`, or `sh tests/run.sh unit|e2e
  [<file>...]`) runs only those files, each a test file of the suite. `DUET_TEST_TIMES=1` prints each file's time
  and case count after the run (CI's Test jobs set it); a path ending in `.lua` writes them there as well, as a Lua
  table (a later run updates the entries of the files it ran). The logic is in `tests/runner.lua`, tested by `tests/test_runner.lua`.
- **Coverage of a run**: `DUET_COVERAGE=1 mise run test …` (or `test:e2e`, after `mise run deps:coverage`) collects
  stats for those files only; `nvim -l tests/linecov.lua report` then writes the reports. The report merges every
  stats file in `.tests/coverage/stats/`, so `rm -rf .tests/coverage` first, or earlier runs count too. `mise run coverage` does
  both for the whole of both suites (see Coverage under Conventions). The merge and the stats format are tested by
  `tests/test_linecov.lua`.
- **File size**: keep a test file under about 1500 lines. Split a larger one by the source module its sets test
  (e.g. `test_terminal_session.lua`, `test_terminal_session_layout.lua`), sets and case names unchanged: a big file
  is where refactors collide, since every change to its module's tests edits it.
- **Shared helpers** live in `tests/helpers.lua` (`local h = dofile("tests/helpers.lua")`); new tests must use them
  instead of defining their own. The child set-up several files of one area share lives next to it, in
  `tests/terminal_helpers.lua`, `tests/links_helpers.lua` and `tests/review_ui_helpers.lua` (functions that take the
  file's `child`):
  - `h.new_child(env?)` makes every child Neovim. `child.setup()` starts it with the test init, HOME and every XDG
    dir under a fresh per-case dir (`child.home`, removed by `child.stop()`), so tests never touch the real
    stdpaths. `h.isolated_env(dir)` gives the same env to other subprocesses. `mise run test` gives the runner its own XDG
    dirs too (not HOME), and `tests/run.sh` unsets the variables duet gives an agent (`NVIM`, `DUET_SESSION`,
    `DUET_LOG_LEVEL`, `DUET_LUA_DIR`), so a run from an agent's terminal or with `DUET_LOG_LEVEL=debug` sees what CI sees; a test
    that needs one sets it.
  - In the child, `_G.h` is the same module, `vim.notify` records into `_G.notes` (`h.record_notify`) and `_G.wait`
    is `h.wait(fn, ms?)`. In-process tests use `h.capture_notify()`.
  - `h.fake_agent{ name?, cmd | script, env?, files?, capabilities?, launch?, read_screen?, hook_off?, … }`
    registers a fake adapter (in the child). Only `test_agents.lua`, whose subject is the registry, registers adapters
    itself.
  - `h.terminal_text(buf)` / `h.wait_for_text(buf, needle, ms?)` read a terminal; `h.click(child, needle, …)`
    clicks text in the terminal of the child's `_G.s` session.
  - `h.wait` defaults to 3000 ms and scales every timeout by `$DUET_TEST_TIMEOUT_SCALE` for slow runners; use
    `h.timeout(ms)` for other waits that should scale. `h.settle(ms)` lets scaled time pass, for a check that
    nothing happens (a key that must not act, a write that must not come), never to wait for something.
  - Fixture repositories: `h.git_repo(steps?, opts?)` makes one (user set, HEAD on `opts.branch`, default `main`,
    `core.autocrlf` off) in a new temp dir or `opts.root` (e2e tests: `{ root = child.project }`) and runs its steps
    (`{ files = { [rel] = content | false }, message? }`: written, or deleted with `false`, then committed when
    `message` is set). `h.write_file(root, rel, content)` writes a string as is or a list of lines as `writefile()`
    does, `h.git(root, ...)` runs git (signing off) and `h.commit(root, message)` commits everything. Tests use these
    rather than copies of their own.
  - Read a module's state through its public queries (e.g. `duet.watch`'s `is_active()`, `watched_dirs()`,
    `pending_dirs()`), not through `_`-prefixed test hooks; a value a test must control is an option (e.g.
    `links.highlight(buf, { now = t })`).
- Use **table-driven tests** for pure logic (parsers, formatters, protocol, launch plans, `cursor_location`). Name each
  case.
- Git-dependent tests create temporary repos with fixtures. Never touch the developer's real repo.
- Agent interaction is tested with a **fake agent** (e.g. `sh -c 'cat -v'` in the terminal) and a headless parent
  (`nvim --headless --listen <sock>`) talking to the real bridge. Tests must not require a real agent CLI or network.
- Every acceptance criterion in an issue maps to a test, or, for manual E2E criteria, a note in the PR describing what
  you ran.

### Capture files

- **What**: one agent screen per file, `tests/captures/<agent>/<slug>.screen`, with a header (`name`, `version`,
  `source`, optional `size`, `cwd` and `note`s) and what the adapter must read from it (`ready`, then `input` as a row
  range and, optionally, `busy` (true or false; every ready Claude capture has it), or `reason`), then `screen:` and
  the rows, each after a `|`. The header of `tests/captures/load.lua` (the
  loader) is the source of truth for the format.
- **Capture or variant**: `source: capture` is a screen taken from the real CLI (new ones are named
  `real-<version>-<what>`); `variant` is hand-built to cover a case. `version` is the CLI version the screen came from
  or was modelled on.
- **Who reads them**: `tests/test_agents_claude.lua` and `tests/test_agents_codex.lua` run every capture of their
  agent through the adapter's `read_screen`. Codex's are variants built from Codex's own TUI snapshot tests
  (`codex-rs/tui/src/**/snapshots`), each naming its snapshot in a note.
  The Claude-like fake takes its logo and folder-trust rows from
  `real-2.1.332-ready-start` and `real-2.1.332-trust-dialog-100cols`.
- **Adding one from a tmux run** (see "Manual E2E with tmux"): with the screen on the agent's terminal, run

  ```sh
  nvim --server <sock> --remote-expr "luaeval('dofile(\"<repo>/tests/captures/capture.lua\")(_A)', ['<slug>'])"
  ```

  (or `['<slug>', '<version>', '<name>', '<note>']`; the helper's header has the rest). It writes
  `tests/captures/<agent>/<slug>.screen` with the adapter's current reading as the expectation: check `ready`, `input`,
  `busy` and `reason` by eye, and correct them if the adapter is wrong (the test then fails until the adapter is fixed).
  Replace personal paths (home dir, user name, scratch dirs) in `cwd` and the rows with a neutral path of the **same
  length**, so wrapping and rule widths stay valid (the helper's summary warns when the file shows the home dir or the
  session's root). Then run `mise run test`.

### Acceptance tests

- **The rule**: every acceptance criterion of a feature issue maps to an acceptance test in `tests/e2e/`, written
  through user entry points. A feature PR without them is not mergeable. A bug fix adds a regression test at the lowest
  level that reproduces the bug. Criteria that need the real agent CLI are listed under "Manual E2E" in the PR (see
  below).
- **The coverage map**, `tests/e2e/coverage.lua`, lists every `:Duet` subcommand, config option (each
  `config.schema` key), default terminal key, placeholder, default prompt template, `:checkhealth duet` section and
  `<Plug>(duet-…)` mapping,
  each with the case that covers it (`"<file>: <case name>"`) or a `reason`. Update it in the PR that adds, renames or
  removes one of them: `tests/e2e/test_coverage.lua` fails while a name has no entry, an entry names something gone,
  or a case is not in its file. A case outside `tests/e2e/` needs `note = "lower level because …"`.
- **Journeys**, `tests/e2e/test_journeys.lua`: a few cross-feature paths (pair loop, background send, crash and
  recover, two projects, float layout), one case each. A change that breaks a path a user takes through several
  features should fail one of them; add a journey for a new such path.
- **Entry points only**: a case drives duet through what a user has: `:Duet …` commands, mapped keys, mouse clicks,
  `require("duet").setup()` and the documented public API. Reading state for assertions through the API is fine.
  Assert on terminal-buffer text, buffer contents, window layout and notifications; no reference screenshots (they
  drift across Neovim versions).
- **The fake agent**, `tests/e2e/fixtures/fake_agent.lua`, is a TUI run with `nvim -l`: it draws `fake> ` and the
  input, echoes a submitted line as `echo: <line>`, parses its input as a byte stream (bracketed paste, Enter), and
  records every byte it reads and its events (`ready`, `submit`, `escape dropped`, `escape kept`). A submitted
  `/exit` exits with code 0, `/exit <code>` with that code (0 to 255). In both modes (`fake> ` and Claude-like),
  submitted file commands (`/write`, `/replace`, `/mkdir`, `/rm`, joined by ` && `, or run later with `/later <ms>`)
  make its own process change files, each with an event `done <verb> <path>`; one that fails, or a chain with a part
  that is not one, is an event `fs error`. At start it writes its arguments, environment, cwd, pid and terminal size
  to an info file (`FAKE_AGENT_INFO`). The test scripts it through `FAKE_AGENT_*` env vars (print,
  write a file, exit with a code, delay or never become ready, or become ready only once a file exists:
  `FAKE_AGENT_READY_FILE`, for a case that says when, instead of a timed delay); its header lists them.
- **The Claude-like fake**: with `FAKE_AGENT_MODE=claude` the fake draws Claude Code's screens (input box, pastes and
  their summaries, the slash-command menu, the trust and permission dialogs, a tall input, redraws on resize, the agent at work and an
  Esc that interrupts it: `FAKE_AGENT_WORK`), so a
  case runs the real Claude adapter against them: `e.new_set({ claude = true })`. The rows live in
  `tests/e2e/fixtures/claude_screen.lua`, which takes the logo and the trust dialog from capture files of the real CLI
  (see "Capture files") and has the others literal, copied from captures (version in its header). A change to
  the adapter's screen reading (`read_screen`), to the waits in `send.lua`, or to the
  terminal's sizing needs an acceptance case against it. When Claude Code draws a screen differently, capture it from the real CLI and
  change the fake to match, in the same PR. Knobs that make the fake slower than the real CLI
  (`FAKE_AGENT_PASTE_DELAY_MS`, `FAKE_AGENT_COMMAND_DELAY_MS`) stand for a late agent and are off by default. The fake
  does **not** replace the manual run against the real CLI (see "Manual E2E with tmux").
- **The Codex-like fake**: with `FAKE_AGENT_MODE=codex` the fake draws a Codex CLI screen (the transcript, the `› `
  composer with its placeholder or input, a paste summary, the footer, the status row of a turn that runs until an
  Esc: `FAKE_AGENT_WORK`), so a case runs the real Codex adapter:
  `e.new_set({ codex = true })` (`tests/e2e/test_codex.lua`). Its one dialog is the folder-trust question (`FAKE_AGENT_DIALOG=trust`); no popups.
- **E2E helpers**, `tests/e2e/helpers.lua` (`local e = dofile("tests/e2e/helpers.lua")`), on top of the shared ones:
  - `e.new_set(opts?)` returns a set and its child. Before each case the child starts fresh (`e.start`): isolated, in
    an empty project dir (`child.project`), 120×40, with the fake agent as `agent` and `opts.config` given to
    `setup()`; `opts.agent_env` goes to the agent. After a failed case it dumps the artifacts, then stops the child.
    `e.setup_agent(child)` is the agent and `setup()` part of `e.start`, for a `bare` child a case has made duet
    loadable in its own way (`tests/e2e/test_rock_layout.lua`: a LuaRocks layout built from the checkout).
    With `opts.claude`, the agent is the real `claude` adapter, whose `cmd` runs the Claude-like fake; with
    `opts.codex`, the real `codex` adapter runs the Codex-like fake (both: Claude is `agent`, and Codex's fake has its
    own files, `e.prompts_path(child, "codex")` and the like, which `e.prompts`, `e.events`, `e.wait_for_event`, … take
    as their last argument; `e.open_codex(child, name?)` opens it). With
    `opts.bare`, the child is a user's Neovim with only the plugin on the rtp: no adapter, no `setup()`, no `duet.*`
    module loaded. `e.claude_on_path(child)` puts a `claude` script on the child's PATH that answers `--version`
    (`e.CLAUDE_VERSION`) and otherwise runs the Claude-like fake, for cases without `setup()` or for the health report.
    It sets `FAKE_AGENT_MODE=claude` and the fake's file paths in the child's environment, so every agent the child
    starts afterwards is Claude-like: use it with `opts.bare` (or `opts.claude`), not with the generic fake.
  - `e.prompts(child)` and `e.wait_for_prompts(child, n, ms?)` read the prompts the Claude-like fake took in;
    `e.input_box(child)` is what the adapter reads in the input box now (`Session:input()`).
  - `e.cmd(child, ex)`, `e.type(child, keys)`, `e.click(child, needle, key?, offset?, rest?)` (`rest`: more mouse
    events at the same place, e.g. the release and second press of a double click), `e.click_at(child, row, col,
    key?)` (a screen cell, such as another window or a status line), `e.click_panel(child, text, to?)` (a left click
    on `text` in the current review's panel, or a cell `e.panel_cell(child, text)` gives; with `to`, a drag there),
    `e.multi_click_panel(child, text, count)` (a double, triple or quadruple click there: the presses in one input,
    with no probe between them to reset Neovim's click count) and
    `e.search(child, needle)` (a typed `/\V…<CR>` that puts the cursor on the text) act as the user; `e.write_file(child, rel, lines)` writes a project
    file, `e.edit(child, rel, lines)` writes it and opens it with `:edit`, `e.buffer_lines(child, rel)` and
    `e.wait_for_buffer(child, rel, lines, ms?)` read its buffer (`rel` always under `child.project`), and
    `e.where(child)` is the current window, buffer name and cursor.
  - `e.wait_for_terminal(child, needle, ms?)` and `e.wait_for_screen(child, needle, ms?)` wait for a text and fail
    with what was shown; `e.terminal_lines`, `e.screen_lines`, `e.layout` (`winlayout()` with window info),
    `e.notes`, `e.record` (the agent's bytes) and `e.events` read state; `e.wait_for_event(child, name, count?)` waits
    for an agent event.
  - `e.session(child)` is the current session as data (`id`, `buf`, `job`, `exit_code`, `visible`, `window`,
    `conversation_id`, …);
    `e.agent_info(child)` / `e.wait_for_info(child, check?)` read the agent's info file (by default, wait for the current session's); `e.mode(child)` /
    `e.wait_for_mode(child, mode)` the mode, and `e.normal_mode(child)` leaves Terminal mode with `<C-\><C-n>` and
    waits for `nt`; `e.git_repo(child, rel)` makes another git root under `child.project`;
    `e.process_alive(pid)` and `e.wait_for_exit(child)` (the child Neovim exited; make it quit with
    `child.api.nvim_input()`, not `e.type`) check processes; `e.job_running(child, job)` a session's job (false once
    stopped, though its process may live on: wait for `not e.process_alive(pid)` to see it go), and
    `e.wait_for_agent_exit(child)` waits until duet has handled the exit of the current session's agent (it fails
    without one). `e.setup(child, config)` runs `setup()` again with `config` over the fake agent (per-case
    agent env: `agents = { fake = { env = … } }`), `e.setup_terminal(child, terminal)` with `terminal` options;
    `e.open_agent(child, text, config?)` sets up with the fake agent printing `text`, runs `:Duet` and waits until it
    is ready in Terminal mode; `e.open_claude(child, ready?)` runs `:Duet` in a `{ claude = true }` set and waits
    for the Claude-like fake's input box. `e.wait_watching(child, rel?)` waits until duet's watcher of a project
    directory (default the project) sees changes, before the agent changes a file there (macOS starts watching
    late). `e.numbered(n)` gives the lines `line 1` … `line <n>` for a file.
  - `e.start_bridge(child, opts?)` starts the real bridge (`nvim -l bridge/mcp.lua`) with the child as its editor
    (`opts.address`, `opts.session` for `DUET_SESSION`, `opts.env`; `NVIM = ""` to leave it out), logging to the child's
    duet.log; the case is the agent. `bridge:request(id, method, params?)`, `bridge:notify(method, params?)` and
    `bridge:initialize()` write to its stdin, `bridge:close_stdin()` closes it; `bridge:wait_response(id, ms?)`,
    `bridge:response(id)` and `bridge:responses()` read its stdout (`bridge.lines`, `bridge.stdout` as it came,
    `bridge.stderr`), and `bridge:assert_clean()` fails on a stdout line that is not JSON-RPC; `bridge:wait_exit(ms?)`
    gives its exit code (`bridge.exited_at`, an hrtime). `e.new_set` kills the bridges still running after each case.
    `e.start_hook(child, name?, input?, opts?)` runs the hook bridge (`nvim -l bridge/hook.lua <name>`) the same way,
    with `input` written to its stdin, which it then closes. `e.codex_notify(child, payload, name?)` runs the
    `-c notify=[…]` the Codex-like fake got, as Codex does (the payload's JSON as the last argument, the agent's
    `NVIM`, `DUET_SESSION` and `DUET_LUA_DIR`), and gives its exit code. `e.focus(child, gained)` reports the
    child's focus as a terminal does: a TUI (`nvim --server <child> --remote-ui`, in a pty of the child's size)
    attached on the first call is sent `CSI I` or `CSI O`, and the call waits for the child's FocusGained or
    FocusLost (`nvim_input()` of `<FocusLost>` runs none); `e.new_set` stops the TUI after the case.
  - The child's `jobstart()` returns once the job has run exec: a hangup before that (a stop right after a start) would
    kill the child (`Caught deadly signal 'SIGHUP'`). duet's own stops are safe from it (see `terminal/exec.lua`),
    but a test's other jobs and wipes are not. `opts.exec_wait = false` (to `e.new_set`) leaves `jobstart()` alone,
    for a case about that race (`test_terminal_stop.lua`).
- **Flakes**: no fixed sleeps; every wait polls a condition with a timeout scaled by `$DUET_TEST_TIMEOUT_SCALE` (CI
  sets 3), and a check that nothing happens lets time pass with `h.settle(ms)`, after a wait for what shows the
  trigger was handled where there is one. `tests/test_waits.lua` fails on a `vim.wait()` with no condition or a
  literal timeout and on a `uv.sleep()` anywhere in `tests/`; a line that must keep one (a hung editor a case
  simulates, the fake agent's own process) ends with `-- wait-ok: <why>`. `n_retry` (attempts per case, the first included: 2 means one retry) may be set on e2e sets only.
- **Failure artifacts**: a failed case leaves `screen.txt`, `terminal.txt`, `duet.log`, `notes.txt`, `messages.txt`,
  `record.bin`, `fails.txt` and `state.txt` in `$DUET_E2E_ARTIFACTS/<case>/` (default `.tests/e2e-artifacts/`). CI
  uploads them as the `e2e-artifacts-<os>-<nvim>` artifact. Of a child that crashed (or is blocked at a prompt), only
  `fails.txt`, `record.bin` and `duet.log` have content; `state.txt` says which.

### Manual E2E with tmux

The test suite uses a fake agent. For changes to the terminal, sending, links, mouse clicks or the adapter's screen
heuristics, also run duet against the **real agent CLI** in tmux, where a real TUI draws the screen. Field runs have
found bugs that unit tests and reviews missed.

- **Setup**: a scratch git repo outside this one (in a temp dir), and an init file that loads this checkout:

  ```lua
  vim.opt.rtp:prepend("/path/to/duet.nvim")
  vim.env.DUET_LOG_LEVEL = "debug"
  require("duet").setup({})
  ```

- **Start**: `tmux new-session -d -s duet-e2e -x 200 -y 50 -c <repo> "nvim -n -u <init> --listen <sock>"`. Use `-n`
  and no file argument: the ATTENTION prompt for a swap file left by your own Neovim blocks remote calls. Inside a
  Claude Code session there is nothing to unset: the Claude adapter starts `claude` without the outer session's
  variables (`CLAUDECODE`, `CLAUDE_CODE_SESSION_ID`, …; see its `SESSION_ENV`). A variable it does not know yet would
  still reach the inner `claude`: if its input box's top rule shows the outer session's name, add the variable there.
  For mouse tests, `tmux set -t duet-e2e mouse on` (never `-g`). Open the agent with `nvim --server <sock> --remote-send
  ':Duet<CR>'`.
- **Drive it over `--listen`**: put Lua in script files and run them with `nvim --server <sock> --remote-expr
  "luaeval('dofile(\"<file>\")(_A)', '<arg>')"`. Inline Lua with quotes breaks the shell quoting, and `luaeval()` passes
  its argument as `_A`, not `...`. Write to the agent with `vim.fn.chansend(session.job, …)`. A remote call that hangs
  usually means a hit-enter prompt: look with `tmux capture-pane -p`, then `tmux send-keys Enter`.
- **Read the terminal buffer**, not the pane: `nvim_buf_get_lines(session.buf, …)` over `--listen`. tmux shows Claude
  Code's NBSP (U+00A0, e.g. after `❯` or `⎿`) as a plain space. Match text around it with separate `find`s.
- **Claude Code**: a new scratch repo shows the folder-trust dialog; accept with `\27[B` then `\r`. Print a file
  reference without a model call with bash mode: `!`, then `echo a.lua:2`, then `\r`. `\27[Z` (shift+tab) cycles the
  permission modes.
- **Keys and the mouse**: type keys with `tmux send-keys -t duet-e2e g f`. Inject a click as raw SGR bytes with `tmux
  send-keys -H <hex>`: `\e[<0;<col>;<row>M` presses the left button and `…m` releases it; add 16 for CTRL. Take the
  position from `vim.fn.screenpos()` (1-based). Don't use `send-keys -l` or `paste-buffer`: `paste-buffer` turns ESC
  into a literal `^[`. To see what Neovim read, record `vim.fn.keytrans(typed)` in a `vim.on_key()` callback.
- **Compare with `main`** in the same session, so the difference is the change: load the old module with
  `package.loaded["duet.links"] = dofile(<copy of git show main:…>)`, or delete the mapping the change adds. A facade
  such as `duet.links` copies its sub-modules' functions when it loads: for an old `duet.links.mouse`, set
  `package.loaded["duet.links.mouse"]`, then clear `package.loaded["duet.links"]` so the next `require` reloads it.
- **Logs**: grep `stdpath("log")/duet.log` (with `DUET_LOG_LEVEL=debug`) for timeouts and errors. Messages shown with
  `notify` are in `--remote-expr 'execute("messages")'`.
- **Clean up** with `tmux kill-session -t duet-e2e`.
- **In the PR**, describe the run under "Manual E2E": the agent CLI version, the steps, what you saw, and what `main`
  did with the same steps.

## Releasing

A tag is a release, and the tag is the only version: nothing in the repo holds one (the rockspec is generated, and
`duet.version` reads the install path). `.github/workflows/release.yml` (`Release`) runs on a pushed `v*` tag:

- **Cut a release**: `git tag vX.Y.Z <commit>` on a commit of `main` whose CI ran (CI runs on the last commit of
  each push to `main` only, so tag one of those), then `git push origin vX.Y.Z`.
  The rock `duet.nvim X.Y.Z` is published to luarocks.org
  ([luarocks-tag-release](https://github.com/lumen-oss/luarocks-tag-release): `lua/` as its modules, Neovim's runtime
  directories and `bridge/` copied), then a GitHub Release with generated notes.
- **A pre-release**: `vX.Y.Z-<pre>` (e.g. `v1.2.0-rc.1`) makes a GitHub pre-release only, no rock.
- **The rockspec's description** (#618) is `.github/extra.rockspec`, which both jobs that run the action (LuaRocks,
  Rock (test mode)) pass as its `template`: summary (the GitHub repo's description), the detailed text (plain text,
  blank lines as paragraphs), license, homepage (the docs site), `issues_url`, `maintainer` and the labels `neovim`,
  `ai`, `code-review`. Lux takes the template's `description` table whole, in place of the one the action generates,
  so every field is in the file. luarocks.org fills a module's page from the first rockspec uploaded only and never
  updates it, so a change to the text reaches https://luarocks.org/modules/ksysoev/duet.nvim by hand: paste it from
  that file into the module's Edit form there.
- **The gate** (job Check, `scripts/release.sh`, tested by `tests/test_release.lua`): the tag is `vX.Y.Z` or
  `vX.Y.Z-<pre>` (SemVer: no leading zeros, `<pre>` of `[0-9A-Za-z.-]`; another `v*` tag fails, other tags never
  start the workflow), the commit is on `main` (GitHub's compare: `identical` or `behind`), and a `ci.yml` run on
  `main` for that commit succeeded. While one still runs, Check waits (polls every 30 s, an hour at most); with no run
  after 2 minutes, or only failed ones, it fails, naming why. Only runs of `main`'s own events count (push, schedule,
  dispatch). A completed run passes when it concluded `success`, or else when every job of its latest attempt that
  counts concluded `success` (a skipped one does not): all jobs count but the Neovim nightly cells (a name ending in
  `nvim nightly)`), which are not required checks, so a new required job counts with no edit to the gate. A run that
  passes with failed nightly cells gets a `::warning::` naming them and the run; a counted job that did not succeed
  fails the gate, naming the job and the run. `ci.yml` is unchanged: a nightly failure still turns the run red on
  `main`. Nothing is published before Check passes. The gate catches mistakes, not abuse: a tag runs the workflow and
  script of its own commit, so anyone who can push a tag can change them (tags are not protected). Run a check
  locally with `GH_REPO=ksysoev/duet.nvim sh scripts/release.sh on-main <sha>` (or `ci <full sha>`, `classify
  <tag>`).
- **The secret**: the LuaRocks job runs in the GitHub environment `luarocks`, which holds `LUX_API_KEY` (a
  luarocks.org API key of the rock's owner); no other job sees it. The jobs' permissions are their own (`permissions:
  {}` at the top).
- **Re-running** a release is safe: the action skips a version luarocks.org has, and Publish skips a GitHub Release
  that exists. So re-run a run that failed after the upload (e.g. in the action's test of the published rock): the
  rock is out, the GitHub Release is not yet. A published rock version cannot be replaced: fix forward with the next
  patch version.
- **A PR** that changes the workflow, the script, the template or what the rock ships (`lua/`, `bridge/` and Neovim's
  runtime directories the action copies, `plugin/` and `doc/` among them: the workflow's `paths`, kept in step with its
  `copy_directories`) runs the action's test mode (job `Rock (test mode)`: the rock built as 0.0.0 and installed
  locally, no upload, no secret), since a published rock version cannot be replaced.

## Working on an issue

1. Read #1, this file, and the issue. Check that the dependencies listed in the issue are merged.
2. Branch from `main`: `feat/<issue>-<slug>` (or `fix/…`, `docs/…`, `chore/…`).
3. Keep the PR to the issue's scope. If you find necessary work outside it, note it in the PR, or open a new issue
   instead of expanding the PR.
4. Facts about external tools (Claude Code CLI flags, hook schemas, MCP spec, other agents' CLIs) change often.
   **Verify them against current docs** rather than relying on memory, and link what you used in the PR:
   - Claude Code: https://docs.anthropic.com/en/docs/claude-code/cli-reference, `…/mcp`, `…/hooks`, `…/settings`
   - MCP: https://modelcontextprotocol.io/specification
5. Before opening the PR: `mise run fmt` then `mise run check` pass (it runs `mise run lint`, `mise run test` and
   `mise run test:e2e`), docs are updated, and the acceptance criteria are checked off, each with its test (see
   "Acceptance tests" under Testing).
6. Commits: imperative subject (`Add broker request lifecycle`), body explaining why. Reference the issue in the PR
   (`Closes #N`). No AI attribution trailers or "generated with" lines.

## Don'ts

- Don't write to any agent's global config, or the user's dotfiles.
- Don't block the main loop waiting for the user or a subprocess (the exceptions are listed under "Don't block the
  editor" in Conventions).
- Don't print to stdout from `bridge/*`.
- Don't add hard dependencies on other plugins.
- Don't branch on agent name in core modules.
- Don't change the annotation format away from revdiff compatibility.
