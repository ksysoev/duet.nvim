-- Coverage map of duet's user-facing behaviour: every `:Duet` subcommand, config option
-- (each key of `config.schema`), default terminal key, `{placeholder}`, default prompt
-- template, `:checkhealth duet` section and `<Plug>(duet-…)` mapping, with the case that covers it.
--
-- Each entry has exactly one of:
--   case = "<file>: <name>"  the case that covers it: <file> relative to the repository,
--                            <name> the case's name as the file writes it (for a
--                            parametrized or generated case, the name of its entry). Prefer
--                            an acceptance case in tests/e2e/; a case outside it needs
--                            `note = "lower level because …"`.
--   reason = "…"             why no case covers it.
--
-- The rule: the PR that adds a subcommand, option, key, placeholder, template, health
-- check or <Plug> mapping adds its entry here. tests/e2e/test_coverage.lua fails while one has none, or an
-- entry names something that is gone, or a case that its file does not have.

return {
  -- require("duet.commands").names()
  commands = {
    toggle = {
      case = "tests/e2e/test_terminal.lua: opens on the right, hides with the agent running, shows the same session again",
    },
    open = { case = "tests/e2e/test_terminal.lua: :Duet open starts the agent, and focuses it when it runs" },
    close = { case = "tests/e2e/test_terminal.lua: :Duet close hides the terminal, the agent runs on" },
    restart = { case = "tests/e2e/test_terminal.lua: :Duet restart starts a new session in the same window" },
    info = {
      case = "tests/e2e/test_launch.lua: :Duet info shows the session, its command line with the secret hidden, and its files",
    },
    send = { case = "tests/e2e/test_send.lua: sends the text as one paste, then Enter" },
    ask = { case = "tests/e2e/test_context.lua: shows a picker with the templates and sends the chosen one" },
    history = {
      case = "tests/e2e/test_history.lua: :Duet history lists the documents shown and the saved reviews, newest first, labelled by kind",
    },
    question = {
      case = "tests/e2e/test_ask_user.lua: :Duet question focuses the popup after :Duet open took the focus; its footer says how",
    },
    review = {
      case = "tests/e2e/test_review_session.lua: q sends the header and the annotations in revdiff format, starting the agent, and closes",
    },
    annotate = {
      case = "tests/e2e/test_review_document.lua: :Duet annotate <path> reviews the file: a line, a range and the document, q sends them",
    },
    explain = {
      case = "tests/e2e/test_explain_prompt.lua: :Duet explain the last commit sends one prompt: the protocol and the request",
    },
    note = {
      case = "tests/e2e/test_notes.lua: :Duet note send sends one prompt of the notes, then none is drawn and a second send has none",
    },
  },

  -- require("duet.config").schema
  options = {
    log_level = { case = "tests/e2e/test_core.lua: log_level = 'debug' writes debug lines" },
    agent = { case = "tests/e2e/test_core.lua: :Duet opens the default agent" },
    agents = { case = "tests/e2e/test_terminal.lua: cmd, args and env from setup() start the agent" },
    ["agents.*"] = { case = "tests/e2e/test_terminal.lua: cmd, args and env from setup() start the agent" },
    ["agents.*.cmd"] = { case = "tests/e2e/test_terminal.lua: cmd, args and env from setup() start the agent" },
    ["agents.*.args"] = { case = "tests/e2e/test_terminal.lua: cmd, args and env from setup() start the agent" },
    ["agents.*.env"] = { case = "tests/e2e/test_terminal.lua: cmd, args and env from setup() start the agent" },
    tool_timeout_ms = { case = "tests/e2e/test_launch.lua: a timeout and a prompt of the user's" },
    system_prompt = { case = "tests/e2e/test_launch.lua: system_prompt = false" },
    skills = { case = "tests/e2e/test_launch.lua: skills = false gives no plugin" },
    terminal = { reason = "a table of the terminal.* options, each listed here" },
    ["terminal.layout"] = { case = "tests/e2e/test_terminal_layout.lua: bottom, default" },
    ["terminal.float"] = { reason = "a table of the terminal.float.* options, each listed here" },
    ["terminal.float.width"] = { case = "tests/e2e/test_terminal_layout.lua: an absolute size" },
    ["terminal.float.height"] = { case = "tests/e2e/test_terminal_layout.lua: an absolute size" },
    ["terminal.float.border"] = { case = "tests/e2e/test_terminal_layout.lua: a single border" },
    ["terminal.split"] = { reason = "a table of the terminal.split.* options, each listed here" },
    ["terminal.split.width"] = { case = "tests/e2e/test_terminal_layout.lua: right, an absolute width" },
    ["terminal.split.height"] = { case = "tests/e2e/test_terminal_layout.lua: bottom, an absolute height" },
    ["terminal.split.min_code_width"] = {
      case = "tests/test_terminal_session_layout.lua: min_code_width = 0",
      note = "lower level because the e2e cases use the default; setting it is checked in-process",
    },
    ["terminal.split.min_code_height"] = {
      case = "tests/test_terminal_session_layout.lua: a hand size survives lines being taken",
      note = "lower level because the e2e cases use the default; setting it is checked in-process",
    },
    ["terminal.close_on_exit"] = { case = "tests/e2e/test_terminal_exit.lua: closes or keeps the terminal" },
    ["terminal.auto_insert"] = {
      case = "tests/e2e/test_terminal_exit.lua: off: Normal mode when the terminal opens and when its window is entered",
    },
    ["terminal.keys"] = { case = "tests/e2e/test_terminal_exit.lua: a key mapped to hide hides the terminal" },
    ["terminal.keys.*"] = {
      case = "tests/e2e/test_terminal_exit.lua: an action set to false leaves the key to the agent",
    },
    links = { reason = "a table of the links.* options, each listed here" },
    ["links.highlight"] = { case = "tests/e2e/test_links.lua: %s: links in new output are underlined, or not" },
    ["links.debounce_ms"] = {
      case = "tests/test_links.lua: highlights links while output keeps coming",
      note = "lower level because it times the highlighter against output, which e2e waits would make slow",
    },
    ["links.replace_filetypes"] = {
      case = "tests/e2e/test_links_window.lua: listed in links.replace_filetypes is replaced (#46)",
    },
    watch = { reason = "a table of the watch.* options, each listed here" },
    ["watch.enabled"] = { case = "tests/e2e/test_watch.lua: nothing is reloaded and 'autoread' is left alone" },
    ["watch.debounce_ms"] = {
      case = "tests/test_watch.lua: a burst of writes is checked once",
      note = "lower level because it counts the checks of a burst of writes, which only the module can see",
    },
    ["watch.autoread"] = { case = "tests/e2e/test_watch.lua: 'autoread' is left alone" },
    send = { reason = "a table of the send.* options, each listed here" },
    ["send.submit_delay_ms"] = {
      case = "tests/e2e/test_send.lua: Enter comes no earlier than submit_delay_ms after the send",
    },
    ["send.ready_timeout_ms"] = {
      case = "tests/e2e/test_send.lua: the send fails after ready_timeout_ms; the queued sends are dropped with one message",
    },
    ["send.on_ready_timeout"] = {
      case = "tests/e2e/test_claude.lua: delivers the sends to an agent whose screen never reads ready",
    },
    prompts = { case = "tests/e2e/test_context.lua: adds a template that :Duet ask <name> sends" },
    ["prompts.*"] = { case = "tests/e2e/test_context.lua: false removes a default from the picker and the completion" },
    show = { reason = "a table of the show.* options, each listed here" },
    ["show.layout"] = {
      case = "tests/e2e/test_show.lua: show.layout = 'float': the document floats with its title and takes the focus",
    },
    ["show.float"] = { reason = "a table of the show.float.* options, each listed here" },
    ["show.float.width"] = {
      case = "tests/e2e/test_show.lua: show.layout = 'float': the document floats with its title and takes the focus",
    },
    ["show.float.height"] = {
      case = "tests/e2e/test_show.lua: show.layout = 'float': the document floats with its title and takes the focus",
    },
    ["show.float.border"] = {
      case = "tests/e2e/test_show.lua: show.layout = 'float': the document floats with its title and takes the focus",
    },
    review = { reason = "a table of the review.* options, each listed here" },
    ["review.worktree_buffer"] = {
      case = "tests/e2e/test_review.lua: the new side of a worktree file, %s",
    },
    ["review.icons"] = {
      case = "tests/e2e/test_review_icons.lua: review.icons = false: the panel without icons",
    },
    ["review.annotation_sign"] = {
      case = "tests/e2e/test_review_annotate.lua: review.annotation_sign sets the sign",
    },
    ["review.header"] = {
      case = "tests/e2e/test_review_session.lua: review.header = '' sends the annotations only",
    },
    ["review.key_guard_ms"] = {
      case = "tests/e2e/test_request_review.lua: key_guard_ms: keys typed right after the review took the focus from the terminal are ignored",
    },
    ["review.questions"] = { reason = "a table of the review.questions.* options, each listed here" },
    ["review.questions.contains"] = {
      case = "tests/e2e/test_review_annotate.lua: review.questions sets the question sign and rules",
    },
    ["review.questions.starts_with"] = {
      case = "tests/e2e/test_review_session.lua: the rules and instructions are the options'",
    },
    ["review.questions.sign"] = {
      case = "tests/e2e/test_review_annotate.lua: review.questions sets the question sign and rules",
    },
    ["review.questions.instructions"] = {
      case = "tests/e2e/test_review_session.lua: '' sends questions as the other annotations",
    },
    ["review.explain"] = { reason = "a table of the review.explain.* options, each listed here" },
    ["review.explain.next_step"] = {
      case = "tests/e2e/test_explain.lua: the step key options change the keys",
    },
    ["review.explain.sign"] = {
      case = "tests/e2e/test_explain.lua: review.explain.sign sets the markers' sign",
    },
    ["review.explain.markdown"] = {
      case = "tests/e2e/test_explain_markdown.lua: review.explain.markdown = false: the note as written, in DuetExplainNote only",
    },
    ["review.explain.prev_step"] = {
      case = "tests/e2e/test_explain.lua: the step key options change the keys",
    },
    ["review.explain.next_group"] = {
      case = "tests/e2e/test_explain_groups.lua: the group key options change the keys",
    },
    ["review.explain.prev_group"] = {
      case = "tests/e2e/test_explain_groups.lua: the group key options change the keys",
    },
    ["review.explain.mark_group"] = {
      case = "tests/e2e/test_explain_groups.lua: the group key options change the keys",
    },
    plan = { reason = "a table of the plan.* options, each listed here" },
    ["plan.enabled"] = {
      case = "tests/e2e/test_plan.lua: :Duet gives Claude the plan hook: hook.lua plan_review, plan.timeout; none with plan.enabled = false",
    },
    ["plan.approve"] = {
      case = "tests/e2e/test_plan.lua: plan hook: plan.approve = 'allow' makes a clean q allow",
    },
    ["plan.timeout"] = {
      case = "tests/e2e/test_plan.lua: :Duet gives Claude the plan hook: hook.lua plan_review, plan.timeout; none with plan.enabled = false",
    },
    placeholders = { reason = "a table of the placeholders.* options, each listed here" },
    ["placeholders.enabled"] = {
      case = "tests/e2e/test_placeholders.lua: placeholders.enabled = false gives no prompt hook; the status hook stays",
    },
    ask = { reason = "a table of the ask.* options, each listed here" },
    ["ask.enabled"] = {
      case = "tests/e2e/test_ask_user.lua: with ask.enabled = false the call is refused with a message",
    },
    ["ask.timeout"] = {
      case = "tests/e2e/test_ask_hook.lua: :Duet gives Claude the question hook: hook.lua ask_user, ask.timeout; none with ask.enabled = false",
    },
    history = { reason = "a table of the history.* options, each listed here" },
    ["history.enabled"] = { case = "tests/e2e/test_history.lua: q sends the annotations and saves nothing" },
    ["history.keep_days"] = {
      case = "tests/e2e/test_history.lua: a saved review prunes files older than history.keep_days and keeps newer ones",
    },
    notes = { reason = "a table of the notes.* options, each listed here" },
    ["notes.stale_sign"] = {
      case = "tests/e2e/test_notes.lua: notes.stale_sign sets the sign of a stale note",
    },
    status = { reason = "a table of the status.* options, each listed here" },
    ["status.screen_check_ms"] = {
      case = "tests/e2e/test_status.lua: status.screen_check_ms: the screen is read at that interval while busy",
    },
    diagrams = { reason = "a table of the diagrams.* options, each listed here" },
    ["diagrams.cmd"] = {
      case = "tests/e2e/test_diagrams.lua: diagrams.cmd: its command renders, a renderer on PATH not run; :checkhealth duet names it",
    },
    ["diagrams.timeout_ms"] = {
      case = "tests/e2e/test_diagrams.lua: diagrams.timeout_ms: a renderer that takes longer is stopped, nil and why, no notification",
    },
    title = { reason = "a table of the title.* options, each listed here" },
    ["title.enabled"] = {
      case = "tests/e2e/test_title.lua: busy, needs you and done show their icon and the agent's task",
    },
    ["title.width"] = {
      case = "tests/e2e/test_title.lua: a custom icon; the task cut with … to title.width, the icon's two cells counted",
    },
    ["title.icons"] = {
      case = "tests/e2e/test_title.lua: a custom icon; the task cut with … to title.width, the icon's two cells counted",
    },
    ["title.icons.needs_you"] = {
      case = "tests/e2e/test_title.lua: busy, needs you and done show their icon and the agent's task",
    },
    ["title.icons.done"] = {
      case = "tests/e2e/test_title.lua: busy, needs you and done show their icon and the agent's task",
    },
    ["title.icons.busy"] = {
      case = "tests/e2e/test_title.lua: busy, needs you and done show their icon and the agent's task",
    },
    ["title.icons.idle"] = {
      case = "tests/e2e/test_title.lua: a done shown while Neovim has no focus shows done; idle once it has focus again",
    },
    ["title.icons.running"] = {
      case = "tests/e2e/test_title.lua: an agent that sets no title: the agent and the project folder",
    },
    ["title.icons.exited"] = {
      case = "tests/test_title.lua: the agent's title with each status's icon; the user's options put back",
      note = "lower level because the e2e fakes exit only through a command the title cases do not need; a fake agent that exits is in-process",
    },
    ["title.icons.starting"] = {
      case = "tests/test_title.lua: a session the agent has not made ready yet shows the starting icon",
      note = "lower level because the e2e fakes are ready at once; a fake whose screen is not ready is in-process",
    },
  },

  -- require("duet.config").defaults.terminal.keys
  keys = {
    ["<C-q>"] = { case = "tests/e2e/test_terminal_exit.lua: <C-q> leaves Terminal mode" },
    gf = { case = "tests/e2e/test_links.lua: opens %s at its line and column" },
    ["<CR>"] = { case = "tests/e2e/test_links.lua: <CR> opens the link under the cursor" },
    ["]l"] = { case = "tests/e2e/test_links.lua: ]l and [l move between links, with a count, past a missing file" },
    ["[l"] = { case = "tests/e2e/test_links.lua: ]l and [l move between links, with a count, past a missing file" },
    ["<C-LeftMouse>"] = { case = "tests/e2e/test_links_mouse.lua: on a link opens it from Terminal mode" },
  },

  -- require("duet.context").names(), the built-in providers
  placeholders = {
    file = { case = "tests/e2e/test_context.lua: render in a sent prompt" },
    this = { case = "tests/e2e/test_context.lua: render in a sent prompt" },
    selection = { case = "tests/e2e/test_context.lua: render in a sent prompt" },
    diagnostics = { case = "tests/e2e/test_context.lua: render in a sent prompt" },
    diagnostics_all = { case = "tests/e2e/test_context.lua: render in a sent prompt" },
    quickfix = { case = "tests/e2e/test_context.lua: render in a sent prompt" },
    buffers = { case = "tests/e2e/test_context.lua: render in a sent prompt" },
    ["function"] = {
      case = "tests/e2e/test_context_code.lua: sends a reference to the lines of the function at the cursor",
    },
    class = { case = "tests/e2e/test_context_code.lua: sends a reference to the lines of the struct at the cursor" },
    diff = { case = "tests/e2e/test_context_code.lua: of a modified tracked file is its git diff hunk" },
    visible = {
      case = "tests/e2e/test_context_code.lua: sends the window's visible lines as {selection} sends a range",
    },
  },

  -- require("duet.config").defaults.prompts
  templates = {
    critique = { case = "tests/e2e/test_context.lua: a name sends that default template" },
    explain = { case = "tests/e2e/test_context.lua: a name sends that default template" },
    fix = { case = "tests/e2e/test_context.lua: a name sends that default template" },
  },

  -- The sections `:checkhealth duet` starts (require("duet.health").check())
  health = {
    duet = { case = "tests/e2e/test_core.lua: :checkhealth duet reports the core, the links and the agent" },
    agents = { case = "tests/e2e/test_core.lua: :checkhealth duet reports a missing agent command as an error" },
    links = { case = "tests/e2e/test_links.lua: with 'mouse' set to %q" },
    watch = { case = "tests/e2e/test_watch.lua: shows the mode and how many directories are watched" },
    diagrams = {
      case = "tests/e2e/test_diagrams.lua: :checkhealth duet: no renderer, a warning with how to install one",
    },
    review = {
      case = "tests/e2e/test_review_icons.lua: :checkhealth duet names the panel's icon provider, none, or off",
    },
  },

  -- The <Plug>(duet-…) mappings plugin/duet.lua defines, in any mode
  plugs = {
    ["<Plug>(duet-toggle)"] = { case = "tests/e2e/test_plug.lua: runs its command" },
    ["<Plug>(duet-open)"] = { case = "tests/e2e/test_plug.lua: runs its command" },
    ["<Plug>(duet-close)"] = { case = "tests/e2e/test_plug.lua: runs its command" },
    ["<Plug>(duet-restart)"] = { case = "tests/e2e/test_plug.lua: runs its command" },
    ["<Plug>(duet-send)"] = { case = "tests/e2e/test_plug.lua: runs its command" },
    ["<Plug>(duet-send-selection)"] = {
      case = "tests/e2e/test_plug.lua: prefills the input with {selection} and sends the exact selected text",
    },
    ["<Plug>(duet-ask)"] = { case = "tests/e2e/test_plug.lua: runs its command" },
    ["<Plug>(duet-review)"] = { case = "tests/e2e/test_plug.lua: runs its command" },
    ["<Plug>(duet-annotate)"] = { case = "tests/e2e/test_plug.lua: runs its command" },
    ["<Plug>(duet-explain)"] = { case = "tests/e2e/test_plug.lua: runs its command" },
    ["<Plug>(duet-history)"] = { case = "tests/e2e/test_plug.lua: runs its command" },
    ["<Plug>(duet-question)"] = { case = "tests/e2e/test_plug.lua: runs its command" },
    ["<Plug>(duet-note-add)"] = {
      case = "tests/e2e/test_notes.lua: <Plug>(duet-note-add) on a line and on a Visual range of two files adds two notes, each drawn",
    },
    ["<Plug>(duet-note-file)"] = { case = "tests/e2e/test_plug.lua: runs its command" },
    ["<Plug>(duet-note-edit)"] = { case = "tests/e2e/test_plug.lua: runs its command" },
    ["<Plug>(duet-note-delete)"] = { case = "tests/e2e/test_plug.lua: runs its command" },
    ["<Plug>(duet-note-next)"] = {
      case = "tests/e2e/test_notes.lua: <Plug>(duet-note-next) goes to the next note across files and wraps to the first with a message",
    },
    ["<Plug>(duet-note-prev)"] = {
      case = "tests/e2e/test_notes.lua: <Plug>(duet-note-prev) goes back across files and wraps to the last with a message",
    },
    ["<Plug>(duet-note-toggle)"] = {
      case = "tests/e2e/test_notes.lua: :Duet note toggle hides the comments in every window and keeps the signs, also in a file opened later",
    },
    ["<Plug>(duet-send-op)"] = {
      case = "tests/e2e/test_context_code.lua: over ip asks with {selection} of the paragraph, and . repeats it on the next one",
    },
  },
}
