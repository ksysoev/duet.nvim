---@brief The review view: a new tab with a file panel on the left (`duet://review/files`,
--- filetype `duet_review_files`) and a renderer (duet.Renderer) on the right, which shows
--- the diff of the file chosen. Internal to duet.review.session, its one owner (|:Duet-review|
--- opens one): no public API opens a view. Owners reach the annotations only through the view's
--- methods (annotations(), clear_annotations(), restore_annotations()), never its store or
--- annotator. The view maps no close key: its owner gives `q`. The panel lists the changed files
--- with their status, `+N -M`, a reviewed mark once reviewed and the number of annotations; its first
--- line is the source's label (`source:describe()`), then the view's description, if any (e.g.
--- what the agent changed, for a review it asked for). Reviewed marks live in the view. The
--- panel is duet.review.panel; the view's keys on the file's own buffer are an overlay
--- (duet.review.overlay). A view may open without a panel (duet.review.ViewOpts.panel): then
--- a header window across the top of the tab (duet.review.header) shows the label and the
--- description. The panel draws an outline (duet.review.Outline): the file list is the one the
--- view builds, and an owner may give its own (ViewOpts.outline, View:set_outline()); `<CR>` on
--- an entry shows its file at its line (none: the owner's on_select places the cursor), and so does a left click on it, the focus staying in the
--- panel, and a double click on it, the focus moving to the diff.

local M = {}

-- The review's keys: their lhs, and where they are mapped.
local K = require("duet.review.keys")

---A renderer shows one file of the review at a time, its old and new versions, and says
---where a line of its windows is in it. Annotations do not depend on which renderer is in
---use: duet.review.render.native (diff mode) and, for a document,
---duet.review.render.document. Its factory may lay out its own windows from the
---window it is given (duet.review.NativeOpts). A context file (duet.review.File's `context`) it
---shows alone, read-only, in its new window (no `old` in windows()), every line on the new side;
---an added file alone in its new window too, and a deleted file alone in its old window (no
---`new` in windows()), every line on the old side. A renderer with `page` shows an owner's page
---(an explanation's overview or text step) alone in its new window too, in place of a file: no
---file is shown then, and no line of it is a location.
---@class duet.Renderer
---@field open fun(self, file: duet.review.File, old_lines: string[], new_lines: string[], ctx: duet.review.OpenCtx): boolean|nil, string|nil
---@field location_at fun(self, win: integer, row: integer): { side: duet.Side, line: integer }|nil where row `row` of `win` is, without moving the cursor; nil for a window not its own, or on a side with no lines
---@field cursor_location fun(self): { side: duet.Side, line: integer }|nil location_at() of the current window's cursor
---@field hunk_end? fun(self, side: duet.Side, line: integer): integer|nil the last line of the change `line` of `side` is in (the "hunk" keyword); without it the word sets no range
---@field across? fun(self, win: integer, gap: integer): { win: integer, gap: integer }|nil the gap of the other window in line with gap `gap` of `win` (gap g: below line g, 0: above the first), where virtual lines drawn in `gap` are padded with blank ones (duet.review.pad); nil for none; without it nothing is padded
---@field goto fun(self, side: duet.Side, line: integer): boolean|nil, string|nil a keyword: call it as `r["goto"](r, …)`
---@field windows fun(self): { old?: integer, new?: integer } no `old` for a renderer of one window (a document), or while a context or an added file is shown alone; no `new` while a deleted file is
---@field alone_side? fun(self, file: duet.review.File): "+"|"-"|nil the side `file` is shown alone on (a context, added or deleted file), nil for both; an annotation on a line of the other side cannot be shown with it
---@field close fun(self): boolean|nil, string|nil leave the windows, without the review's buffers; on an error, nothing is closed
---@field page? fun(self, buf: integer, bar: string): boolean|nil, string|nil show the owner's buffer `buf` alone in the new window, its winbar `bar`, in place of the file shown (the buffer stays the owner's); on an error, what was shown stays

---What a review is of: the files and their two versions the view shows, read through methods
---only, so the view and the review session do not depend on where they come from (git:
---duet.review.Source). Every callback runs on the main loop, on a later turn.
---@class duet.review.SourceLike
---@field root string the project's root: the store key's, and the review's directory in messages
---@field scope fun(self): string what is reviewed, for the store key (store.key(root, scope)):
---the same scope finds the same saved annotations
---@field describe fun(self, cb: fun(description: duet.review.Description|nil, err: string|nil)) the
---review's label (its first line in the panel or header)
---@field files fun(self, cb: fun(files: duet.review.File[]|nil, err: string|nil)) the files, in
---review order
---@field old_lines fun(self, file: duet.review.File, cb: fun(lines: string[]|nil, err: string|nil))
---@field new_lines fun(self, file: duet.review.File, cb: fun(lines: string[]|nil, err: string|nil))
---not read when real_path() gives a path
---@field labels fun(self): string, string the labels of the old and the new side's buffers
---@field real_path fun(self, file: duet.review.File): string|nil the file's own path, to show
---its own buffer (editable) on the new side; nil: the new side is a scratch buffer of new_lines()
---@field own_buffer? fun(self): boolean optional: false when real_path() gives nil for every file
---(a document, a git review whose new side is not the worktree), so the help (`?`) leaves out the
---keys of the file's own buffer (#624); without it: true
---@field context_files? fun(self, paths: string[], cb: fun(files: duet.review.File[]|nil, err: string|nil))
---optional: of `paths` (files the store has annotations on that files() does not list), those the
---new side has, as context files (duet.review.File's `context`), in the order given; the view
---lists them after the files (a source without it: none). The view asks it each time it lists
---the files; when it fails, the view warns and lists none. An annotated path it does not return is
---gone: its annotations cannot be shown
---@field whole_text? fun(self): duet.review.WholeText|nil optional: all that is reviewed, when it is
---one text (a document), for an agent that has to read it; without it, or nil: files the agent finds
---by their paths

---The one text a source reviews.
---@class duet.review.WholeText
---@field name string a name for it, e.g. its title
---@field lines string[] as the view shows it
---@field path? string the absolute path of the file it was read from; that file may have changed since

---Makes the renderer of a view, in the window it is given (see duet.review.NativeOpts). It may
---throw, and so may the renderer's open(): the view calls both under pcall, a failure fails the
---open.
---@alias duet.RendererFactory fun(opts: duet.review.NativeOpts): duet.Renderer

---What made the sides of the file shown pair other lines (ViewOpts.on_relined).
---@class duet.review.RelinedInfo
---@field buf? integer the shown buffer that changed, nil for none (a 'diffopt' or 'fillchars')
---@field typed boolean `buf` changed (TextChanged, InsertLeave): false only when the file was read
---again (FileChangedShellPost). A reading may come as a typed one too: |:checktime| of the current
---buffer triggers TextChanged after it, `:edit!` only that (extmarks keep their rows)

---@class duet.review.ViewOpts
---@field renderer? duet.RendererFactory default: the native renderer
---(duet.review.render.native.new)
---@field spec? duet.review.Spec what `source` was resolved from: `R` resolves it again
---@field description? string shown in the panel under the label, one row per line (see
---View:set_description())
---@field description_markdown? boolean the description's markdown drawn (an explanation's; see
---View:set_description())
---@field outline? duet.review.Outline listed in the panel in place of the files (see
---View:set_outline()); ignored without a panel
---@field panel? boolean false: no file panel; the label and the description are shown in a
---header window across the top of the tab, and the panel's keys (`f`, `r`, `F`, `<CR>`, the
---click) are not mapped (default true)
---@field keys? duet.review.ExtraKey[] more Normal-mode keys on the panel and the diff's scratch
---buffers, mapped after the view's own ones, so they replace them (e.g. `q`); `?` lists them
---@field on_teardown? fun(view: duet.review.View) called once when the view lets go (see View:teardown())
---@field on_shown? fun(view: duet.review.View, path: string) called each time the renderer has shown a
---file (the path of a listed file), after its annotations are drawn: e.g. an owner's own marks in
---the diff's windows, drawn again on the buffers of the file shown
---@field on_relined? fun(view: duet.review.View, path: string, info: duet.review.RelinedInfo) called while the view shows a file
---(its path) each time its sides may pair other lines, after the annotations' text is padded
---again: a change of a shown buffer in Normal mode, the end of Insert mode in one (not each key
---typed), the file read again (|:checktime|) and another 'diffopt' or 'fillchars' (the filler
---layer's drawn filler lines, duet.review.pad), with what did (`info`). E.g. an owner's own pad
---drawn again (duet.review.pad). The view owns these triggers, so it is called without a store
---too
---@field exclusive? boolean no other view of the same annotation store may be open with this one:
---it does not open while one is, and none opens while it is (see View:set_exclusive())
---@field guard_ms? integer for this long after opening, every key typed in the view's tab is
---ignored, with one notice, e.g. keys typed for the window it took the focus from (0 or nil:
---none; see View:start_guard())
---@field store? duet.Store the review's annotations, opened by the owner (see M.open_store()):
---M.open() requires it or `store_error`
---@field store_error? string why the owner has no store for the review: the view opens without
---one, and its annotation keys say why

---A key a view's owner adds (see duet.review.ViewOpts).
---@class duet.review.ExtraKey
---@field lhs string
---@field desc string
---@field run fun(view: duet.review.View)
---@field visual? fun(view: duet.review.View) what it runs in Visual mode, where it is mapped too then
---(on the file's own buffer: only a key with `visual` in duet.review.keys)

---What a view shows, for a status line (see View:status()).
---@class duet.review.Status
---@field label string the source's label, or "loading…"
---@field index? integer the current file, nil before one is chosen
---@field total? integer how many files are listed, nil until listed
---@field annotations integer how many annotations the review has (0 without a store)

-- The views, by tab handle.
---@type table<integer, duet.review.View>
local views = {}

local augroup

-- Makes the augroup of each file shown (View:watch_relines()) unique.
local relined_groups = 0

---@class duet.review.Key
---@field mode string
---@field lhs string
---@field desc string
---@field run fun(view: duet.review.View)
---@field extra? string the lhs of a key of the view's owner it runs (REAL_EXTRA)
---@field panel? boolean a key of the file panel's (show or hide it, filter it, mark the file
---reviewed): on the file's own buffer, a view without a panel leaves it to what it was
---@field fallback? boolean with `extra`: the view's own key of that lhs runs when its owner has
---none

---@param fn fun(a: duet.review.Annotator)
---@return fun(view: duet.review.View)
local function annotating(fn)
  return function(view)
    view:annotate(fn)
  end
end

-- The annotation keys (duet.review.annotate). On the file's own buffer, those not mapped as
-- typed there (duet.review.keys: `own`) follow <LocalLeader>: there the plain keys edit the file.
---@type duet.review.Key[]
local ANNOTATE_KEYS = {
  {
    mode = "n",
    lhs = K.lhs.annotate,
    desc = "annotate the line",
    run = annotating(function(a)
      a:add_line()
    end),
  },
  {
    mode = "x",
    lhs = K.lhs.annotate,
    desc = "annotate the lines selected",
    run = annotating(function(a)
      a:add_visual()
    end),
  },
  {
    mode = "n",
    lhs = K.lhs.annotate_file,
    desc = "annotate the file",
    run = annotating(function(a)
      a:add_file()
    end),
  },
  {
    mode = "n",
    lhs = K.lhs.edit,
    desc = "edit the annotation",
    run = annotating(function(a)
      a:edit()
    end),
  },
  {
    mode = "n",
    lhs = K.lhs.delete,
    desc = "delete the annotation",
    run = annotating(function(a)
      a:delete()
    end),
  },
  {
    mode = "n",
    lhs = K.lhs.list,
    desc = "list the annotations",
    run = annotating(function(a)
      a:list()
    end),
  },
  {
    mode = "n",
    lhs = K.lhs.next_annotation,
    desc = "next annotation",
    run = annotating(function(a)
      a:next(1)
    end),
  },
  {
    mode = "n",
    lhs = K.lhs.prev_annotation,
    desc = "previous annotation",
    run = annotating(function(a)
      a:next(-1)
    end),
  },
}

-- How the file's own buffer gets each key of the review (duet.review.keys), by lhs.
local OWN = {} ---@type table<string, "typed"|"leader"|nil>
for _, key in ipairs(K.list) do
  OWN[key.lhs] = key.own
end

---Key `lhs` of the review as the file's own buffer gets it: as typed, or after <LocalLeader>.
---@param lhs string
---@return string
local function own_lhs(lhs)
  return OWN[lhs] == "typed" and lhs or ("<LocalLeader>" .. lhs)
end

---@class duet.review.ViewKey
---@field name string the key's name in duet.review.keys (its lhs: K.lhs[name])
---@field desc string the description on the panel and the scratch buffers
---@field own_desc? string the description on the file's own buffer, where it differs (default:
---`desc`); `r` is an owner's key there (REAL_EXTRA), which runs this one only as its fallback
---@field panel? boolean a key of the file panel's: mapped only on a view with a panel
---@field run fun(view: duet.review.View)

-- The view's keys but the annotation keys, each action written once: View:map_keys() maps them
-- on the panel and the scratch buffers, REAL_KEYS (and, for `r`, REAL_EXTRA) on the file's own
-- buffer.
---@type duet.review.ViewKey[]
local VIEW_KEYS = {
  {
    name = "next_file",
    desc = "next file of the review",
    own_desc = "next file",
    run = function(view)
      view:step(1)
    end,
  },
  {
    name = "prev_file",
    desc = "previous file of the review",
    own_desc = "previous file",
    run = function(view)
      view:step(-1)
    end,
  },
  {
    name = "panel",
    desc = "show or hide the file panel",
    panel = true,
    run = function(view)
      view:toggle_panel()
    end,
  },
  {
    name = "mark",
    desc = "mark the file reviewed",
    panel = true,
    run = function(view)
      view:toggle_reviewed()
    end,
  },
  {
    name = "filter",
    desc = "list only the files not reviewed",
    panel = true,
    run = function(view)
      view:toggle_filter()
    end,
  },
  {
    name = "reload",
    desc = "reload the review",
    run = function(view)
      view:reload()
    end,
  },
  {
    name = "help",
    desc = "review keys",
    run = function(view)
      require("duet.util").notify(table.concat(view:help(), "\n"))
    end,
  },
}

-- VIEW_KEYS by name.
local VIEW_KEY = {} ---@type table<string, duet.review.ViewKey>
for _, key in ipairs(VIEW_KEYS) do
  VIEW_KEY[key.name] = key
end

-- The keys of the view's owners (duet.review.keys: `owner`), by lhs.
local OWNER = {} ---@type table<string, true>
for _, key in ipairs(K.list) do
  if key.owner then
    OWNER[key.lhs] = true
  end
end

-- The keys a review maps on the file's own buffer it shows on the new side: every review key
-- works there, as typed or after <LocalLeader> (own_lhs()). A key of VIEW_KEYS that is an owner's
-- (`r`) is REAL_EXTRA's.
---@type duet.review.Key[]
local REAL_KEYS = {}
for _, key in ipairs(VIEW_KEYS) do
  if not OWNER[K.lhs[key.name]] then
    REAL_KEYS[#REAL_KEYS + 1] = {
      mode = "n",
      lhs = own_lhs(K.lhs[key.name]),
      desc = key.own_desc or key.desc,
      panel = key.panel,
      run = key.run,
    }
  end
end
for _, key in ipairs(ANNOTATE_KEYS) do
  REAL_KEYS[#REAL_KEYS + 1] = {
    mode = key.mode,
    lhs = own_lhs(key.lhs),
    desc = key.desc,
    run = key.run,
  }
end

-- The keys a view's owner may add (duet.review.ViewOpts.keys) that the file's own buffer gets
-- after <LocalLeader> (duet.review.keys: `owner`): there they run the view's key of that lhs; a
-- view without one leaves them to what they were (see the overlay below). `r` is an explanation's
-- (mark the step reviewed); without one, the view's own (mark the file reviewed), with a panel.
local REAL_EXTRA = {} ---@type string[]
for _, key in ipairs(K.list) do
  if key.owner then
    REAL_EXTRA[#REAL_EXTRA + 1] = key.lhs
  end
end
for _, key in ipairs(K.list) do
  if key.owner and key.visual then
    REAL_KEYS[#REAL_KEYS + 1] = {
      mode = "x",
      lhs = own_lhs(key.lhs),
      desc = "the review's " .. key.lhs,
      extra = key.lhs,
      run = function(view)
        local extra = view:extra_key(key.lhs)
        if extra and extra.visual then
          extra.visual(view)
        end
      end,
    }
  end
end
for _, lhs in ipairs(REAL_EXTRA) do
  local mark = lhs == K.lhs.mark
  REAL_KEYS[#REAL_KEYS + 1] = {
    mode = "n",
    lhs = "<LocalLeader>" .. lhs,
    desc = "the review's " .. lhs,
    extra = lhs,
    panel = mark or nil,
    fallback = mark or nil,
    run = function(view)
      local key = view:extra_key(lhs)
      if key then
        key.run(view)
      elseif mark then
        VIEW_KEY.mark.run(view)
      end
    end,
  }
end

---Whether key `key` of the file's own buffer acts on `view`: a key of the owner's when the view
---has one (else the view's own, with `fallback`), a key of the panel's when the view has a panel.
---@param view duet.review.View
---@param key duet.review.OverlayKey
---@return boolean
local function acts_on(view, key)
  local extra = key.extra and view:extra_key(key.extra)
  if extra and (key.mode ~= "x" or extra.visual) then
    return true
  end
  if key.extra and not key.fallback then
    return false
  end
  return not key.panel or view.has_panel
end

---The keys of a view's owner that the file's own buffer gets as typed (no <LocalLeader>): the
---explanation's step and group keys (|duet-config-review-explain|), as they are now. Like REAL_EXTRA,
---each runs the view's key of that lhs, and a view without one leaves it to what it was (e.g.
---`]s`, the next misspelled word).
---@return string[]
local function plain_extra()
  -- The keys as an explanation maps them now (duet.config.explain_keys(): a group key's
  -- default yields with the leaders of now). A key an explanation left out when it opened is no
  -- key of its view: here it is what it was.
  local keys = require("duet.config").explain_keys()
  local out = {}
  -- A group key may be left out (nil): see duet.config.
  for _, name in ipairs(K.explain) do
    if keys[name] then
      out[#out + 1] = keys[name]
    end
  end
  return out
end

---REAL_KEYS, then the keys of plain_extra() not among them (the same key, or one given twice, is
---left out).
---@return duet.review.Key[]
local function real_keys()
  local keys = vim.list_extend({}, REAL_KEYS)
  local taken = {}
  for _, key in ipairs(REAL_KEYS) do
    taken[key.mode .. vim.keycode(key.lhs)] = true
  end
  for _, lhs in ipairs(plain_extra()) do
    if not taken["n" .. vim.keycode(lhs)] then
      taken["n" .. vim.keycode(lhs)] = true
      keys[#keys + 1] = {
        mode = "n",
        lhs = lhs,
        desc = "the review's " .. lhs,
        extra = lhs,
        run = function(view)
          local key = view:extra_key(lhs)
          if key then
            key.run(view)
          end
        end,
      }
    end
  end
  return keys
end

-- REAL_KEYS and the keys of plain_extra() on the file's own buffers the reviews show on their
-- new side: in the tab of a view that shows the buffer, they act on its review (`<Tab>` moves
-- through its files, …); elsewhere they are what they were (see duet.review.overlay). A key of
-- REAL_EXTRA or plain_extra() acts only when the view has a key of that lhs (or, `r`, its own),
-- a key of the panel's only when the view has a panel (acts_on()).
local overlay = require("duet.review.overlay").Overlay.new({
  keys = real_keys,
  desc_suffix = ", in the review's tab",
  pick = function(holders, key)
    local view = M.current()
    if view and holders[view] and acts_on(view, key) then
      return view
    end
    return nil
  end,
  run = function(view, key)
    return key.run(view)
  end,
})

-- The help's lines of the panel's keys, left out without a panel.
local PANEL_HELP = {} ---@type table<string, true>

---A line of the help: two blanks, the keys `keys` in a column of 15 cells, then `text`; with
---`panel`, a line of the panel's keys (PANEL_HELP).
---@param keys string
---@param text string
---@param panel? boolean
---@return string
local function help_line(keys, text, panel)
  local line = ("  %-15s%s"):format(keys, text)
  if panel then
    PANEL_HELP[line] = true
  end
  return line
end

---The lhs of the review's keys named `names` (duet.review.keys), joined by `sep` (default " ").
---@param names string[]
---@param sep? string
---@return string
local function lhs_of(names, sep)
  return table.concat(
    vim.tbl_map(function(name)
      return K.lhs[name]
    end, names),
    sep or " "
  )
end

-- The keys of the file panel's the file's own buffer gets after <LocalLeader> (REAL_KEYS:
-- `panel`), by their lhs without it: a view without a panel leaves them to what they were.
local PANEL_OWN = {} ---@type table<string, true>
for _, key in ipairs(REAL_KEYS) do
  if key.panel then
    PANEL_OWN[(key.lhs:gsub("^<LocalLeader>", ""))] = true
  end
end

---The keys of the file's own buffer, as the help lists them: those mapped as typed, then those
---after <LocalLeader> but the owner's (duet.review.keys), the panel's included (`r`); without
---`panel`, not the panel's.
---@param panel boolean
---@return string
local function own_buffer_help(panel)
  local typed, leader = {}, {}
  for _, key in ipairs(K.list) do
    if key.own == "typed" then
      typed[#typed + 1] = key.lhs
    elseif key.own == "leader" and (not key.owner or PANEL_OWN[key.lhs]) and (panel or not PANEL_OWN[key.lhs]) then
      leader[#leader + 1] = key.lhs
    end
  end
  return ("on the file's own buffer: %s, and <LocalLeader> before %s"):format(
    table.concat(typed, " "),
    table.concat(leader, " ")
  )
end

-- The help's line of the file's own buffer, with a panel and without (View:help()).
local OWN_HELP, OWN_HELP_NO_PANEL = own_buffer_help(true), own_buffer_help(false)

local HELP = {
  "duet review keys:",
  help_line(lhs_of({ "next_file", "prev_file" }), "next / previous file"),
  help_line("]c [c", "next / previous change"),
  help_line(K.lhs.open, "open the file under the cursor (file panel)", true),
  help_line("click", "open the entry clicked; the focus stays (file panel)", true),
  help_line("double-click", ("open the entry clicked, as %s does (file panel)"):format(K.lhs.open), true),
  help_line(K.lhs.panel, "show or hide the file panel", true),
  help_line(K.lhs.mark, "mark the file reviewed (or not); once reviewed, go to the next one", true),
  help_line(K.lhs.filter, "list only the files not reviewed", true),
  help_line(K.lhs.reload, "reload the changes"),
  help_line(K.lhs.annotate, "annotate the line (Visual mode: the lines selected)"),
  help_line(K.lhs.annotate_file, "annotate the file"),
  help_line(lhs_of({ "edit", "delete" }, "  "), "edit / delete the annotation under the cursor"),
  help_line(lhs_of({ "next_annotation", "prev_annotation" }), "next / previous annotation"),
  help_line(K.lhs.list, "list the annotations"),
  help_line(K.lhs.help, "this help"),
  OWN_HELP,
  "in an annotation's input: <C-s> or :w saves, <Esc> or q (Normal mode) cancels",
}

local STATUS_HL = {
  A = "DuetReviewAdded",
  M = "DuetReviewModified",
  D = "DuetReviewDeleted",
  R = "DuetReviewRenamed",
}

-- After a context file's path in the file list.
local CONTEXT_TAG = " [context]"

---The file list as an outline: each file's status, `+N -M`, path and number of annotations, the
---reviewed mark once reviewed (a context file: no status nor counts, its path followed by ` [context]`); with
---`filter`, the reviewed files are left out, except the current one. With an icon provider
---(duet.review.icons, #598), each path has its file's icon before it, in the provider's highlight group.
---@param files duet.review.File[]
---@param reviewed table<string, true> by path
---@param counts table<string, integer> annotations by path
---@param filter boolean
---@param index? integer the current file
---@param icon_cache duet.review.IconCache the view's: each path's icon asked once (#612)
---@return duet.review.OutlineEntry[] entries
---@return integer|nil current the current file's entry
local function file_outline(files, reviewed, counts, filter, index, icon_cache)
  local stats, width = {}, 0
  for i, file in ipairs(files) do
    if not file.context then
      stats[i] = file.binary and "bin" or ("+%d -%d"):format(file.added, file.removed)
      width = math.max(width, #stats[i])
    end
  end
  -- The icon of each file's path (a rename: the new one), and the widest icon's cells.
  local icons, icon_width = {}, 0
  local icon_of = require("duet.review.icons").lookup(icon_cache)
  if icon_of then
    for i, file in ipairs(files) do
      local icon, hl = icon_of(file.path)
      if icon then
        icons[i] = { text = icon, hl = hl }
        icon_width = math.max(icon_width, vim.fn.strdisplaywidth(icon))
      end
    end
  end
  local entries, current = {}, nil
  for i, file in ipairs(files) do
    local done = reviewed[file.path] == true
    if not filter or not done or i == index then
      local path = file.old_path and (file.old_path .. " → " .. file.path) or file.path
      local n = counts[file.path] or 0
      local highlights = {}
      local head
      if file.context then
        -- In line with the paths of the changes (when there are any), then the tag.
        head = (" "):rep(width > 0 and width + 3 or 0)
      else
        local stat = stats[i] .. (" "):rep(width - #stats[i])
        if STATUS_HL[file.status] then
          highlights[#highlights + 1] = { 0, 1, STATUS_HL[file.status] }
        end
        if not file.binary then
          local added = ("+%d"):format(file.added)
          highlights[#highlights + 1] = { 2, 2 + #added, "DuetReviewAdded" }
          highlights[#highlights + 1] = { 3 + #added, 2 + #stats[i], "DuetReviewDeleted" }
        end
        head = file.status .. " " .. stat .. " "
      end
      if icon_width > 0 then
        -- Padded to the widest icon, so the paths stay in line (a file with no icon: blanks).
        local icon = icons[i] and icons[i].text or ""
        if icons[i] and icons[i].hl then
          highlights[#highlights + 1] = { #head, #head + #icon, icons[i].hl }
        end
        head = head .. icon .. (" "):rep(icon_width - vim.fn.strdisplaywidth(icon) + 1)
      end
      head = head .. path
      if file.context then
        highlights[#highlights + 1] = { #head + 1, #head + #CONTEXT_TAG, "DuetReviewContext" }
        head = head .. CONTEXT_TAG
      end
      entries[#entries + 1] = {
        label = head .. (n > 0 and ("  [%d]"):format(n) or ""),
        marks = done and require("duet.review.panel").REVIEWED or " ",
        highlights = highlights,
        line_hl = done and "DuetReviewReviewed" or nil,
        file = file.path,
      }
      if i == index then
        current = #entries
      end
    end
  end
  return entries, current
end

local function define_highlights()
  for group, link in pairs({
    DuetReviewHeader = "Title",
    DuetReviewAdded = "Added",
    DuetReviewModified = "Changed",
    DuetReviewDeleted = "Removed",
    DuetReviewRenamed = "Changed",
    DuetReviewReviewed = "Comment",
    DuetReviewContext = "Comment",
    DuetReviewDescription = "Comment",
  }) do
    vim.api.nvim_set_hl(0, group, { link = link, default = true })
  end
end

local function ensure_autocmds()
  if augroup then
    return
  end
  augroup = vim.api.nvim_create_augroup("duet.review", { clear = true })
  vim.api.nvim_create_autocmd("VimResized", {
    group = augroup,
    desc = "duet: lay out the review of the current tab for the editor's new size",
    callback = function()
      local view = M.current()
      if view then
        view:layout()
      end
    end,
  })
  -- VimResized resizes the current tab only: Neovim resizes another tab when it is entered,
  -- giving its last window what the editor gained or lost.
  vim.api.nvim_create_autocmd("TabEnter", {
    group = augroup,
    desc = "duet: lay out a review whose tab was not current when the editor was resized",
    callback = function()
      local view = M.current()
      if view and not view:laid_out() then
        view:layout()
      end
    end,
  })
  vim.api.nvim_create_autocmd("TabClosed", {
    group = augroup,
    desc = "duet: let go of the reviews whose tab is closed",
    callback = function()
      for tab, view in pairs(views) do
        if not vim.api.nvim_tabpage_is_valid(tab) then
          view:teardown()
        end
      end
    end,
  })
end

---@class duet.review.View
---@field tab integer
---@field private copies? table<string, true> files shown as a read-only copy, warned of
---@field source duet.review.SourceLike
---@field spec? duet.review.Spec
---@field renderer duet.Renderer
---@field files? duet.review.File[] nil until listed
---@field index? integer the current file
---@field shown? string the path of the file the renderer shows (nil while it shows a page)
---@field private showing_page? boolean the renderer shows an owner's page (View:show_page()), no file
---@field stale? boolean what the renderer shows is of the list before the last load: `<CR>`
---on it shows it again
---@field reviewed table<string, true> by path
---@field filter boolean list only the files not reviewed
---@field package store? duet.Store the review's annotations, nil when its file cannot be read:
---owners use View:annotations(), clear_annotations() and restore_annotations()
---@field package annotator? duet.review.Annotator nil without a store
---@field private filler_layer? duet.review.Layer the diff's filler layer (View:layer()), once asked for
---@field package store_error? string why there is no store
---@field closed boolean
---@field store_key? string the key of the review's annotation store, nil when it cannot be made
---@field exclusive boolean no other view of the same store opens while this one is open
---@field guard_until? number keys typed in the view's tab are ignored until this hrtime
---(ViewOpts.guard_ms)
---@field superseded boolean a newer review took its place (see View:supersede())
---@field private guard_ns? integer the on_key namespace of the key guard
---@field private clicked? { index: integer, row: integer, col: integer } the panel entry the
---last click opened (click()), and the screen cell of that click
---@field private guard_poll? duet.Poll ends the key guard
---@field private label? string what the view shows: the source's label, or the error describing it
---@field private described? string the source's label, nil until it has described itself or when it
---could not
---@field private description? string
---@field private description_markdown? boolean
---@field private description_parts? duet.markdown.Part[]
---@field private outline? duet.review.Outline the owner's, listed in place of the files
---@field private loading? integer the generation of the listing of the files (load()) in flight
---@field private reading? { gen: integer, index: integer, files: duet.review.File[], source: duet.review.SourceLike, waiters: (fun(ok: boolean)|false)[] }
---the read of a file in flight (open_file()), which a later open_file() of that file joins
---@field private resolving? boolean the latest `R` resolves its spec (reload())
---@field private pending_show? { path: string, side?: duet.Side, line?: integer, done?: fun(ok: boolean), opts?: duet.review.ShowOpts }
---the show() asked for before the files were listed, done once they are
---@field private error? string
---@field private gone? table<string, true> files the store has annotations on that the new side
---does not have as a file the review can show (see load())
---@field private icon_cache? duet.review.IconCache the panel's file icons, each path's asked once (#612)
---@field private hidden_count? integer how many annotations could not be shown at the last listing
---@field package has_panel boolean the view has a file panel (ViewOpts.panel)
---@field package panel? duet.review.Panel nil without one
---@field package header? duet.review.Header the header without a panel
---@field private load_gen integer
---@field private file_gen integer
---@field private reload_gen integer
---@field private laid_size? integer[] the editor's `{ columns, lines }` at the last layout()
---@field private keys duet.review.ExtraKey[]
---@field private on_teardown? fun(view: duet.review.View)
---@field private on_shown? fun(view: duet.review.View, path: string)
---@field private on_relined? fun(view: duet.review.View, path: string, info: duet.review.RelinedInfo)
---@field private relined_group? integer the autocommands of the file shown that call relined()
local View = {}
View.__index = View

---The panel's buffer, nil without a panel.
---@return integer|nil
function View:panel_buffer()
  return self.panel and self.panel:buffer() or nil
end

---Whether the panel is shown in the view's tab.
---@return boolean
function View:panel_shown()
  return self.panel ~= nil and self.panel:shown()
end

---The panel's window, or nil while it is hidden (or without a panel).
---@return integer|nil
function View:panel_window()
  return self.panel and self.panel:window() or nil
end

---What the panel draws: the state of the file list, then the owner's outline, else the files.
---@package
---@return duet.review.PanelModel
function View:model()
  local state
  if self.error then
    state = "error: " .. self.error
  elseif not self.files then
    state = "loading files…"
  elseif #self.files == 0 then
    state = "no changes"
  end
  local outline, current
  if self.outline then
    outline, current = self.outline.entries, self.outline.current
  elseif self.files and not state then
    local counts = {}
    if self.store then
      for a in self.store:each() do
        counts[a.file] = (counts[a.file] or 0) + 1
      end
    end
    self.icon_cache = self.icon_cache or {}
    outline, current = file_outline(self.files, self.reviewed, counts, self.filter, self.index, self.icon_cache)
  end
  return {
    label = self.label or "loading…",
    description = self.description,
    markdown = self.description_markdown,
    parts = self.description_parts,
    filter = self.filter,
    state = state,
    outline = outline,
    current = current,
  }
end

---List `outline` in the panel in place of the files, or the files again (nil). The panel's
---cursor goes to its current entry, or with `opts.keep_cursor` stays on the entry it is on (by
---its index), e.g. after a mark changed on another one. Nothing is listed without a panel.
---@param outline? duet.review.Outline
---@param opts? { keep_cursor?: boolean }
function View:set_outline(outline, opts)
  if not self.has_panel then
    return
  end
  self.outline = outline and vim.tbl_extend("force", {}, outline) or nil
  self:render(not (opts and opts.keep_cursor))
end

---Make the entry at `index` of the owner's outline current (nil: none), and move the panel's
---cursor to it. Nothing without an outline of the owner's.
---@param index? integer
function View:set_current(index)
  if not self.outline then
    return
  end
  self.outline.current = index
  self:render(true)
end

---Show `text` as the view's description (nil: none): in the panel under the label, wrapped to
---its width, or in the header without a panel, which fits its height to it again. With
---`opts.markdown`, its markdown is drawn (duet.review.markdown: markers hidden, spans in their
---DuetMarkdown* group, a list item's rows under its text, a fenced block as written); without
---`opts`, it is drawn as the last description was. `opts.parts`: `text` in parts (joined by
---line breaks), only those with `markdown` drawn as markdown, and only with `opts.markdown` (e.g.
---an explanation's titles as written); nil: all of it.
---@param text? string
---@param opts? { markdown?: boolean, parts?: duet.markdown.Part[] }
function View:set_description(text, opts)
  self.description = text
  self.description_parts = opts and opts.parts or nil
  if opts then
    self.description_markdown = opts.markdown == true
  end
  self:render()
end

---Open the panel window left of the diff.
---@package
---@param focus boolean
function View:show_panel(focus)
  -- A window windows() does not give is not gone: a file is shown alone in the other one.
  local wins = self.renderer:windows()
  local gone = (wins.new == nil and wins.old == nil)
    or (wins.new ~= nil and not self:in_tab(wins.new))
    or (wins.old ~= nil and not self:in_tab(wins.old))
  self.panel:show(focus)
  self:layout()
  self:render(true)
  if gone and self.index then
    -- The renderer opens its windows again when it shows the file.
    self:open_file(self.index)
  end
end

---Whether the view's tab is laid out for the editor's size (see layout()).
---@return boolean
function View:laid_out()
  local size = self.laid_size
  return size ~= nil and size[1] == vim.o.columns and size[2] == vim.o.lines
end

---Lay out the view's tab for the editor's size: the panel gets its width (see duet.review.panel) and
---the diff windows share the rest equally. Only while the tab is current: another tab is laid
---out when it is entered (see the TabEnter autocommand).
function View:layout()
  if self.closed then
    return
  end
  if vim.api.nvim_get_current_tabpage() ~= self.tab then
    -- Laid out when the tab is entered (a window opened meanwhile, e.g. by `R`).
    self.laid_size = nil
    return
  end
  local ok, err = pcall(function()
    if self.panel then
      self.panel:fit()
    end
    -- The panel has 'winfixwidth': the other windows share the rest.
    vim.cmd("wincmd =")
  end)
  if not ok then
    require("duet.log").debug("review: layout: %s", err)
  end
  self.laid_size = { vim.o.columns, vim.o.lines }
  if self.description then
    -- Wrapped to the panel's width.
    self:render()
  end
end

---The view tab's windows, floats left out (none once the tab is gone).
---@package
---@return table<integer, true>
function View:tab_windows()
  local out = {}
  if vim.api.nvim_tabpage_is_valid(self.tab) then
    local util = require("duet.util")
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(self.tab)) do
      if not util.is_float(win) then
        out[win] = true
      end
    end
  end
  return out
end

---Whether `win` is a valid window of the view's tab.
---@package
---@param win? integer
---@return boolean
function View:in_tab(win)
  return win ~= nil and vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_tabpage(win) == self.tab
end

---Show or hide the file panel (`f`).
function View:toggle_panel()
  if not self.panel then
    return
  end
  if self.panel:shown() then
    local util = require("duet.util")
    local others = vim.tbl_filter(function(win)
      return win ~= self.panel:window()
    end, vim.tbl_keys(self:tab_windows()))
    if #others == 0 and self.index then
      -- The panel is the tab's last window (its only diff window closed, e.g. a file shown
      -- alone, then `:q`): it cannot go, and the diff comes back instead.
      self:open_file(self.index)
      return
    end
    if vim.api.nvim_get_current_win() == self.panel:window() then
      pcall(vim.api.nvim_set_current_win, self:diff_window())
    end
    local ok, err = self.panel:hide()
    if not ok then
      -- The panel is still shown: forgetting it would open a second one on the next `f`.
      util.notify(util.error_line("review: cannot hide the file panel", err), vim.log.levels.ERROR)
      return
    end
  else
    self:show_panel(false)
  end
end

---The key of the annotation store of a review of `source`, nil when it cannot be made.
---@param source duet.review.SourceLike
---@return string|nil key
---@return string|nil err
local function key_of(source)
  local ok, key = pcall(require("duet.review.store").key, source.root, source:scope())
  if not ok then
    return nil, tostring(key)
  end
  return key
end

-- The stores whose merges (another editor's save taken in) draw their views again.
---@type table<duet.Store, true>
local merge_drawn = setmetatable({}, { __mode = "k" })

---Open the store of the annotations of a review of `source` (one Store per key: a review of the
---same scope gets the same one), for ViewOpts.store. When it cannot be read, nil and why. The
---views of the store are drawn again whenever it takes in another editor's save.
---@param source duet.review.SourceLike
---@return duet.Store|nil store
---@return string|nil err
function M.open_store(source)
  local key, err = key_of(source)
  local store
  if key then
    local ok, result, new_err = pcall(require("duet.review.store").Store.new, key)
    store = ok and result or nil
    err = not store and tostring(ok and new_err or result) or nil
  end
  if not store then
    require("duet.log").debug("review: no annotation counts: %s", err)
    return nil, err
  end
  if not merge_drawn[store] then
    merge_drawn[store] = true
    store:on_merge(function()
      M.redraw_store(store)
    end)
  end
  return store
end

---Use `store` for the review's annotations, with an annotator; without it (`err` says why), the
---counts are blank and the annotation keys say why.
---@package
---@param store? duet.Store
---@param err? string
function View:use_store(store, err)
  self.store_key = store and store.key or key_of(self.source)
  if self.annotator then
    self.annotator:detach()
    self.annotator = nil
  end
  self.store = store
  if not store then
    self.store_error = err or "no store"
    return
  end
  self.store_error = nil
  self.annotator = require("duet.review.annotate").Annotator.new(self.store, self:annotate_target())
  -- The file shown keeps its annotations, of the new store, until another one is shown, even
  -- when listing the files or showing one fails.
  self.annotator:render()
end

---Run `fn` with the view's annotator, or say why there is none.
---@param fn fun(a: duet.review.Annotator)
function View:annotate(fn)
  if not self.annotator then
    require("duet.util").notify(
      "review: annotations are unavailable: " .. (self.store_error or "no store"),
      vim.log.levels.WARN
    )
    return
  end
  fn(self.annotator)
end

---Open the input of a question about the place under the cursor, or the lines of the Visual
---selection with `visual`, then call `cb` with it (its text "" when left empty; not called when
---cancelled). On the panel, about the file under the cursor as a whole.
---
---With an owner's outline that says what its entries are about (duet.review.Outline.about), the
---question also carries the subject of the entry under the panel's cursor, else of the current one;
---an entry that targets no file has no place, so the question is about its subject alone (but for
---lines selected in the diff).
---@param visual boolean
---@param cb fun(question: duet.review.Question)
function View:ask(visual, cb)
  local in_panel = self.panel ~= nil and vim.api.nvim_get_current_win() == self:panel_window()
  if in_panel and visual then
    vim.cmd("normal! \27")
  end
  local index, entry ---@type integer|nil, duet.review.OutlineEntry|nil
  if in_panel then
    index, entry = self:panel_entry()
  end
  local outline = self.outline
  if outline and not entry then
    index = outline.current
    entry = index and outline.entries[index]
  end
  local subject = outline and outline.about and index and outline.about(index) or nil
  if subject and not (entry and entry.file) and (in_panel or not visual) then
    self:annotate(function(a)
      a:ask_subject(subject, cb)
    end)
    return
  end
  if subject then
    local ask = cb
    cb = function(question)
      question.context = subject
      ask(question)
    end
  end
  if in_panel then
    local file = entry and entry.file
    if not file then
      require("duet.util").notify("review: no file here", vim.log.levels.WARN)
      return
    end
    self:annotate(function(a)
      a:ask_file(file, cb)
    end)
    return
  end
  self:annotate(function(a)
    if visual then
      a:ask_visual(cb)
    else
      a:ask_line(cb)
    end
  end)
end

---The review's annotations, for its owner to hand over: synced first with the edits of the
---file's own buffer while the view is open (its anchors move on TextChanged, which may not
---have come yet). nil and why when the review has no store.
---@return duet.Annotation[]|nil annotations
---@return string|nil err
function View:annotations()
  if not self.store then
    return nil, self.store_error or "no store"
  end
  if self.annotator and not self.closed then
    self.annotator:sync_all()
  end
  return self.store:list()
end

---Clear the review's annotations, e.g. once its owner handed them over, and draw every view of
---them again (closed or not). Without a store there is nothing to clear.
---@param handed? duet.Annotation[] only these (as annotations() gave them): any other, e.g. one
---  another editor saved that was merged in since, stays (Store:clear()); default all
---@return boolean|nil ok
---@return string|nil err
function View:clear_annotations(handed)
  if not self.store then
    return true
  end
  local ok, err = self.store:clear(handed)
  M.redraw_store(self.store)
  if not ok then
    return nil, err or "review: cannot clear the annotations"
  end
  return true
end

---Put `annotations` back into the review's store (closed or not), e.g. after sending them
---failed, but not at a place annotated again since: the newer one stays. Every view of the
---store is drawn again. nil and why when the review has no store.
---@param annotations duet.Annotation[]
---@return integer|nil skipped how many were left out
---@return string|nil err
function View:restore_annotations(annotations)
  local store = self.store
  if not store then
    return nil, self.store_error or "no store"
  end
  local skipped = store:restore(annotations)
  M.redraw_store(store)
  return skipped
end

---The root of the repository the review is of.
---@return string
function View:root()
  return self.source.root
end

---What the view reviews, in words: the source's label, or before the source has described
---itself, or when it could not, its scope on one line (control characters as spaces), e.g. for
---the review history.
---@return string
function View:title()
  if self.described then
    return self.described
  end
  local scope = vim.trim((self.source:scope():gsub("%c+", " ")))
  return scope ~= "" and scope or "review"
end

---Call `cb` with the view's title() once the source has described itself (at once when it
---has): the source's label, else, when it cannot describe itself, its scope.
---@param cb fun(title: string)
function View:describe(cb)
  if self.described then
    cb(self.described)
    return
  end
  self.source:describe(function(description)
    cb(description and description.label or self:title())
  end)
end

---Where lines are in the view, for its annotator.
---@private
---@return duet.review.AnnotateTarget
function View:annotate_target()
  local function location(row)
    if not row then
      return self.renderer:cursor_location()
    end
    return self.renderer:location_at(vim.api.nvim_get_current_win(), row)
  end
  return {
    file = function()
      return self.shown
    end,
    location = location,
    windows = function()
      return self.renderer:windows()
    end,
    files = function()
      return vim.tbl_map(function(file)
        return file.path
      end, self.files or {})
    end,
    show = function(file, side, line, done)
      self:show(file, side, line, done and function(ok)
        if ok then
          done()
        end
      end)
    end,
    hunk_end = function(side, line)
      if self.renderer.hunk_end then
        return self.renderer:hunk_end(side, line)
      end
      return nil
    end,
    hidden = function(a)
      return self:hidden_reason(a)
    end,
    changed = function()
      self:render()
    end,
    across = function(win, gap)
      return self:across(win, gap)
    end,
    layer = function()
      return self:layer()
    end,
  }
end

---Whether the files are not listed yet and a listing is in flight (the first, or an `R` after one
---that failed): show() waits for it.
---@private
---@return boolean
function View:awaiting_files()
  return not self.files and (self.loading ~= nil or self.resolving == true or not self.error)
end

---Put the cursor on `line` of `side` in that side's diff window without making it current (no
---window, tab or mode change: the renderer's goto takes the focus).
---@private
---@param side duet.Side
---@param line integer
---@return boolean|nil ok
---@return string|nil err
function View:place_cursor(side, line)
  local which, at = require("duet.review.diff").position(side, line)
  local wins = self.renderer:windows()
  -- A file shown alone: its one window, for any side.
  local win = wins[which] or (wins.old == nil and wins.new) or (wins.new == nil and wins.old) or nil
  if not (win and vim.api.nvim_win_is_valid(win)) then
    return nil, "review: the diff window is gone"
  end
  local count = vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(win))
  vim.api.nvim_win_call(win, function()
    vim.api.nvim_win_set_cursor(win, { math.max(1, math.min(at, count)), 0 })
    vim.cmd("normal! zv")
  end)
  return true
end

---@class duet.review.ShowOpts
---@field focus? boolean false: the cursor moves in that side's window, which is not made current
---(the window, tab and mode stay as they are); default true: that window is made current

---Show the file at `path` (a listed file's) and put the cursor on `line` of `side` (default:
---line 1 of the new side), in that side's window: at once when the view shows it, else once it
---is read (a read of that file in flight, e.g. the one `<CR>` on its entry started, is joined,
---not started again: see open_file()). Before the files are listed, once they are (the latest call wins: an earlier one's
---`done` is not called). A file not listed is a warning.
---@param path string
---@param side? duet.Side
---@param line? integer
---@param done? fun(ok: boolean) once the cursor is there, or it could not be (not called when a
---file asked for later wins over this one, see open_file())
---@param opts? duet.review.ShowOpts
function View:show(path, side, line, done, opts)
  local util = require("duet.util")
  local function go()
    local ok, err
    if opts and opts.focus == false then
      ok, err = self:place_cursor(side or "+", line or 1)
    else
      ok, err = self.renderer["goto"](self.renderer, side or "+", line or 1)
    end
    if not ok then
      util.notify(err or "review: cannot go there", vim.log.levels.ERROR)
    end
    if done then
      done(ok == true)
    end
  end
  if self:awaiting_files() then
    -- Not listed yet: shown once they are (load()), the latest asked for in place of the others.
    self.pending_show = { path = path, side = side, line = line, done = done, opts = opts }
    return
  end
  local index = self:index_of(path)
  -- The file shown, with no other one being read (open_file() sets the index first): at once.
  if index and self.shown == path and not self.stale and self.index == index then
    go()
    return
  end
  if not index then
    util.notify(
      self.files and ("review: %s is not in this review"):format(path) or "review: the files could not be listed",
      vim.log.levels.WARN
    )
    if done then
      done(false)
    end
    return
  end
  self:open_file(index, function(ok)
    if ok then
      go()
    elseif done then
      done(false)
    end
  end)
end

---Show the owner's buffer `buf` (an explanation's page) in the diff area in place of a file, its
---winbar `bar` (duet.Renderer.page): no file is shown until show() or `<CR>` shows one, and a
---file read in flight, or a show() waiting for the files, no longer replaces it (nor does `R`
---listing the files again). The view maps no key on `buf` (the owner does). Nil and why for a
---renderer without pages (a document's), or when the renderer could not show it.
---@param buf integer
---@param bar string
---@return boolean|nil ok
---@return string|nil err
function View:show_page(buf, bar)
  local renderer = self.renderer
  if self.closed or not renderer.page then
    return nil, "review: no page in this view"
  end
  local before = self:tab_windows()
  local called, ok, err = pcall(renderer.page, renderer, buf, bar)
  if not called then
    ok, err = nil, require("duet.util").error_line("review: cannot show the page", ok)
  end
  if not ok then
    return nil, err
  end
  -- A file being read, or asked for before the files were listed, would replace the page.
  self.file_gen = self.file_gen + 1
  self.reading = nil
  self.pending_show = nil
  -- No file is current: <Tab> shows the first one, as when none was shown.
  self.shown, self.index, self.stale, self.showing_page = nil, nil, false, true
  if self.annotator then
    self.annotator:render()
  end
  local opened = vim.tbl_filter(function(win)
    return not before[win]
  end, vim.tbl_keys(self:tab_windows()))
  if #opened > 0 then
    self:layout()
  end
  if self.header then
    self.header:render()
  end
  return true
end

---A file asked for in place of an owner's page could not be shown: the page goes all the same
---(the renderer closed, its windows left empty), so no page stays with the name of a position
---no longer current; no file is current then (the panel marks none, <Tab> shows the first).
---Nothing without a page shown.
---@private
function View:leave_page()
  if not self:page_shown() then
    return
  end
  local closed, err = self:close_renderer()
  if not closed then
    require("duet.log").warn("review: the page not closed: %s", err)
    return
  end
  self.index = nil
  if self.annotator then
    self.annotator:render()
  end
  if self.header then
    self.header:render()
  end
end

---The view's key `name` (next_file, prev_file, panel, filter, reload, …: duet.review.keys), for
---an owner that maps it on a buffer of its own (an explanation's page); nil for another name, or
---for a key of the panel's in a view without one.
---@param name string
---@return duet.review.ViewKey|nil
function View:view_key(name)
  local key = VIEW_KEY[name]
  if key and (not key.panel or self.has_panel) then
    return key
  end
  return nil
end

---Whether the renderer shows an owner's page (show_page()), no file.
---@return boolean
function View:page_shown()
  return self.showing_page == true and not self.closed
end

---The diff's windows (see duet.Renderer.windows): `old` (none for a document, or while a context
---or an added file is shown alone) and `new` (none while a deleted file is shown alone).
---@return { old: integer|nil, new: integer|nil }
function View:windows()
  return self.renderer:windows()
end

---The diff window the cursor goes to: the new one, else (a deleted file shown alone) the old one.
---@package
---@return integer|nil
function View:diff_window()
  local wins = self.renderer:windows()
  return wins.new or wins.old
end

---The gap of the other diff window in line with gap `gap` of `win` (gap g: below line g), where
---virtual lines drawn in `gap` are padded (duet.review.pad): the renderer's across(), nil for
---none or without it.
---@param win integer
---@param gap integer
---@return { win: integer, gap: integer }|nil
function View:across(win, gap)
  if self.renderer.across then
    return self.renderer:across(win, gap)
  end
  return nil
end

---The filler layer of the diff (duet.review.pad): it lays out the blocks facing filler lines for
---the virtual lines of every owner's pad, so an owner gives it to its Pad. Nil for a renderer
---without across().
---@return duet.review.Layer|nil
function View:layer()
  if not self.renderer.across then
    return nil
  end
  if not self.filler_layer then
    self.filler_layer = require("duet.review.pad").Layer.new(function(win, gap)
      return self:across(win, gap)
    end)
  end
  return self.filler_layer
end

---Put the blank lines `blank` of an owner's pad (tagged `tag`, duet.review.pad) after the text
---of the annotation drawn below row `row` of `buf`, in place of those of that pad it had (an
---empty `blank`: drops them), in the text's own mark: the pad's `fit` (duet.review.Fit), so
---its blank lines come after the note on screen. With no text there, the annotator draws them
---in a mark of their own. It keeps them until the pad drops them, and puts them back after the
---text each time it draws the annotations again (a note added, edited or deleted there). False
---without annotations (no store): the pad draws a mark of its own.
---@param buf integer
---@param row integer
---@param blank table[]
---@param tag string
---@return boolean
function View:fit(buf, row, blank, tag)
  if self.annotator then
    return self.annotator:fit(buf, row, blank, tag)
  end
  return false
end

---Draw the panel, or the header without one. With `follow`, the panel's cursor goes to the
---current file.
---@param follow? boolean
function View:render(follow)
  if self.panel then
    self.panel:render(follow)
  elseif self.header then
    self.header:render()
  end
end

---The header's window (a view without a panel), nil without one.
---@return integer|nil
function View:header_window()
  return self.header and self.header:window() or nil
end

---Load the file's own buffer for the new side of `file`, at `path`, silently (see
---duet.buf.load_file()). When it can't be (a swap file: another Neovim edits it, or a session
---crashed; or another error), warn that a read-only copy is shown instead: once per view
---and file, while it can't.
---@private
---@param file duet.review.File
---@param path string
---@return boolean loaded
function View:load_real(file, path)
  self.copies = self.copies or {}
  local buf, err, kind = require("duet.buf").load_file(path)
  if buf then
    self.copies[file.path] = nil
    return true
  end
  if self.copies[file.path] then
    return false
  end
  self.copies[file.path] = true
  local util = require("duet.util")
  local msg
  if kind == "swap" then
    msg = ("review: %s has a swap file (another Neovim, or a crashed session); showing a read-only copy. "):format(
      file.path
    ) .. ":edit it to recover or delete the swap file"
  else
    msg = util.error_line(("review: cannot load %s"):format(file.path), err) .. "; showing a read-only copy"
  end
  util.notify(msg, vim.log.levels.WARN)
  return false
end

---Show the file at `index` in the renderer, once its contents are read. A file asked for
---later wins over one still being read: then `done` is not called. The file being read, asked
---for again (e.g. an owner's on_select calls show() for the entry `<CR>` opens) with no other
---one asked for since, from the same listing and source, is not read again: `done` joins that
---read, called after those already waiting on it.
---@param index integer
---@param done? fun(ok: boolean) once the file is shown, or could not be
function View:open_file(index, done)
  local file = self.files and self.files[index]
  if not file or self.closed then
    return
  end
  local reading = self.reading
  if
    reading
    and reading.gen == self.file_gen
    and reading.index == index
    and reading.files == self.files
    and reading.source == self.source
  then
    table.insert(reading.waiters, done or false)
    self.index = index
    self:render(true)
    return
  end
  self.index = index
  self.file_gen = self.file_gen + 1
  local gen = self.file_gen
  -- The reads and the labels come from the same source, even if `R` replaces it meanwhile.
  local source = self.source
  reading = { gen = gen, index = index, files = self.files, source = source, waiters = { done or false } }
  self.reading = reading
  -- Every caller waiting on this read, in the order they asked, once it has ended.
  local function finish(ok)
    if self.reading == reading then
      self.reading = nil
    end
    -- One that throws does not keep the others waiting.
    for _, waiter in ipairs(reading.waiters) do
      if waiter then
        local called, err = pcall(waiter, ok)
        if not called then
          require("duet.log").warn("review: open_file: done: %s", err)
        end
      end
    end
  end
  self:render(true)
  -- The file's own buffer, when the source gives one.
  local real = source:real_path(file)
  local old, new
  local left, failed = real and 1 or 2, false
  local function got(which)
    return function(lines, err)
      if failed or self.closed or gen ~= self.file_gen then
        return
      end
      if not lines then
        failed = true
        -- The renderer still shows the file it showed: so does the panel; no page stays.
        if self:page_shown() then
          self:leave_page()
        else
          self.index = self:index_of(self.shown) or self.index
        end
        self:render(true)
        require("duet.util").notify(("review: %s: %s"):format(file.path, err), vim.log.levels.ERROR)
        finish(false)
        return
      end
      if which == "old" then
        old = lines
      else
        new = lines
      end
      left = left - 1
      if left > 0 then
        return
      end
      if real and not self:load_real(file, real) then
        -- A read-only copy of the file instead, read as a review of the worktree without
        -- its buffer would.
        real, left = nil, 1
        source:new_lines(file, got("new"))
        return
      end
      local old_label, new_label = source:labels()
      local before = self:tab_windows()
      local called, ok, open_err = pcall(self.renderer.open, self.renderer, file, old, new or {}, {
        old_label = old_label,
        new_label = new_label,
        real_path = real,
      })
      if not called then
        ok, open_err = nil, require("duet.util").error_line("review: cannot show the file", ok)
      end
      if ok then
        self.shown, self.stale, self.showing_page = file.path, false, false
        if self.annotator then
          self.annotator:render()
        end
        local watched, watch_err = pcall(self.watch_relines, self)
        if not watched then
          require("duet.log").warn("review: relined triggers: %s", watch_err)
        end
        if self.on_shown then
          local shown_ok, shown_err = pcall(self.on_shown, self, file.path)
          if not shown_ok then
            require("duet.log").warn("review: on_shown: %s", shown_err)
          end
        end
        -- A renderer that opened a window (one closed with `:q`, or the other side of a file
        -- shown alone before) split another one, e.g. the panel when it was the tab's last:
        -- the panel's width and the diff's halves again (and the header fits its lines).
        local opened = vim.tbl_filter(function(win)
          return not before[win]
        end, vim.tbl_keys(self:tab_windows()))
        if #opened > 0 then
          self:layout()
        end
        if self.header then
          self.header:render()
        end
      else
        -- The renderer still shows the file it showed: so does the panel; no page stays.
        if self:page_shown() then
          self:leave_page()
        else
          self.index = self:index_of(self.shown) or self.index
        end
        self:render(true)
        require("duet.util").notify(open_err or "review: cannot show the file", vim.log.levels.ERROR)
      end
      finish(ok == true)
    end
  end
  source:old_lines(file, got("old"))
  if not real then
    source:new_lines(file, got("new"))
  end
end

---Watch what may make the sides of the file shown pair other lines, each calling relined():
---a change of a shown buffer that can be edited in Normal mode, the end of Insert mode in one
---(not each key typed), the file read again (|:checktime|, which triggers no TextChanged while
---the buffer is not the current one), another 'diffopt' and another 'fillchars' (the character
---of the filler layer's drawn filler lines, duet.review.pad). Once per file shown, in place of
---the last file's. The buffer events are not tied to the buffers shown now: relined() takes
---those of a buffer the diff's windows show when they come (one put there by `:edit` too).
---@private
function View:watch_relines()
  if self.relined_group then
    pcall(vim.api.nvim_del_augroup_by_id, self.relined_group)
  end
  relined_groups = relined_groups + 1
  local group = vim.api.nvim_create_augroup("duet.review.relined." .. relined_groups, { clear = true })
  self.relined_group = group
  vim.api.nvim_create_autocmd({ "TextChanged", "InsertLeave", "FileChangedShellPost" }, {
    group = group,
    desc = "duet: the review's sides may pair other lines",
    callback = function(ev)
      self:relined(ev.buf, ev.event == "TextChanged", ev.event ~= "FileChangedShellPost")
    end,
  })
  vim.api.nvim_create_autocmd("OptionSet", {
    group = group,
    pattern = { "diffopt", "fillchars" },
    desc = "duet: the review's sides may pair other lines, or their filler lines change",
    callback = function()
      self:relined()
    end,
  })
end

---The sides of the file shown may pair other lines (see watch_relines()): the annotator pads
---the annotations' text again, then the owner hears of it (ViewOpts.on_relined).
---@private
---@param buf? integer the buffer that changed, nil for none (a 'diffopt' or 'fillchars')
---@param changed? boolean `buf`'s text changed in Normal mode (TextChanged)
---@param typed? boolean `buf` changed (TextChanged, InsertLeave), not read again (FileChangedShellPost)
function View:relined(buf, changed, typed)
  local path = self.shown
  if self.closed or not path then
    return
  end
  -- A buffer the diff does not show, or one that cannot be edited (a side read from git), is
  -- not the file's own.
  if buf then
    if not (vim.api.nvim_buf_is_valid(buf) and vim.bo[buf].modifiable) then
      return
    end
    local wins = self.renderer:windows()
    local function shows(win)
      return win and vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) == buf
    end
    if not (shows(wins.old) or shows(wins.new)) then
      return
    end
  end
  if self.annotator then
    local ok, err = pcall(self.annotator.relined, self.annotator, buf, changed)
    if not ok then
      require("duet.log").warn("review: the annotations' pad: %s", err)
    end
  end
  if self.on_relined then
    local ok, err = pcall(self.on_relined, self, path, { buf = buf, typed = typed == true })
    if not ok then
      require("duet.log").warn("review: on_relined: %s", err)
    end
  end
end

---The index of the file at `path`, if listed.
---@private
---@param path? string
---@return integer|nil
function View:index_of(path)
  for i, file in ipairs(self.files or {}) do
    if file.path == path then
      return i
    end
  end
  return nil
end

---The next file from `from`, `step` 1 or -1, wrapping; with the filter on, the next one not
---reviewed. Nil when there is none.
---@private
---@param from integer
---@param step integer
---@return integer|nil
function View:next_index(from, step)
  local n = self.files and #self.files or 0
  for k = 1, n do
    local i = (from - 1 + k * step) % n + 1
    if not self.filter or not self.reviewed[self.files[i].path] then
      return i
    end
  end
  return nil
end

---Go to the next file (`step` 1) or the previous one (-1).
---@param step integer
function View:step(step)
  if not self.files or #self.files == 0 then
    return
  end
  local i = self:next_index(self.index or 0, step)
  if not i then
    require("duet.util").notify("review: every file is reviewed")
  elseif i ~= self.index then
    self:open_file(i)
  end
end

---The outline entry under the panel's cursor, when the panel is the current window: its index
---in the outline and the entry.
---@private
---@return integer|nil index
---@return duet.review.OutlineEntry|nil entry
function View:panel_entry()
  if not self.panel then
    return nil, nil
  end
  return self.panel:entry_under_cursor()
end

---The file index of the entry under the panel's cursor, when the panel is the current window
---and the entry's file is listed.
---@private
---@return integer|nil
function View:panel_index()
  local _, entry = self:panel_entry()
  return entry and self:index_of(entry.file) or nil
end

---The index of the entry of the owner's outline under the panel's cursor, when the panel is the
---current window; nil otherwise, or without an outline of the owner's.
---@return integer|nil
function View:entry_under_cursor()
  if not self.outline then
    return nil
  end
  return (self:panel_entry())
end

---Call the owner's `on_select` of the entry at `i`, showing an error it raises.
---@private
---@param i integer
---@param opts duet.review.SelectOpts
function View:selected(i, opts)
  local outline = self.outline
  if outline and outline.on_select then
    local ok, err = pcall(outline.on_select, i, opts)
    if not ok then
      local util = require("duet.util")
      util.notify(util.error_line("review: on_select", err), vim.log.levels.ERROR)
    end
  end
end

---@class duet.review.SelectOpts
---@field focus boolean false: the focus stays in the panel (a click); true: it goes to the diff
---(`<CR>`)

---Open the file of the entry under the panel's cursor and go to its diff, at the entry's line
---if it has one (`<CR>`); an entry without a line leaves the cursor to the owner's `on_select`
---(an explanation's step: its line as edits moved it; before the files are listed, line 1 is
---queued until on_select's own show() replaces it). An entry of the owner's outline becomes
---current, then its `on_select` is called. An entry without a file (a heading) shows nothing
---else. With `opts.focus = false` (a click) the cursor moves in the diff's window and the focus
---stays in the panel. An entry whose file is not in the review is an error. Before the files are
---listed, an entry of the file list is a warning; an owner's entry is shown once they are.
---@param opts? { focus?: boolean }
function View:open_under_cursor(opts)
  local select_opts = { focus = not (opts and opts.focus == false) }
  local focus = select_opts.focus
  local i, entry = self:panel_entry()
  if not (i and entry) then
    return
  end
  local util = require("duet.util")
  if not entry.file then
    if self.outline then
      self.outline.current = i
      self:render(true)
      self:selected(i, select_opts)
    end
    return
  end
  if self:awaiting_files() and self.outline then
    -- An entry of the owner's: shown once the files are listed (show() waits for them).
    self.outline.current = i
    self:render(true)
    if focus then
      pcall(vim.api.nvim_set_current_win, self:diff_window())
    end
    self:show(entry.file, entry.side or "+", entry.line or 1, nil, { focus = focus })
    self:selected(i, select_opts)
    return
  end
  if not self.files then
    -- Still loading, or the listing failed: no entry's file can be told apart from one not
    -- in the review.
    util.notify("review: the files are not listed yet", vim.log.levels.WARN)
    return
  end
  local index = self:index_of(entry.file)
  if not index then
    util.notify(("review: %s is not in the review"):format(entry.file), vim.log.levels.ERROR)
    return
  end
  local outline = self.outline
  if outline then
    outline.current = i
    self:render(true)
  end
  local function go()
    if not entry.line then
      return
    end
    local ok, err
    if focus then
      ok, err = self.renderer["goto"](self.renderer, entry.side or "+", entry.line)
    else
      ok, err = self:place_cursor(entry.side or "+", entry.line)
    end
    if not ok then
      util.notify(err or "review: cannot go there", vim.log.levels.ERROR)
    end
  end
  if focus then
    pcall(vim.api.nvim_set_current_win, self:diff_window())
  end
  if index ~= self.index or self.stale or self.shown ~= self.files[index].path then
    self:open_file(index, function(ok)
      if ok then
        go()
      end
    end)
  else
    go()
  end
  self:selected(i, select_opts)
end

---Whether the mouse is on the line of the panel's cursor, on that line's row, with the panel the
---current window: where a press on an entry puts the cursor. Below the last line, getmousepos()
---gives the last line, whose row is not the one under the mouse.
---@private
---@return boolean
function View:mouse_on_cursor_line()
  local win = self:panel_window()
  if not win or vim.api.nvim_get_current_win() ~= win then
    return false
  end
  local pos = vim.fn.getmousepos()
  if pos.winid ~= win or pos.line < 1 or vim.api.nvim_win_get_cursor(win)[1] ~= pos.line then
    return false
  end
  -- The panel neither wraps nor folds, and has no virtual lines: line l is on row
  -- l - topline + 1 below a 'winbar', however far it is scrolled sideways.
  local info = vim.fn.getwininfo(win)[1]
  return pos.line - info.topline + 1 + info.winbar == pos.winrow
end

---Open the entry clicked in the panel (a left click's release), as `<CR>` does, the focus
---staying in the panel. Nothing when the release is not on a line of the panel's text (another
---window, or below the last line, where the press put the cursor on the last line), nor after a
---drag, which started Visual mode. It checks that the panel is the current window and that the
---release is on the line of the panel's cursor (where a press on an entry puts it), on that
---line's row; it cannot tell where the press was, so a release over the cursor's line after a
---press elsewhere (e.g. a window separator dragged there) opens that entry.
function View:click()
  self.clicked = nil
  -- A drag's release can come before Visual mode is seen (the mapping is Normal mode's): by now
  -- it is.
  if vim.api.nvim_get_mode().mode ~= "n" or not self:mouse_on_cursor_line() then
    return
  end
  local index = self:panel_entry()
  if not index then
    return
  end
  local pos = vim.fn.getmousepos()
  self.clicked = { index = index, row = pos.screenrow, col = pos.screencol }
  self:open_under_cursor({ focus = false })
end

-- The on_key namespace that keeps the rest of a panel's double click (see keep_multiclick()).
local multiclick_ns = vim.api.nvim_create_namespace("duet.review.multiclick")

---Drop the rest of a double click that moved the focus out of the panel: the next presses
---(`<3-LeftMouse>`, `<4-LeftMouse>`) and the drags and releases of the left button with a
---count, which the panel's buffer-local mappings no longer see and which would select text in
---Visual mode where they land. Any other key typed, a new single click among them, ends it.
local function keep_multiclick()
  vim.on_key(function(_, typed)
    if typed == "" then
      return nil -- not typed, e.g. keys the view's own work fed
    end
    -- With modifiers too, which keytrans() puts before the count (`<S-3-LeftMouse>`).
    local kind = vim.fn.keytrans(typed):match("^<[%u%-]*[234]%-Left(%u%l+)>$")
    if kind == "Mouse" or kind == "Drag" or kind == "Release" then
      return ""
    end
    vim.on_key(nil, multiclick_ns)
    return nil
  end, multiclick_ns)
end

---Open the entry double-clicked in the panel (the press of a double, triple or quadruple left
---click), as `<CR>` does, the focus moving to the diff, and drop the rest of the click. It is
---the entry the click's first release opened (see click()), on which the panel's cursor stays,
---though its row may have changed since (an explanation's description above it): Neovim counts
---the presses of one cell only, so a press on that cell opens it. Nothing where the first
---release opened nothing; a heading is made current.
function View:multi_click()
  local clicked = self.clicked
  if not clicked or vim.api.nvim_get_current_win() ~= self:panel_window() then
    return
  end
  local pos = vim.fn.getmousepos()
  if pos.screenrow ~= clicked.row or pos.screencol ~= clicked.col or self:panel_entry() ~= clicked.index then
    return
  end
  self:open_under_cursor()
  keep_multiclick()
end

---Mark the file reviewed, or not (`r`): the one under the panel's cursor, else the current
---one. Once marked, the next file opens.
function View:toggle_reviewed()
  local index = self:panel_index() or self.index
  local file = index and self.files and self.files[index]
  if not file then
    return
  end
  ---@cast index -? -- `file` needs it
  self.reviewed[file.path] = (not self.reviewed[file.path]) or nil
  if not self.reviewed[file.path] then
    return self:render(true)
  end
  local i = self:next_index(index, 1)
  if i and i ~= self.index then
    self:open_file(i)
  else
    self:render(true)
  end
end

---List only the files not reviewed, or all of them (`F`).
function View:toggle_filter()
  self.filter = not self.filter
  self:render(true)
end

---List the files again and show the current one, or the first (none while an owner's page is
---shown: it stays). Reviewed marks of the files still listed are kept.
---@package
function View:load()
  self.load_gen = self.load_gen + 1
  local gen = self.load_gen
  self.loading = gen
  local keep = self.files and self.index and self.files[self.index] and self.files[self.index].path
  -- Listed again: the icons too (a provider set up again in place since, #612).
  self.icon_cache = {}
  self.source:describe(function(description, err)
    if self.closed or gen ~= self.load_gen then
      return
    end
    self.described = description and description.label or nil
    self.label = self.described or ("error: " .. tostring(err))
    self:render()
  end)
  -- The files listed (duet.review.File[], the context files added), or nil and why.
  local function listed(files, err)
    self.loading = nil
    -- A show() asked for before the files were listed: done now, in place of the first file.
    local pending = self.pending_show
    self.pending_show = nil
    local function show_pending()
      if pending then
        self:show(pending.path, pending.side, pending.line, pending.done, pending.opts)
      end
    end
    if not files then
      self.error = err or "review: cannot list the files"
      require("duet.util").notify(err or "review: cannot list the files", vim.log.levels.ERROR)
      self:render()
      return show_pending()
    end
    self.error = nil
    local reviewed, index = {}, nil
    for i, file in ipairs(files) do
      reviewed[file.path] = self.reviewed[file.path]
      if file.path == keep then
        index = i
      end
    end
    -- The renderer still shows its file, of the old list, until it shows another one: a
    -- failure to show one marks that one in the panel.
    self.files, self.reviewed, self.index, self.stale = files, reviewed, nil, self.shown ~= nil
    -- A file still being read is of the old list.
    self.file_gen = self.file_gen + 1
    self:report_hidden()
    if #files == 0 and self.showing_page then
      -- An owner's page shown stays (an explanation's): no file of the old list to take away.
      self:render()
      return show_pending()
    end
    if #files == 0 then
      -- Nothing to show: the diff of a file no longer listed goes.
      local closed, close_err = self:close_renderer()
      if closed then
        self.shown, self.stale = nil, false
        if self.annotator then
          self.annotator:render()
        end
      else
        ---@cast close_err string
        require("duet.util").notify(close_err, vim.log.levels.ERROR)
      end
      self:render()
      return show_pending()
    end
    -- The same file, else the first one (not reviewed, with the filter on).
    local first = index or self:next_index(0, 1) or 1
    local pending_index = pending and self:index_of(pending.path)
    if pending and pending_index then
      -- When it cannot be shown, the first file is, as without it.
      return self:show(pending.path, pending.side, pending.line, function(ok)
        if not ok and not self.closed and self.shown == nil and first ~= pending_index then
          self:open_file(first)
        end
        if pending.done then
          pending.done(ok)
        end
      end, pending.opts)
    end
    -- A pending file not listed is a warning.
    show_pending()
    -- An owner's page shown stays (an explanation's overview): no file replaces it, the panel
    -- lists the files.
    if self.showing_page then
      self:render()
    else
      self:open_file(first)
    end
  end
  self.source:files(function(files, err)
    if self.closed or gen ~= self.load_gen then
      return
    end
    local unlisted = files and self:unlisted_annotated(files) or {}
    if #unlisted == 0 or not self.source.context_files then
      self.gone = {}
      return listed(files, err)
    end
    -- Files the store has annotations on that the review does not list: those the new side has
    -- are listed after them, as context files; the others are gone.
    self.source:context_files(unlisted, function(extra, extra_err)
      if self.closed or gen ~= self.load_gen then
        return
      end
      self.gone = {}
      if not extra then
        require("duet.log").warn("review: cannot list the annotated files: %s", extra_err)
        require("duet.util").notify(
          ("review: cannot list the annotated files: %s"):format(extra_err),
          vim.log.levels.WARN
        )
        return listed(files)
      end
      local found = {}
      for _, file in ipairs(extra) do
        found[file.path] = true
        files[#files + 1] = file
      end
      for _, path in ipairs(unlisted) do
        if not found[path] then
          self.gone[path] = true
        end
      end
      listed(files)
    end)
  end)
end

---The files the store has annotations on that `files` does not list, in the store's order.
---@private
---@param files duet.review.File[]
---@return string[]
function View:unlisted_annotated(files)
  if not self.store then
    return {}
  end
  local seen = {}
  for _, file in ipairs(files) do
    seen[file.path] = true
  end
  return vim.tbl_filter(function(path)
    return not seen[path]
  end, self.store:files())
end

---Why annotation `a` cannot be shown in the review, nil when it can: the files are not listed
---(yet), its file is not listed (or not a file the new side has, see load()), or it is on the side
---a file shown alone does not show (the renderer's alone_side(): the old side of a context or an
---added file, the new side of a deleted one).
---@private
---@param a duet.Annotation
---@return string|nil
function View:hidden_reason(a)
  local index = self:index_of(a.file)
  if not index then
    if self:awaiting_files() then
      return "review: the files are still being listed"
    elseif not self.files then
      return "review: the files could not be listed"
    elseif self.gone and self.gone[a.file] then
      local _, new = self.source:labels()
      return ("review: %s is not in %s: its annotation cannot be shown"):format(a.file, new)
    end
    return ("review: %s is not in this review"):format(a.file)
  end
  local file = self.files[index]
  local alone = not a.file_level and self.renderer and self.renderer.alone_side and self.renderer:alone_side(file)
  -- A file shown alone: a line of its other side (context lines are on the new side).
  if alone and (a.side == "-") ~= (alone == "-") then
    local lines = a.end_line and ("%d-%d"):format(a.start_line, a.end_line) or tostring(a.start_line)
    if file.context then
      return ("review: %s:%s (-) is on the old side of a file shown for context only"):format(a.file, lines)
    end
    local where = alone == "+" and "the old side of an added file" or "the new side of a deleted file"
    return ("review: %s:%s (%s) is on %s, shown alone"):format(a.file, lines, a.side, where)
  end
  return nil
end

---After a listing: a message with how many annotations cannot be shown, when there are any and
---the count is new (the first listing, or another count than at the last one).
---@private
function View:report_hidden()
  if not self.store then
    return
  end
  local count = 0
  for a in self.store:each() do
    if self:hidden_reason(a) then
      count = count + 1
    end
  end
  if count > 0 and count ~= self.hidden_count then
    require("duet.util").notify(
      ("review: %d annotation%s cannot be shown here; @ lists them and says why"):format(
        count,
        count == 1 and "" or "s"
      ),
      vim.log.levels.WARN
    )
  end
  self.hidden_count = count
end

---Resolve the spec again (when the view has one) and list the changes again (`R`).
function View:reload()
  if not self.spec then
    return self:load()
  end
  self.reload_gen = self.reload_gen + 1
  local gen = self.reload_gen
  -- Resolving from now on: a show() before the files are listed waits for it.
  self.resolving = true
  require("duet.review.source").resolve(self.spec, function(source, err)
    -- A later `R` wins over this one.
    if self.closed or gen ~= self.reload_gen then
      return
    end
    self.resolving = false
    if not source then
      require("duet.util").notify(err or "review: cannot reload", vim.log.levels.ERROR)
      -- A show() that waited for the listing, unless an earlier one is still in flight: not
      -- listed (a warning).
      local pending = not self:awaiting_files() and self.pending_show or nil
      if pending then
        self.pending_show = nil
        self:show(pending.path, pending.side, pending.line, pending.done, pending.opts)
      end
      return
    end
    self.source = source
    self:use_store(M.open_store(source))
    self:load()
  end)
end

---Where the cursor is in the review (see duet.Renderer), nil outside the diff windows
---or on a side with no lines.
---@return { side: duet.Side, line: integer }|nil
function View:cursor_location()
  return self.renderer:cursor_location()
end

---Map the view's keys on `buf`: the panel (`panel`) or a scratch diff buffer.
---@package
---@param buf integer
---@param panel boolean
function View:map_keys(buf, panel)
  local function map(lhs, fn, desc, mode)
    vim.keymap.set(mode or "n", lhs, fn, { buffer = buf, nowait = true, desc = "duet: " .. desc })
  end
  -- Without a panel, there is nothing to show, mark or filter.
  for _, key in ipairs(VIEW_KEYS) do
    if not key.panel or self.has_panel then
      map(K.lhs[key.name], function()
        key.run(self)
      end, key.desc)
    end
  end
  if panel then
    map(K.lhs.open, function()
      self:open_under_cursor()
    end, "open the file under the cursor")
    map(K.mouse.click, function()
      self:click()
    end, "open the entry clicked")
    -- A double click opens with the focus moved, and no count selects text (Visual mode).
    for _, multi in ipairs(K.mouse.multi) do
      map(multi.press, function()
        self:multi_click()
      end, "open the entry double-clicked")
      map(multi.drag, "<Nop>", "the rest of a double click")
      map(multi.release, "<Nop>", "the rest of a double click")
    end
  end
  for _, key in ipairs(ANNOTATE_KEYS) do
    vim.keymap.set(key.mode, key.lhs, function()
      key.run(self)
    end, { buffer = buf, nowait = true, desc = "duet: " .. key.desc })
  end
  for _, key in ipairs(self.keys) do
    map(key.lhs, function()
      key.run(self)
    end, key.desc)
    if key.visual then
      map(key.lhs, function()
        key.visual(self)
      end, key.desc, "x")
    end
  end
end

---The lines of the help (`?`): HELP with the keys of the view's owner after `?`, without the
---panel's keys when there is no panel. The line of a single key the owner replaces (`r`, …)
---goes, and so do the lines of the file's own buffer when the source never shows it
---(SourceLike.own_buffer).
---@return string[]
function View:help()
  local lines, extra, owned, real, plain = {}, {}, {}, {}, {}
  local plain_keys = plain_extra()
  for _, key in ipairs(self.keys) do
    extra[#extra + 1] = ("  %-15s%s"):format(key.lhs, key.desc)
    owned[key.lhs] = true
    if vim.tbl_contains(REAL_EXTRA, key.lhs) then
      -- A key of the panel's (`r`) is on the own buffer's line already, with a panel.
      if not (self.has_panel and PANEL_OWN[key.lhs]) then
        real[#real + 1] = key.lhs
      end
    elseif vim.tbl_contains(plain_keys, key.lhs) then
      plain[#plain + 1] = key.lhs
    end
  end
  ---Whether `line` is the line of a single key the owner replaces.
  ---@param line string
  ---@return boolean
  local function replaced(line)
    -- The key column: two blanks, then 15 cells.
    local lhs = vim.startswith(line, "  ") and vim.trim(line:sub(3, 17)) or ""
    return lhs ~= "" and not lhs:find(" ", 1, true) and owned[lhs] == true
  end
  -- Without a panel, its keys are not mapped.
  local help = self.has_panel and HELP or vim.tbl_filter(function(line)
    return not PANEL_HELP[line]
  end, HELP)
  -- A review that never shows a file's own buffer (a document) has none of its keys (#624).
  local own = not self.source.own_buffer or self.source:own_buffer()
  for _, line in ipairs(help) do
    if not self.has_panel and line == OWN_HELP then
      line = OWN_HELP_NO_PANEL
    end
    if line == OWN_HELP or line == OWN_HELP_NO_PANEL then
      if own then
        lines[#lines + 1] = line
        if #real > 0 then
          lines[#lines + 1] = "  and <LocalLeader> before " .. table.concat(real, " ")
        end
        if #plain > 0 then
          lines[#lines + 1] = "  and " .. table.concat(plain, " ")
        end
      end
    elseif vim.startswith(line, "  " .. K.lhs.help .. " ") then
      if not replaced(line) then
        lines[#lines + 1] = line
      end
      vim.list_extend(lines, extra)
    elseif not replaced(line) then
      lines[#lines + 1] = line
    end
  end
  return lines
end

---Whether the view's key guard lasts (duet.review.ViewOpts.guard_ms).
---@return boolean
function View:guarding()
  return not self.closed and self.guard_until ~= nil and vim.uv.hrtime() < self.guard_until
end

---Ignore every key typed while the view's tab is the current one, for `ms` from now
---(duet.review.ViewOpts.guard_ms), with one notice: the keys may be meant for the window the
---view took the focus from. Keys typed in another tab pass. A key a typed one maps to is
---ignored with it; other keys that are not typed (`:normal`, the view's own work) pass. The
---guard ends after `ms` and when the view goes (stop_guard()).
---@package
---@param ms integer
function View:start_guard(ms)
  local util = require("duet.util")
  self.guard_until = vim.uv.hrtime() + ms * 1e6
  local noticed = false
  -- After a typed key is ignored, until the main loop turns: the keys of its mapping.
  local draining = false
  self.guard_ns = vim.on_key(function(_, typed)
    if not self:guarding() or vim.api.nvim_get_current_tabpage() ~= self.tab then
      return nil
    end
    if typed == "" and not draining then
      return nil
    end
    if not draining then
      draining = true
      vim.schedule(function()
        draining = false
      end)
    end
    if not noticed then
      noticed = true
      -- Not from inside on_key: notify may draw.
      vim.schedule(function()
        util.notify("review: keys ignored for a moment: the review opened while you were typing")
      end)
    end
    return ""
  end)
  self.guard_poll = util.poll(nil, function()
    return not self:guarding()
  end, function()
    self:stop_guard()
  end, { later = true, name = "review: key guard" })
end

---End the view's key guard, if any (see start_guard()). Idempotent.
---@private
function View:stop_guard()
  if self.guard_ns then
    vim.on_key(nil, self.guard_ns)
    self.guard_ns = nil
  end
  if self.guard_poll then
    self.guard_poll:cancel()
    self.guard_poll = nil
  end
end

---The key of the view's owner (duet.review.ViewOpts.keys) mapped to `lhs`, if any.
---@param lhs string
---@return duet.review.ExtraKey|nil
function View:extra_key(lhs)
  for _, key in ipairs(self.keys) do
    if key.lhs == lhs then
      return key
    end
  end
  return nil
end

---What the view shows, for a status line: the source's label, the current file of how many,
---and the number of annotations.
---@return duet.review.Status
function View:status()
  return {
    label = self.label or "loading…",
    index = self.index,
    total = self.files and #self.files or nil,
    annotations = self.store and self.store:count() or 0,
  }
end

---Close the renderer: it leaves its windows with empty buffers.
---@private
---@return boolean|nil ok
---@return string|nil err e.g. leaving a modified file's buffer failed ('nohidden'): nothing is closed
function View:close_renderer()
  local ok, closed, err = pcall(self.renderer.close, self.renderer)
  if not ok then
    return nil, "review: closing the diff failed: " .. tostring(closed)
  end
  if closed == nil and err then
    return nil, err
  end
  self.showing_page = false
  return true
end

---Let go of the view: its renderer, its panel buffer and its keys on real buffers. The tab
---is left alone (see close()). Idempotent.
function View:teardown()
  if self.closed then
    return
  end
  self.closed = true
  self:stop_guard()
  if views[self.tab] == self then
    views[self.tab] = nil
  end
  if self.on_teardown then
    local ok, err = pcall(self.on_teardown, self)
    if not ok then
      require("duet.log").warn("review: on_teardown: %s", err)
    end
  end
  if self.annotator then
    self.annotator:detach()
  end
  if self.filler_layer then
    self.filler_layer:clear()
  end
  if self.relined_group then
    pcall(vim.api.nvim_del_augroup_by_id, self.relined_group)
    self.relined_group = nil
  end
  if self.store then
    -- Saved now, not after the debounce: the store stays open (another view may hold it,
    -- and a review opened again gets it), but its file is up to date once the review closes.
    local flushed, flush_err = self.store:flush()
    if not flushed then
      require("duet.log").warn("%s", flush_err)
    end
  end
  local ok, err = self:close_renderer()
  if not ok then
    require("duet.log").warn("review: %s", err)
  end
  overlay:release_all(self)
  if self.panel then
    self.panel:delete()
  end
  if self.header then
    self.header:delete()
  end
end

---Close the review and its tab (`q`). In the last tab, an empty buffer is left instead.
---@return boolean|nil ok
---@return string|nil err
function View:close()
  if self.closed then
    return true
  end
  local tab = self.tab
  if vim.api.nvim_tabpage_is_valid(tab) then
    if #vim.api.nvim_list_tabpages() > 1 then
      local ok, err = pcall(vim.cmd.tabclose, vim.api.nvim_tabpage_get_number(tab))
      if not ok then
        local util = require("duet.util")
        local msg = util.error_line("review: cannot close the tab", err)
        util.notify(msg, vim.log.levels.ERROR)
        return nil, msg
      end
    else
      -- The renderer first: it puts empty scratch buffers in its windows, which enew leaves.
      -- When it cannot (a modified file's buffer with 'nohidden'), the review stays as it is.
      local closed, close_err = self:close_renderer()
      if not closed then
        ---@cast close_err string
        require("duet.util").notify(close_err, vim.log.levels.ERROR)
        return nil, close_err
      end
      self:teardown()
      local ok, err = pcall(function()
        vim.api.nvim_set_current_win(vim.api.nvim_tabpage_list_wins(tab)[1])
        vim.cmd.enew()
        vim.cmd("silent! only")
      end)
      if not ok then
        require("duet.log").warn("review: cannot clear the last tab: %s", err)
      end
    end
  end
  self:teardown()
  return true
end

---Make the view exclusive, or no longer: while it is, no other view of its annotation store
---opens (see duet.review.ViewOpts.exclusive).
---@param on boolean
function View:set_exclusive(on)
  self.exclusive = on and true or false
end

---Mark the view superseded: a newer review of its owner took its place, though the view could
---not close. It no longer stands in the way of others (see M.conflict()) and is not exclusive.
function View:supersede()
  self.superseded = true
  self.exclusive = false
end

---Why a view of `source` cannot open now: an open view of the same annotation store is
---exclusive, or `exclusive` is asked for and such a view is open. nil when it can. open()
---checks it; an owner asks first to fail before it changes anything else. Views in `alongside`
---(unless exclusive) and superseded views (View:supersede()) are not in the way.
---@param source duet.review.SourceLike
---@param exclusive boolean
---@param alongside? duet.review.View[] views that do not stand in the way of an exclusive one,
---e.g. those its owner closes or supersedes before it opens
---@return string|nil err
---@return duet.review.View|nil view the view in the way
function M.conflict(source, exclusive, alongside)
  alongside = alongside or {}
  local key = key_of(source)
  if not key then
    return nil
  end
  for tab, view in pairs(views) do
    local allowed = view.superseded or (vim.tbl_contains(alongside, view) and not view.exclusive)
    if not view.closed and not allowed and view.store_key == key and vim.api.nvim_tabpage_is_valid(tab) then
      local number = vim.api.nvim_tabpage_get_number(tab)
      if view.exclusive then
        return ("review: an agent waits for a review of the same changes or document in tab %d: finish it first"):format(
          number
        ),
          view
      elseif exclusive then
        return ("review: the same changes or document are open for review in tab %d: close it first"):format(number),
          view
      end
    end
  end
  return nil
end

---Open the review of `source` in a new tab, with the focus on the file panel (without one: on
---the diff's new side). The files and their contents load in the background. Fails, without
---a tab, when the view and an open view of the same annotation store cannot be open together
---(duet.review.ViewOpts.exclusive). Internal to the review session (duet.review.session), its
---only owner, which opens the store first (M.open_store()) and gives its own `q`: without
---`opts.store` and `opts.store_error` it throws. The view maps no close key of its own.
---@param source duet.review.SourceLike
---@param opts? duet.review.ViewOpts
---@return duet.review.View|nil view
---@return string|nil err
function M.open(source, opts)
  opts = opts or {}
  if opts.store == nil and opts.store_error == nil then
    error("review.ui.open: opts.store or opts.store_error is required (see open_store())", 2)
  end
  local conflict_err = M.conflict(source, opts.exclusive == true)
  if conflict_err then
    return nil, conflict_err
  end
  local factory = opts.renderer or require("duet.review.render.native").new
  ensure_autocmds()
  define_highlights()
  local prev_tab = vim.api.nvim_get_current_tabpage()
  vim.cmd.tabnew()
  local tab = vim.api.nvim_get_current_tabpage()
  local win = vim.api.nvim_get_current_win()
  local empty = vim.api.nvim_win_get_buf(win)
  local self = setmetatable({
    tab = tab,
    source = source,
    spec = opts.spec,
    description = opts.description,
    description_markdown = opts.description_markdown,
    outline = opts.panel ~= false and opts.outline and vim.tbl_extend("force", {}, opts.outline) or nil,
    reviewed = {},
    filter = false,
    closed = false,
    has_panel = opts.panel ~= false,
    load_gen = 0,
    file_gen = 0,
    reload_gen = 0,
    keys = opts.keys or {},
    on_teardown = opts.on_teardown,
    on_shown = opts.on_shown,
    on_relined = opts.on_relined,
    exclusive = opts.exclusive == true,
    superseded = false,
  }, View)
  local ok, err = pcall(function()
    -- The diff windows show an empty scratch buffer until the first file opens.
    local placeholder = vim.api.nvim_create_buf(false, true)
    vim.bo[placeholder].bufhidden = "wipe"
    vim.api.nvim_win_set_buf(win, placeholder)
    if vim.api.nvim_buf_get_name(empty) == "" and not vim.bo[empty].modified and #vim.fn.win_findbuf(empty) == 0 then
      pcall(vim.api.nvim_buf_delete, empty, { force = true })
    end
    if self.has_panel then
      self.panel = require("duet.review.panel").Panel.new({
        tab = tab,
        model = function()
          return self:model()
        end,
        on_buffer = function(buf)
          self:map_keys(buf, true)
        end,
        anchor = function()
          -- The new window when a context file is shown alone.
          local wins = self.renderer:windows()
          return wins.old or wins.new
        end,
      })
    end
    self.renderer = factory({
      win = win,
      on_buffer = function(buf, real)
        if real then
          -- The view's keys on the file's own buffer, shown on its new side.
          overlay:hold(buf, self)
        else
          self:map_keys(buf, false)
        end
      end,
      on_release = function(buf)
        -- The view no longer shows the file's own buffer: once no view does, the keys are
        -- what they were.
        overlay:release(buf, self)
      end,
    })
    self:use_store(opts.store, opts.store_error)
    if self.panel then
      self:show_panel(true)
    else
      -- The diff's new side, else (a renderer without windows before its first file) the
      -- tab's first window.
      local new = self:diff_window()
      if not new or not self:in_tab(new) then
        new = vim.api.nvim_tabpage_list_wins(tab)[1]
      end
      -- The label and the description, across the top of the tab.
      self.header = require("duet.review.header").Header.new({
        model = function()
          return self:model()
        end,
        on_buffer = function(buf)
          self:map_keys(buf, false)
        end,
      })
      self.header:show()
      vim.api.nvim_set_current_win(new)
      self:layout()
      self:render()
    end
  end)
  if not ok then
    if self.renderer then
      self:teardown()
    elseif self.panel then
      self.panel:delete()
    end
    if vim.api.nvim_tabpage_is_valid(tab) then
      pcall(vim.cmd.tabclose, vim.api.nvim_tabpage_get_number(tab))
    end
    if vim.api.nvim_tabpage_is_valid(prev_tab) then
      pcall(vim.api.nvim_set_current_tabpage, prev_tab)
    end
    return nil, require("duet.util").error_line("review: cannot open the review", err)
  end
  views[tab] = self
  if (opts.guard_ms or 0) > 0 then
    self:start_guard(opts.guard_ms)
  end
  self:load()
  return self
end

---The review in `tab` (default: the current one), if any.
---@param tab? integer
---@return duet.review.View|nil
function M.current(tab)
  local view = views[tab or vim.api.nvim_get_current_tabpage()]
  return view and not view.closed and view or nil
end

---Draw the annotations and the panel's counts again in every open view whose annotations are
---`store`, e.g. once its owner cleared it or put annotations back.
---@param store duet.Store
function M.redraw_store(store)
  for _, view in pairs(views) do
    if not view.closed and view.store == store then
      if view.annotator then
        view.annotator:render()
      end
      view:render()
    end
  end
end

---Whether an open view's annotations are `store`, e.g. so an owner does not clear a store a
---view shows.
---@param store duet.Store
---@return boolean
function M.store_in_view(store)
  for _, view in pairs(views) do
    if not view.closed and view.store == store then
      return true
    end
  end
  return false
end

---Whether `win` is a diff window of a review. duet.open never opens a file in one (see
---duet.open.facts); it is still a code window when it shows the file's own buffer, so the
---editor's context (`{this}`, `{selection}`, get_context) reads it.
---@param win integer
---@return boolean
function M.is_review_window(win)
  if not vim.api.nvim_win_is_valid(win) then
    return false
  end
  local view = M.current(vim.api.nvim_win_get_tabpage(win))
  if not view or not view.renderer then
    return false
  end
  local wins = view.renderer:windows()
  return win == wins.old or win == wins.new
end

return M
