---@brief Configuration: defaults, schema validation, merge and access.
--- Every option has an entry in `schema` (the source of truth for allowed keys) and,
--- when it has one, a default in `defaults`. The explanation's keys are checked against the
--- review's, and its errors name the leaders as they are now. See |duet-config|.

local M = {}

---@class duet.Config
---@field log_level string|integer log level name or vim.log.levels number
---@field agent string name of the default agent adapter
---@field agents table<string, table> per-agent overrides, keyed by agent name
---@field tool_timeout_ms integer how long the agent waits for a duet tool call, in ms
---@field system_prompt? string|false the system prompt: a string replaces the built-in one, false sends none
---@field skills boolean give the agent duet's skills (an adapter with capabilities.skills)
---@field terminal table agent terminal options
---@field send table options for sending text to the agent
---@field prompts table<string, string|false> prompt templates for :Duet ask, by name
---@field links table file links in agent output
---@field watch table reloading buffers when files change on disk
---@field show table documents the agent shows
---@field review table review options
---@field plan table plan review options
---@field placeholders table placeholders typed in the agent's prompt
---@field ask table the agent's questions (the tool ask_user, the hook ask_user)
---@field history table review history options
---@field notes table notes options
---@field status table agent status options
---@field title table the terminal title: the agent status and task
---@field diagrams table Mermaid diagrams rendered to text by an external CLI

---@type duet.Config
M.defaults = {
  log_level = "warn",
  agent = "claude",
  agents = {},
  -- An hour: a tool call can wait for the user, e.g. for a review.
  tool_timeout_ms = 3600000,
  skills = true,
  terminal = {
    layout = "right",
    float = { width = 0.9, height = 0.9, border = "rounded" },
    split = { width = 80, height = 0.4, min_code_width = 20, min_code_height = 5 },
    close_on_exit = "success",
    auto_insert = true,
    -- Each action's default keys: <C-q>, gf, <CR>, ]l, [l and <C-LeftMouse> (see
    -- duet.terminal.keys).
    keys = require("duet.terminal.keys").defaults(),
  },
  send = {
    submit_delay_ms = 100,
    ready_timeout_ms = 10000,
    on_ready_timeout = "fail",
  },
  links = {
    highlight = false,
    debounce_ms = 100,
    replace_filetypes = { "snacks_dashboard", "alpha", "dashboard", "ministarter", "startify" },
  },
  watch = {
    enabled = true,
    debounce_ms = 100,
    autoread = true,
  },
  prompts = {
    critique = "Review {file}",
    explain = "Explain {this}",
    fix = "Fix {diagnostics}",
  },
  show = {
    layout = "split",
    float = { width = 0.8, height = 0.8, border = "rounded" },
  },
  review = {
    worktree_buffer = true,
    icons = true,
    annotation_sign = "", -- U+EA6B nf-cod-comment
    header = "Please address these review comments. Line refs: (+) new file, (-) old file, ( ) unchanged or document line.",
    key_guard_ms = 1000,
    -- Annotations that ask instead of instruct (revdiff's rule).
    questions = {
      contains = { "??" },
      starts_with = { "explain", "remind", "describe", "what is", "what are", "how does", "how do", "clarify" },
      sign = "", -- U+EB32 nf-cod-question
      instructions = "Some annotations below are questions, not change requests. First answer every question: call "
        .. "`show` once with a markdown document, one section per question, each headed by the place it refers to "
        .. "(file:line, or the file). Then apply the change requests.",
    },
    -- An explanation (the explain tool): the keys to the next and the previous step, to the
    -- next and the previous group and to mark a group reviewed, and the sign of each step's
    -- marker in the diff.
    explain = {
      next_step = "]s",
      prev_step = "[s",
      next_group = "]g",
      prev_group = "[g",
      mark_group = "gR",
      sign = "", -- U+EB70 nf-cod-triangle_right
      -- Draw the inline markdown of the current step's note and a group's summary in the diff
      -- (bold, italic, code, strikethrough, a link's label), the markers hidden.
      markdown = true,
    },
  },
  plan = {
    enabled = true,
    approve = "prompt",
    -- In seconds: how long the agent waits for the plan review (its hook timeout).
    timeout = 3600,
  },
  placeholders = {
    enabled = true,
  },
  ask = {
    enabled = true,
    -- In seconds: how long the agent waits for an answer of its own question tool (its hook timeout).
    timeout = 3600,
  },
  history = {
    enabled = true,
    -- In days: older history files are removed (0: never).
    keep_days = 30,
  },
  notes = {
    -- The sign of a note whose lines are gone from its file.
    stale_sign = "", -- U+EA6C nf-cod-warning
  },
  status = {
    -- In ms: how often the screen is read while the status is busy or needs you.
    screen_check_ms = 2000,
  },
  -- Off by default: duet then never sets 'title' or 'titlestring'.
  title = {
    enabled = false,
    -- In display cells: the icon, a space and the task.
    width = 30,
    -- Nerd Font glyphs, by status (see |duet-title|).
    icons = {
      needs_you = "", -- U+F256 nf-fa-hand
      done = "", -- U+F058 nf-fa-check_circle
      exited = "", -- U+F057 nf-fa-times_circle
      busy = "", -- U+F252 nf-fa-hourglass_half
      idle = "󰒲", -- U+F04B2 nf-md-sleep
      running = "󰚩", -- U+F06A9 nf-md-robot
      starting = "", -- U+F135 nf-fa-rocket
    },
  },
  -- diagrams.cmd has no default: unset, the first of mmdflux and mermaid-ascii on PATH.
  diagrams = {
    timeout_ms = 5000,
  },
}

---@alias duet.config.Validator string|string[]|fun(v: any): boolean, string?

---@class duet.config.SchemaEntry
---@field type duet.config.Validator passed to vim.validate
---@field optional? boolean the value may be nil (the option has no default)
---@field open? boolean keys below this path are user-defined and not reported as unknown
---@field desc? string|fun(): string what the option takes, for the validation error; a function is called when the error needs it

local function validate_level(v)
  return require("duet.log").parse_level(v) ~= nil
end

local function is_string_list(v)
  if type(v) ~= "table" or not vim.islist(v) then
    return false
  end
  for _, item in ipairs(v) do
    if type(item) ~= "string" then
      return false
    end
  end
  return true
end

local function validate_cmd(v)
  return is_string_list(v) and #v > 0
end

local function validate_string_map(v)
  if type(v) ~= "table" then
    return false
  end
  for key, value in pairs(v) do
    if type(key) ~= "string" or type(value) ~= "string" then
      return false
    end
  end
  return true
end

-- A sign: a string of 1 or 2 display cells, without control characters.
local function validate_sign(v)
  if type(v) ~= "string" or v:find("[%c]") then
    return false
  end
  local width = vim.fn.strdisplaywidth(v)
  return width >= 1 and width <= 2
end

-- An icon of the terminal title: a string without control characters ("": none).
local function validate_icon(v)
  return type(v) == "string" and not v:find("[%c]")
end

local function one_of(values)
  return function(v)
    return vim.tbl_contains(values, v)
  end
end

local function validate_size(v)
  return type(v) == "number" and v > 0
end

-- A key to map: a non-empty string without blanks.
local function validate_key(v)
  return type(v) == "string" and v ~= "" and not v:find("%s")
end

local function validate_count(v)
  return type(v) == "number" and v >= 0 and v < math.huge and v == math.floor(v)
end

-- Border names differ between Neovim versions, so any string passes here; nvim_open_win
-- reports an unknown name when the terminal opens. A list must have 1, 2, 4 or 8 parts.
local function validate_border(v)
  if type(v) == "string" then
    return true
  end
  return is_string_list(v) and vim.tbl_contains({ 1, 2, 4, 8 }, #v)
end

-- The actions live in duet.terminal.keys, read at call time: an action added there is
-- accepted and listed in the error.
local function validate_key_action(v)
  return require("duet.terminal.keys").valid(v)
end

---Schema keyed by dotted path. A `*` segment matches any key, e.g. "agents.*.cmd".
---@type table<string, duet.config.SchemaEntry>
M.schema = {
  log_level = {
    type = validate_level,
    desc = 'one of "trace", "debug", "info", "warn", "error", "off", or a vim.log.levels number',
  },
  agent = { type = "string" },
  agents = { type = "table", open = true },
  ["agents.*"] = { type = "table" },
  ["agents.*.cmd"] = { type = validate_cmd, desc = "non-empty list of strings" },
  ["agents.*.args"] = { type = is_string_list, desc = "list of strings" },
  ["agents.*.env"] = { type = validate_string_map, desc = "table of string to string" },
  tool_timeout_ms = {
    -- At most 2^31 - 1, the largest timer delay agents (e.g. Node's setTimeout) take.
    type = function(v)
      return validate_count(v) and v > 0 and v <= 2147483647
    end,
    desc = "positive integer up to 2147483647",
  },
  system_prompt = {
    type = function(v)
      return type(v) == "string" or v == false
    end,
    optional = true,
    desc = "string or false",
  },
  skills = { type = "boolean" },
  terminal = { type = "table" },
  ["terminal.layout"] = {
    type = one_of({ "float", "right", "left", "bottom" }),
    desc = '"float", "right", "left" or "bottom"',
  },
  ["terminal.float"] = { type = "table" },
  ["terminal.float.width"] = { type = validate_size, desc = "positive number" },
  ["terminal.float.height"] = { type = validate_size, desc = "positive number" },
  ["terminal.float.border"] = { type = validate_border, desc = "border name or list of 1, 2, 4 or 8 strings" },
  ["terminal.split"] = { type = "table" },
  ["terminal.split.width"] = { type = validate_size, desc = "positive number" },
  ["terminal.split.height"] = { type = validate_size, desc = "positive number" },
  ["terminal.split.min_code_width"] = { type = validate_count, desc = "non-negative integer" },
  ["terminal.split.min_code_height"] = { type = validate_count, desc = "non-negative integer" },
  ["terminal.close_on_exit"] = {
    type = one_of({ "success", "always", "never" }),
    desc = '"success", "always" or "never"',
  },
  ["terminal.auto_insert"] = { type = "boolean" },
  ["terminal.keys"] = { type = "table", open = true },
  ["terminal.keys.*"] = {
    type = validate_key_action,
    desc = function()
      return require("duet.terminal.keys").describe()
    end,
  },
  links = { type = "table" },
  ["links.highlight"] = { type = "boolean" },
  ["links.debounce_ms"] = { type = validate_count, desc = "non-negative integer" },
  ["links.replace_filetypes"] = { type = is_string_list, desc = "list of strings" },
  watch = { type = "table" },
  ["watch.enabled"] = { type = "boolean" },
  ["watch.debounce_ms"] = { type = validate_count, desc = "non-negative integer" },
  ["watch.autoread"] = { type = "boolean" },
  send = { type = "table" },
  ["send.submit_delay_ms"] = { type = validate_count, desc = "non-negative integer" },
  ["send.ready_timeout_ms"] = { type = validate_count, desc = "non-negative integer" },
  ["send.on_ready_timeout"] = { type = one_of({ "fail", "send" }), desc = '"fail" or "send"' },
  prompts = {
    -- `:Duet ask` takes the name as one word.
    type = function(v)
      if type(v) ~= "table" then
        return false
      end
      for name in pairs(v) do
        if type(name) ~= "string" or not name:match("^[%w_-]+$") then
          return false
        end
      end
      return true
    end,
    open = true,
    desc = "table of prompts by name (letters, digits, _ and -)",
  },
  ["prompts.*"] = {
    type = function(v)
      return type(v) == "string" or v == false
    end,
    desc = "template string or false",
  },
  show = { type = "table" },
  ["show.layout"] = { type = one_of({ "split", "float", "tab" }), desc = '"split", "float" or "tab"' },
  ["show.float"] = { type = "table" },
  ["show.float.width"] = { type = validate_size, desc = "positive number" },
  ["show.float.height"] = { type = validate_size, desc = "positive number" },
  ["show.float.border"] = { type = validate_border, desc = "border name or list of 1, 2, 4 or 8 strings" },
  review = { type = "table" },
  ["review.worktree_buffer"] = { type = "boolean" },
  ["review.icons"] = { type = "boolean" },
  ["review.annotation_sign"] = { type = validate_sign, desc = "a string of 1 or 2 cells" },
  ["review.header"] = { type = "string" },
  ["review.key_guard_ms"] = { type = validate_count, desc = "non-negative integer" },
  ["review.questions"] = { type = "table" },
  ["review.questions.contains"] = { type = is_string_list, desc = "list of strings" },
  ["review.questions.starts_with"] = { type = is_string_list, desc = "list of strings" },
  ["review.questions.sign"] = { type = validate_sign, desc = "a string of 1 or 2 cells" },
  ["review.questions.instructions"] = { type = "string" },
  ["review.explain"] = { type = "table" },
  ["review.explain.next_step"] = { type = validate_key, desc = "a key: a non-empty string without blanks" },
  ["review.explain.prev_step"] = { type = validate_key, desc = "a key: a non-empty string without blanks" },
  ["review.explain.next_group"] = { type = validate_key, desc = "a key: a non-empty string without blanks" },
  ["review.explain.prev_group"] = { type = validate_key, desc = "a key: a non-empty string without blanks" },
  ["review.explain.mark_group"] = { type = validate_key, desc = "a key: a non-empty string without blanks" },
  ["review.explain.sign"] = { type = validate_sign, desc = "a string of 1 or 2 cells" },
  ["review.explain.markdown"] = { type = "boolean" },
  plan = { type = "table" },
  ["plan.enabled"] = { type = "boolean" },
  ["plan.approve"] = { type = one_of({ "prompt", "allow" }), desc = '"prompt" or "allow"' },
  ["plan.timeout"] = {
    -- Seconds, written to the agent's settings as its hook timeout.
    type = function(v)
      return validate_count(v) and v > 0
    end,
    desc = "positive integer (seconds)",
  },
  placeholders = { type = "table" },
  ["placeholders.enabled"] = { type = "boolean" },
  ask = { type = "table" },
  ["ask.enabled"] = { type = "boolean" },
  ["ask.timeout"] = {
    -- Seconds, written to the agent's settings as its hook timeout.
    type = function(v)
      return validate_count(v) and v > 0
    end,
    desc = "positive integer (seconds)",
  },
  history = { type = "table" },
  ["history.enabled"] = { type = "boolean" },
  ["history.keep_days"] = { type = validate_count, desc = "non-negative integer (days; 0: never prune)" },
  notes = { type = "table" },
  ["notes.stale_sign"] = { type = validate_sign, desc = "a string of 1 or 2 cells" },
  status = { type = "table" },
  ["status.screen_check_ms"] = {
    type = function(v)
      return validate_count(v) and v > 0
    end,
    desc = "positive integer (ms)",
  },
  title = { type = "table" },
  ["title.enabled"] = { type = "boolean" },
  ["title.width"] = {
    type = function(v)
      return validate_count(v) and v > 0
    end,
    desc = "positive integer (display cells)",
  },
  ["title.icons"] = { type = "table" },
  ["title.icons.needs_you"] = { type = validate_icon, desc = "string without control characters" },
  ["title.icons.done"] = { type = validate_icon, desc = "string without control characters" },
  ["title.icons.exited"] = { type = validate_icon, desc = "string without control characters" },
  ["title.icons.busy"] = { type = validate_icon, desc = "string without control characters" },
  ["title.icons.idle"] = { type = validate_icon, desc = "string without control characters" },
  ["title.icons.running"] = { type = validate_icon, desc = "string without control characters" },
  ["title.icons.starting"] = { type = validate_icon, desc = "string without control characters" },
  diagrams = { type = "table" },
  ["diagrams.cmd"] = {
    type = function(v)
      return v == false or validate_cmd(v)
    end,
    optional = true,
    desc = "non-empty list of strings, or false",
  },
  ["diagrams.timeout_ms"] = {
    type = function(v)
      return validate_count(v) and v > 0
    end,
    desc = "positive integer (ms)",
  },
}

---@type duet.Config|nil
local current
---@type table|nil
local last_user_opts
-- The user's review.explain of the config in use (the last setup() that worked), or nil: which
-- explanation keys the user set, which the merged config cannot tell (explain_keys()).
---@type table|nil
local user_explain

-- A non-empty list is a leaf value: it replaces, and its indexes are not option keys.
local function is_list(t)
  return type(t) == "table" and next(t) ~= nil and vim.islist(t)
end

local function is_dict(t)
  return type(t) == "table" and not is_list(t)
end

local function split(path)
  return vim.split(path, ".", { plain = true })
end

---Find the schema entry for an option path, trying exact keys before wildcards.
---The path is a list of segments rather than a dotted string, because user keys (such as
---the lhs in `terminal.keys`) may contain dots themselves.
---@param schema table<string, duet.config.SchemaEntry>
---@param segments string[]
---@return duet.config.SchemaEntry|nil
local function lookup(schema, segments)
  local exact = schema[table.concat(segments, ".")]
  if exact then
    return exact
  end
  for key, entry in pairs(schema) do
    local pattern = split(key)
    if #pattern == #segments then
      local match = true
      for i, seg in ipairs(pattern) do
        if seg ~= "*" and seg ~= segments[i] then
          match = false
          break
        end
      end
      if match then
        return entry
      end
    end
  end
  return nil
end

local function sorted_keys(t)
  local keys = vim.tbl_keys(t)
  table.sort(keys, function(a, b)
    return tostring(a) < tostring(b)
  end)
  return keys
end

---Validate user options against a schema without changing any state.
---@param opts any user options
---@param schema? table<string, duet.config.SchemaEntry> defaults to `M.schema`
---@return boolean ok
---@return string|nil err first validation error, prefixed with the dotted option path
---@return string[] unknown dotted paths of unknown options, sorted
function M.validate(opts, schema)
  schema = schema or M.schema
  local unknown = {}
  if type(opts) ~= "table" then
    return false, ("config: expected table, got %s"):format(type(opts)), unknown
  end

  local err
  local function walk(tbl, prefix, open)
    for _, key in ipairs(sorted_keys(tbl)) do
      local value = tbl[key]
      local segments = vim.list_extend(vim.deepcopy(prefix), { tostring(key) })
      local path = table.concat(segments, ".")
      local entry = lookup(schema, segments)
      if entry then
        local desc = entry.desc
        if type(desc) == "function" then
          desc = desc()
        end
        local ok, msg = pcall(vim.validate, path, value, entry.type, entry.optional, desc)
        if not ok then
          err = err or msg
        end
      elseif not open then
        unknown[#unknown + 1] = path
      end
      if is_dict(value) and (entry or open) then
        walk(value, segments, open or (entry ~= nil and entry.open == true))
      end
    end
  end
  walk(opts, {}, false)

  if err then
    return false, err, unknown
  end
  return true, nil, unknown
end

---Merge `src` into `dst` in place: dictionaries merge deeply, lists and scalars replace.
---@param dst table
---@param src table
---@return table dst
local function merge(dst, src)
  for key, value in pairs(src) do
    if is_dict(value) and is_dict(dst[key]) then
      merge(dst[key], value)
    else
      dst[key] = vim.deepcopy(value)
    end
  end
  return dst
end

---Make the user's `terminal.keys` replace defaults for the same key spelled differently
---(`<cr>` and `<CR>`): the merge goes by spelling, and both would be mapped otherwise.
---@param keys table<string, string|false> merged keys, changed in place
---@param user table|nil the user's `terminal.keys`
local function replace_same_keys(keys, user)
  if type(user) ~= "table" then
    return
  end
  for lhs in pairs(user) do
    local key = vim.keycode(lhs)
    for other in pairs(vim.deepcopy(keys)) do
      if other ~= lhs and user[other] == nil and vim.keycode(other) == key then
        keys[other] = nil
      end
    end
  end
end

-- The review's own keys (duet.review.keys: the view's, the review session's q, Q, O and the
-- explanation's r, then diff mode's ]c and [c), those of the file's own buffer that follow
-- <LocalLeader> (each with `own = "leader"`: the review's q, Q, O and r, the annotation keys, and
-- R, f, F and ?), and the panel's mouse keys
-- (a click, and the double to quadruple click with its drag and release), in that order: a
-- explanation's key (EXPLAIN_KEYS) may not be one of them, the start of one or start with one
-- (overlap()), on any of the review's buffers. tests/test_review_ui_keys.lua checks that every key
-- an explanation's review maps is in duet.review.keys, and refused here.
local REVIEW_KEYS = {}
do
  local keys = require("duet.review.keys")
  for _, key in ipairs(keys.list) do
    REVIEW_KEYS[#REVIEW_KEYS + 1] = key.lhs
  end
  -- Diff mode's own keys, which the review relies on and maps on none of its buffers.
  vim.list_extend(REVIEW_KEYS, { "]c", "[c" })
  for _, key in ipairs(keys.list) do
    if key.own == "leader" then
      REVIEW_KEYS[#REVIEW_KEYS + 1] = "<LocalLeader>" .. key.lhs
    end
  end
  REVIEW_KEYS[#REVIEW_KEYS + 1] = keys.mouse.click
  for _, multi in ipairs(keys.mouse.multi) do
    vim.list_extend(REVIEW_KEYS, { multi.press, multi.drag, multi.release })
  end
end

-- The explanation's keys (|duet-config-review-explain|), which must all differ, none the start
-- of another.
local EXPLAIN_KEYS = require("duet.review.keys").explain

---How keys `a` and `b` overlap, as typed (vim.keycode()): "same", "prefix" (`a` is the start of
---`b`) or "extends" (`b` is the start of `a`); nil when they do not. The review maps its keys with
---`nowait`, so a key that is the start of another makes that one unreachable; a mapped key that
---starts with diff mode's `]c` or `[c` makes that one wait for 'timeoutlen'.
---@param a string
---@param b string
---@return "same"|"prefix"|"extends"|nil
local function overlap(a, b)
  local ka, kb = vim.keycode(a), vim.keycode(b)
  if ka == kb then
    return "same"
  elseif vim.startswith(kb, ka) then
    return "prefix"
  elseif vim.startswith(ka, kb) then
    return "extends"
  end
  return nil
end

-- The explanation's group keys, added after its step keys: a default of these yields to a step key
-- the user set that overlaps it (overlap(): a config written before them keeps working).
local GROUP_KEYS = require("duet.review.keys").explain_groups

-- The explanation keys whose default yields, each with the keys it yields to when the user set
-- them: a group key's to the step keys (added after them: a config written before them keeps
-- working).
---@type table<string, string[]>
local YIELDS_TO = {}
do
  local names = require("duet.review.keys")
  for _, group in ipairs(GROUP_KEYS) do
    YIELDS_TO[group] = names.explain_steps
  end
end

---review.explain: the explanation's keys (nil: left out, no key), its markers' sign and
---whether its notes draw markdown.
---@class duet.config.Explain
---@field next_step? string
---@field prev_step? string
---@field next_group? string
---@field prev_group? string
---@field mark_group? string
---@field sign? string
---@field markdown? boolean

---Leave out of the merged explanation keys `keys` each key with a default that yields (YIELDS_TO)
---the user did not set whose default overlaps (overlap()) a key it yields to the user set: that
---action has no key.
---@param keys duet.config.Explain merged review.explain (its keys, sign and markdown), changed in place
---@param user table|nil the user's review.explain
local function yield_group_defaults(keys, user)
  if type(user) ~= "table" then
    return
  end
  for _, name in ipairs(EXPLAIN_KEYS) do
    if YIELDS_TO[name] and user[name] == nil and keys[name] then
      for _, other in ipairs(YIELDS_TO[name]) do
        if user[other] ~= nil and overlap(user[other], keys[name]) then
          keys[name] = nil
          break
        end
      end
    end
  end
end

-- The leaders a key may name: how it is written (lower case), the option and the key itself.
local LEADERS = {
  { "<leader>", "mapleader", "<Leader>" },
  { "<localleader>", "maplocalleader", "<LocalLeader>" },
}

---Key `lhs` as typed now, written as a key (keytrans()), with `\` as itself: Neovim nightly
---(0.13) writes it `<Bslash>`, 0.11 and 0.12 do not.
---@param lhs string
---@return string
local function as_typed(lhs)
  return (vim.fn.keytrans(vim.keycode(lhs)):gsub("<Bslash>", "\\"))
end

---The leaders the keys `lhs` name (<Leader>, <LocalLeader>, in any case), as they are now, e.g.
---`mapleader "]"`; "" when they name none.
---@param lhs string[]
---@return string
local function leaders_of(lhs)
  local out = {}
  for _, leader in ipairs(LEADERS) do
    for _, key in ipairs(lhs) do
      if key:lower():find(leader[1], 1, true) then
        out[#out + 1] = ('%s "%s"'):format(leader[2], as_typed(leader[3]))
        break
      end
    end
  end
  return table.concat(out, ", ")
end

---`lhs`, and what it is as typed now when it names a leader: `<Leader>a (]a)`.
---@param lhs string
---@return string
local function typed(lhs)
  if leaders_of({ lhs }) == "" then
    return lhs
  end
  return ("%s (%s)"):format(lhs, as_typed(lhs))
end

---Why the explanation's keys `keys` cannot be used: a key of the review's own (REVIEW_KEYS), the
---same key twice, or a key that is the start of another of them (overlap()), which the review's
---`nowait` mappings would make unreachable; a key left out (nil) is not compared. nil when they
---can.
---@param keys { next_step: string, prev_step: string, next_group?: string, prev_group?: string, mark_group?: string }
---@return string|nil err
function M.check_explain_keys(keys)
  for _, name in ipairs(EXPLAIN_KEYS) do
    for _, own in ipairs(REVIEW_KEYS) do
      local how = keys[name] and overlap(keys[name], own)
      if how == "same" then
        -- A key of the review that names a leader is named, with what it is as typed now.
        if leaders_of({ own }) ~= "" then
          return ("review.explain.%s: %s is the review's key %s"):format(name, keys[name], typed(own))
        end
        return ("review.explain.%s: %s is a key of the review"):format(name, keys[name])
      elseif how == "prefix" then
        return ("review.explain.%s: %s is the start of the review's key %s"):format(name, keys[name], typed(own))
      elseif how == "extends" then
        return ("review.explain.%s: %s starts with the review's key %s"):format(name, keys[name], typed(own))
      end
    end
  end
  for i, a in ipairs(EXPLAIN_KEYS) do
    for j = i + 1, #EXPLAIN_KEYS do
      local b = EXPLAIN_KEYS[j]
      local how = keys[a] and keys[b] and overlap(keys[a], keys[b])
      if how == "same" then
        return ("review.explain: %s and %s are the same key (%s, %s)"):format(a, b, keys[a], keys[b])
      elseif how == "prefix" then
        return ("review.explain: %s (%s) is the start of %s (%s)"):format(a, keys[a], b, keys[b])
      elseif how == "extends" then
        return ("review.explain: %s (%s) is the start of %s (%s)"):format(b, keys[b], a, keys[a])
      end
    end
  end
  return nil
end

local HOW = { same = "is", prefix = "is the start of", extends = "starts with" }

---Whether key `name`'s default yields at map time (a group key: YIELDS_TO): the
---user did not set it, and a key it yields to that the user set, kept so far (`kept`), overlaps
---it (overlap()) as typed now.
---@param name string
---@param keys duet.config.Explain
---@param user table the user's review.explain
---@param kept string[] the keys kept so far, in EXPLAIN_KEYS order
---@return boolean
local function yields(name, keys, user, kept)
  if not YIELDS_TO[name] or user[name] ~= nil then
    return false
  end
  for _, other in ipairs(kept) do
    if vim.tbl_contains(YIELDS_TO[name], other) and user[other] ~= nil and overlap(keys[other], keys[name]) then
      return true
    end
  end
  return false
end

---The explanation's keys (review.explain) as an explanation maps them now: setup()'s yield
---(yield_group_defaults()) and check (check_explain_keys()) again, with <Leader> and
---<LocalLeader> as they are now, since a leader set after setup() can make a key clash, or end
---an overlap. A group key the user did not set is its default again, left
---out silently (no problem) while a key it yields to (YIELDS_TO) that the user set, and kept,
---overlaps it now (yields()). A key that
---clashes is left out (nil: its action has no key), with why: it is one of the review's own keys
---(REVIEW_KEYS) or an explanation key before it in EXPLAIN_KEYS (the later one is left out),
---the start of one, or starts with one (overlap()).
---@return duet.config.Explain keys a copy of review.explain (its keys, sign and markdown), the keys left out nil
---@return string[] problems one line per key that clashes: the key, what it clashes with, the leaders
function M.explain_keys()
  local keys = vim.deepcopy(M.get().review.explain)
  local user = user_explain or {}
  -- A default setup() left out is decided again here.
  for name in pairs(YIELDS_TO) do
    if user[name] == nil then
      keys[name] = M.defaults.review.explain[name]
    end
  end
  local problems = {} ---@type string[]
  local kept = {} ---@type string[]
  for _, name in ipairs(EXPLAIN_KEYS) do
    if keys[name] and yields(name, keys, user, kept) then
      keys[name] = nil
    end
    local lhs = keys[name]
    if lhs then
      local how, what, other
      for _, own in ipairs(REVIEW_KEYS) do
        how = overlap(lhs, own)
        if how then
          what, other = "the review's key " .. typed(own), own
          break
        end
      end
      if not how then
        for _, prev in ipairs(kept) do
          how = overlap(lhs, keys[prev])
          if how then
            what, other = ("%s %s"):format(prev, typed(keys[prev])), keys[prev]
            if how == "same" then
              what = "the same key as " .. what
            end
            break
          end
        end
      end
      if how then
        keys[name] = nil
        local leaders = leaders_of({ lhs, other })
        problems[#problems + 1] = ("review.explain.%s: %s %s %s%s: left out"):format(
          name,
          typed(lhs),
          HOW[how],
          what,
          leaders ~= "" and (", with %s"):format(leaders) or ""
        )
      else
        kept[#kept + 1] = name
      end
    end
  end
  return keys, problems
end

---Validate and apply user options over the defaults. Each call starts from the
---defaults again, so calling it twice does not stack. On a validation error the
---previous config is kept and an error is shown. Unknown options produce one warning.
---@param opts? table user options
---@return boolean|nil ok
---@return string|nil err
function M.setup(opts)
  local util = require("duet.util")
  if opts == nil then
    opts = {}
  end
  last_user_opts = vim.deepcopy(opts)
  local ok, err, unknown = M.validate(opts)
  if not ok then
    util.notify("invalid config: " .. err, vim.log.levels.ERROR)
    return nil, err
  end
  local merged = merge(vim.deepcopy(M.defaults), opts)
  local user_review = type(opts.review) == "table" and opts.review or {}
  yield_group_defaults(merged.review.explain, user_review.explain)
  -- Checks across options, on the merged config.
  err = M.check_explain_keys(merged.review.explain)
  if err then
    util.notify("invalid config: " .. err, vim.log.levels.ERROR)
    return nil, err
  end
  if #unknown > 0 then
    util.notify("unknown option(s): " .. table.concat(unknown, ", "), vim.log.levels.WARN)
  end
  current = merged
  user_explain = type(user_review.explain) == "table" and vim.deepcopy(user_review.explain) or nil
  replace_same_keys(current.terminal.keys, type(opts.terminal) == "table" and opts.terminal.keys or nil)
  return true
end

---Current configuration. Read-only by contract; returns the defaults if setup() never ran.
---@return duet.Config
function M.get()
  if not current then
    current = vim.deepcopy(M.defaults)
  end
  return current
end

---The options last passed to setup(), valid or not, or nil. Used by :checkhealth.
---@return table|nil
function M.user_opts()
  return last_user_opts
end

return M
