# lua/duet/review/AGENTS.md

The review: a tab that shows changes (or a document) and lets the user annotate them, and what becomes of the
annotations (a prompt to the agent, or the answer to an agent that waits). Read the root `AGENTS.md` (architecture,
conventions) and `lua/duet/AGENTS.md` (the broker) first; this file holds the rules of this directory. The fields and
methods are in each module's LuaLS annotations and header: read them before you change one.

## Module map

Paths are relative to `lua/duet/review/`. `tests/test_doc.lua` checks them as it checks the root's map.

```
session.lua                -- the review session: a view, what becomes of its annotations, :Duet review and annotate
ui.lua                     -- the view (internal to session.lua): the review tab; the source and renderer classes
source.lua                 -- the git source: ranges → files and the contents of both sides (git plumbing, no UI)
document.lua               -- a document to review, as a source: one file, the title, no old side
args.lua                   -- :Duet review arguments → a source spec, the smart default (pure)
store.lua                  -- the annotation model, saved as JSON in stdpath("state"), merged with other editors'
store/merge.lua            -- three-way merge of two editors' annotations by uid (pure)
format.lua                 -- the revdiff annotation format: format, parse, questions (pure)
annotate.lua               -- annotations in a view: add, edit, delete, navigate; signs, virtual lines, anchors
diff.lua                   -- hunks of two versions, a window line → side and line, across (pure)
pad.lua                    -- blank virtual lines that keep the two diff windows in line; the filler layer
render/native.lua          -- the native renderer (diff mode), the default
render/document.lua        -- the document renderer: one read-only window
panel.lua                  -- the file panel: the state line and an outline, drawn from the view's model
header.lua                 -- the header window of a review without a panel
icons.lua                  -- the file list's icons from an icon plugin, when one is there
keys.lua                   -- the review's keys: one table of data, read by the view, the session and config
overlay.lua                -- the view's keys on buffers not its own (the file's own buffer), theirs put back
markdown.lua               -- inline markdown of a short text drawn as virtual lines; fenced blocks
deliver.lua                -- the send path of annotations to an agent: the prompt, the order, the restore
waiting.lua                -- a review an agent waits on: one per agent session, answered once
conversation.lua           -- the side conversation `c` opens: its prompts, its side session
explain.lua                -- an explanation over a review session: outline, description, step and group keys
explain/model.lua          -- an explanation's model: parse, check against the diff, outline, notes (pure)
explain/markers.lua        -- an explanation's step markers: signs and notes as virtual lines, padded, scrolled
explain/page.lua           -- an explanation's page: the overview or a text step, drawn in the diff area
explain/compose.lua        -- a page's lines: the text wrapped, its diagrams in place (pure)
explain/prompt.lua         -- the explain protocol: MCP prompt, :Duet explain, the skill (pure)
```

## Rules

### Source

- **A source is read through `duet.review.SourceLike`'s methods only** (`ui.lua`). The view and the session read no
  other field (no mode, refs, filter or side kind), so a document review is another source (`document.lua`), not a
  branch. No public API takes a source.
- **`scope()` names the annotation store** (`store.key(root, scope)`): keep git's scope byte-identical, or saved
  annotations are lost. Context files are listed after the changes and are not part of the scope.
- Callbacks run on the main loop, on a later turn. Optional methods have a default (see the class).

Details: `ui.lua` (the class), `source.lua`, `document.lua`.

### Renderer

- **Chosen only by the session's `renderer` option.** Diffs are always the native renderer's; a document review
  gives `render/document.lua`'s.
- **Annotations must not depend on which renderer is in use.** The renderer says where a row is
  (`location_at`), the annotator draws.
- A factory and `open()` may throw: the view calls them under `pcall`.
- A file shown alone (a context or added file in the new window, a deleted one in the old) leaves the other window
  out of `windows()`; `goto` goes to the one window for any side. An owner's page (`View:show_page()`) is shown so
  too, with no file `shown`.

Details: `ui.lua` (`duet.Renderer`), `render/native.lua`.

### Annotator and pads

- **The annotator works on a `duet.review.AnnotateTarget`** the view gives, never on the renderer or `ui.lua`, so
  any view can reuse it. A "-" annotation is drawn only when there is an old window.
- **Neovim lines up a diff's windows by lines and filler only.** Each owner of virtual lines in the diff (the
  annotator, an explanation's markers) pads the other window with a `Pad` of its own (`pad.lua`), placed with the
  view's `across()`; the pads of two owners add up. Blank rows facing a note go into the note's own mark, after its
  text, through the annotator's `fit` (`view:fit()` for the other owners: Neovim does not keep two marks at one place
  in the order they were made), each tagged with its pad, so one pad's `fit` or `clear` touches only its own rows.
- **A block of lines facing filler lines is the view's filler layer's** (`view:layer()`): Neovim draws virtual lines
  before a gap's filler, so a pad leaves those gaps to the layer. A pad draws nothing above the first line (diff
  mode's `'topfill'`); the explanation's markers draw their own lines there (`explain/markers.lua`).

Details: `annotate.lua`, `pad.lua` (header: the pad and the layer).

### View and review session

- **The view is internal**: the review session (`session.lua`) is its one owner, and no public API opens one.
  `ui.open()` without `store` and without `store_error` throws. The view maps no close key: the owner gives `q`.
- **Owners reach the annotations only through the view's methods** (`view:annotations()`,
  `view:clear_annotations()`, `view:restore_annotations()`, …), never `view.store` or `view.annotator`.
- **`on_submit` is the one decider** of what becomes of the annotations. It returns true or `nil, err`; on an error
  they stay in the store (and on `O` the view stays). Once it takes them, only those handed over are removed
  (`Store:clear(handed)`: one another editor saved meanwhile stays) and every view of the store is drawn again.
- **`q` closes the view first**, then calls `on_submit`; `Q` closes it before the store is cleared (confirmed when
  there are annotations); `O` hands them over and keeps the view open.
- **Owners hear the rest through events** (`session:on()`): `handed`, `discarded`, `closed`, `shown`, `relined`,
  `ended`. Each listener runs under `pcall`, in the order added; `off()` stops it at once, also during an emit.
  `ended` comes however the view went, after `closed`; on `q` and `Q` it comes before `handed` and `discarded`, as the
  view closes first. `closed` (no `q` or `Q`) never comes when `new()` fails. `relined` comes after the annotator has
  padded again: the view owns its triggers. The review history is one listener (`handed`, `discarded`).
- **One view per annotation store with `exclusive`.** `ui.conflict()` is asked first, so a waited review fails,
  telling the user, before it closes or supersedes an earlier review or leaves Terminal mode. A superseded view
  stands in no one's way.
- **Every review key but the panel's `<CR>` works on the file's own buffer** too (the panel's `f F r` only in a view
  with a panel): those Vim uses there after `<LocalLeader>`, the others as typed. `keys.lua` is the one table of the
  keys; the overlay puts the buffer's own mappings back.
- `:Duet review` and `:Duet annotate` ask to resume saved annotations; the agent's reviews never ask.

Details: `session.lua` (`duet.review.SessionOpts`, `SessionEvent`), `ui.lua` (`ViewOpts`, `View`), `keys.lua`.

### Waiting review

- **One review an agent waits on per agent session**, across owners (`request_review`, `review_document`,
  `explain`, the hook `plan_review`). The owner parses its arguments and resolves what to review; `waiting.lua`
  owns the state and answers the request **exactly once**, with the owner's answers (a tool's text or a hook's
  result).
- **A waiting agent is always answered**: the review answers on `discarded` and `closed` too, until the agent no
  longer waits.
- Once the agent stops waiting (a cancel, a timeout, an `O` that handed annotations over, a bridge gone), the review
  is no longer exclusive and `q` sends a prompt to the session that asked only (gone: the send fails, the
  annotations stay). That session's next review closes it, or supersedes one that cannot close.

Details: `waiting.lua` (`WaitingOpts`, `WaitingAnswers`), `deliver.lua`.

### Side conversation

- `c` is mapped in a review opened with `side_conversation` (`waiting.lua` gives it to every agent's review; the
  user's reviews pass it themselves). The session is the review's
  (`terminal.start_side()`): one per review, stopped on `ended`, with duet's review tools and plan hook off, read-only,
  and a fork of the main session when it can be (its first prompt then differs: `fork_intro()`).
- A question is not an annotation: it never enters the store. Its place and lines come from the annotator
  (`View:ask()`), so it names a place as an annotation does.
- **What else the agent needs comes through the seams, never a branch on the kind of review**: the outline's `about`
  (an explanation's step, or a text without a place), the source's `whole_text()` (a document: its file is named, or a
  copy in the side session's run dir) and `side_description` (when `description` is worded for the user).

### Annotation format

revdiff-compatible (`format.lua`):

```
## path/file.go (file-level)
## path/file.go:43 (+)        -- added line, new-file numbering
## path/file.go:43-67 (+)     -- range
## path/file.go:18 (-)        -- removed line, old-file numbering
```

Each header is followed by the comment body. Body lines that start with `## ` get a leading space. **Never change
the format away from revdiff compatibility**: the output stays byte-identical to revdiff's (`format.parse` round-trips
it); check revdiff's source when unsure.

### Questions

- An annotation is a question when `format.is_question(text, config.review.questions)` (revdiff's rule).
- A hand-over with a question gets `review.questions.instructions` and a blank line before the revdiff text, once;
  the revdiff text stays byte-identical. Prompts get it through `deliver.review_prompt()` (only for an agent with
  `capabilities.mcp`), the tools' answers through `deliver.with_questions()`. A `read_only` explanation has its own
  instructions instead (answer every annotation with `show`, never edit the code or post anything); the plan hook's
  deny reason never has them.

### Explanation

- **An explanation is an owner like any other**: it reaches the review through the session's events and the view's
  methods only, and its markers reach it only through the target they are given.
- Its keys (`review.explain`) are read when it opens, through `config.explain_keys()`, which leaves out a
  key that clashes.
- **One protocol** (`explain/prompt.lua`) covers the agent's own changes and changes that are not its own (a
  pull request, a teammate's branch): those it walks through with the tool's `read_only`, whose answers ask it to
  answer the annotations, never to edit or post. The history saves the flag, so a resend words them the same way.

Details: `explain.lua` (header), `explain/markers.lua`, `explain/model.lua`.

## Testing

- Unit and integration: `tests/test_review_*.lua` and `tests/test_explain_*.lua`; a view without a session:
  `_G.open_view` (`tests/review_ui_helpers.lua`). Acceptance: `tests/e2e/test_review*.lua`, `tests/e2e/test_explain*.lua`,
  `tests/e2e/test_request_review.lua`, `tests/e2e/test_plan.lua`.
