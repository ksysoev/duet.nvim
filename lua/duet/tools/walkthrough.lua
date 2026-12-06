---@brief The `walkthrough` MCP tool: the agent walks the user through its changes, as an ordered
--- tour (an overview, then groups of steps, each step on a range of a file of the diff, on a range
--- of an unchanged file at the reviewed version (a context step: the review lists it after the
--- changes, shown read-only in one pane) or text only). duet checks the tour against the diff and
--- shows it on a review of the changes (duet.review.walkthrough): the panel lists the steps, the
--- description shows the overview or the current step. The call waits as `request_review`'s does (duet.tools.request_review):
--- duet.review.waiting owns the waiting, one review per agent session across the tools. Its
--- `purpose` says whose changes these are: the agent's own ("changes", the default: the answers
--- are request_review's) or changes the user reviews and the agent must not edit ("review": the
--- answers, and the prompt once the agent stops waiting, ask for answers and review comments). See
--- |duet-tools-walkthrough|.

local M = {}

M.APPROVED = "No annotations. The user approved the changes."
M.CLOSED = "The user closed the review without comments."
-- The answer of a `q` in a review that cannot take annotations (its store failed to open).
M.NO_STORE = "The review could not take annotations: %s. Ask the user for their review."

-- The answers of a walkthrough with `purpose` "review": changes the user reviews, which the
-- agent must not edit (e.g. someone else's pull request).
M.REVIEW_APPROVED = "The user reviewed the changes and left no annotations."
M.REVIEW_CLOSED = "The user closed the review without comments. Do not edit the code under review."
-- Before the annotations (the revdiff text) of a walkthrough with `purpose` "review", in its
-- answer and in the prompt `q` sends once the agent no longer waits.
M.REVIEW_INSTRUCTIONS = "These annotations are the user's review of changes that are not yours to change: "
  .. "never edit the code under review. First answer every question among them: call `show` once with a "
  .. "markdown document, one section per question, each headed by the place it refers to (file:line, or the "
  .. "file). Then turn the other annotations into review comments, each with its file:line and a body, and "
  .. "open them as a draft with `review_document`, revising it until the user approves it."
-- The first line of the prompt of a walkthrough with `purpose` "review", once the agent no
-- longer waits (in place of the review.header option, which asks to address the comments).
M.REVIEW_HEADER = "The user's review of the changes you walked them through. Line refs: (+) new file, "
  .. "(-) old file, ( ) unchanged or document line."

---The prompt of a walkthrough with `purpose` "review" once the agent no longer waits, and of
---`:Duet history resend` of its entry: the header, the instructions and the revdiff text. Pure.
---@param text string the annotations' revdiff text
---@return string
function M.review_prompt(text)
  return M.REVIEW_HEADER .. "\n\n" .. M.REVIEW_INSTRUCTIONS .. "\n\n" .. text
end

-- The values of `purpose`.
local PURPOSES = { changes = true, review = true }

---What the review of a walkthrough answers, and the prompt it sends once the agent no longer
---waits (nil: the default one), for `purpose`.
---@param purpose "changes"|"review"
---@return duet.review.WaitingAnswers answers
---@return duet.review.PromptFn|nil prompt
local function answers_for(purpose)
  local no_store = function(store_err)
    return M.NO_STORE:format(store_err)
  end
  if purpose == "review" then
    return {
      approved = M.REVIEW_APPROVED,
      closed = M.REVIEW_CLOSED,
      no_store = no_store,
      annotated = function(text)
        return M.REVIEW_INSTRUCTIONS .. "\n\n" .. text
      end,
    }, function(text)
      return M.review_prompt(text)
    end
  end
  return {
    approved = M.APPROVED,
    closed = M.CLOSED,
    no_store = no_store,
    -- Questions among them: the instructions to answer them come first.
    annotated = function(text, annotations)
      return require("duet.review.deliver").with_questions(text, annotations)
    end,
  }
end

---The real path of `path`: that of its longest existing parent with the rest appended, so a
---file that no longer exists (a deleted one) still resolves, also under a symlinked directory
---(macOS's /tmp). As review.source's, without its async file system calls: a few stats.
---@param path string absolute and normalized
---@return string|nil
local function real_path(path)
  local rest = {}
  while true do
    local real = vim.uv.fs_realpath(path)
    if real then
      table.insert(rest, 1, real)
      return table.concat(rest, "/")
    end
    local parent = vim.fs.dirname(path)
    if not parent or parent == path then
      return nil
    end
    table.insert(rest, 1, vim.fs.basename(path))
    path = parent
  end
end

---The path of the file of the diff `path` names (a renamed file's new path, also for its old
---one): relative to the session's root, or absolute, made relative to the repository's root;
---else, when the diff has it as given, relative to the repository's root; else `path` (not in the
---diff).
---@param path string
---@param root string the session's root
---@param repo string the repository's root
---@param listed table<string, duet.review.File>
---@return string
local function diff_path(path, root, repo, listed)
  local abs = vim.fs.normalize(path:sub(1, 1) == "/" and path or vim.fs.joinpath(root, path))
  local real_repo = vim.uv.fs_realpath(repo) or repo
  for _, candidate in ipairs({ abs, real_path(abs) or abs }) do
    for _, base in ipairs({ repo, real_repo }) do
      local rel = vim.fs.relpath(base, candidate)
      if rel and listed[rel] then
        return listed[rel].path
      end
    end
  end
  return listed[path] and listed[path].path or path
end

---The repository-relative path of `path` (relative to the session's root, else, when no such
---file is there and the repository's root has one, to the repository's root; or absolute),
---through real paths as diff_path(); nil when it is outside the repository.
---@param path string
---@param root string the session's root
---@param repo string the repository's root
---@return string|nil
local function repo_path(path, root, repo)
  local abs = vim.fs.normalize(path:sub(1, 1) == "/" and path or vim.fs.joinpath(root, path))
  if path:sub(1, 1) ~= "/" and not vim.uv.fs_stat(abs) then
    local from_repo = vim.fs.normalize(vim.fs.joinpath(repo, path))
    if vim.uv.fs_stat(from_repo) then
      abs = from_repo
    end
  end
  local real_repo = vim.uv.fs_realpath(repo) or repo
  for _, candidate in ipairs({ abs, real_path(abs) or abs }) do
    for _, base in ipairs({ repo, real_repo }) do
      local rel = vim.fs.relpath(base, candidate)
      if rel and rel ~= "." then
        return rel
      end
    end
  end
  return nil
end

-- The reads of read_changes() in flight at once: each may run git.
local MAX_READS = 8

---What read_changes() found of a file of the diff: the line count of each side read, and the
---hunks between them (none when a side could not be read). A context file has its new side's
---count only, or `missing` when it cannot be read, and no hunks.
---@class duet.walkthrough.Change: duet.walkthrough.FileCounts
---@field hunks duet.review.Hunk[]

---Read both sides of every file of `files`, a few at a time, and diff each file once both are in
---(one file per callback, so a large diff does not hold the editor in one turn); then call `cb`
---with the changes by path. A file `needed` names that cannot be read (a step has a line on it)
---fails the call with an error naming it; another is a change with no hunks. A context file has
---its new side read only; one that cannot be read is `missing` (check() names each step on it).
---@param source duet.review.SourceLike
---@param files duet.review.File[]
---@param needed table<string, true> the paths whose line counts check() needs
---@param cb fun(changes: table<string, duet.walkthrough.Change>|nil, err: string|nil)
local function read_changes(source, files, needed, cb)
  local diff = require("duet.review.diff")
  local opts = diff.options()
  local changes = {} ---@type table<string, duet.walkthrough.Change>
  -- The lines read of each file, until both sides are in; false: a side failed.
  local lines = {} ---@type table<string, { old?: string[]|false, new?: string[]|false }>
  local reads = {} ---@type { file: duet.review.File, side: "old"|"new" }[]
  for _, file in ipairs(files) do
    changes[file.path] = { hunks = {}, context = file.context }
    lines[file.path] = {}
    if not file.context then
      reads[#reads + 1] = { file = file, side = "old" }
    end
    reads[#reads + 1] = { file = file, side = "new" }
  end
  local next_read, left, failed = 1, #reads, false
  if left == 0 then
    -- On a later turn, as the reads would.
    vim.schedule(function()
      cb(changes)
    end)
    return
  end
  local function start()
    local read = reads[next_read]
    if failed or not read then
      return
    end
    next_read = next_read + 1
    local path = read.file.path
    local method = read.side == "old" and source.old_lines or source.new_lines
    method(source, read.file, function(got, err)
      if failed then
        return
      end
      if not got and needed[path] and not read.file.context then
        failed = true
        cb(nil, ("%s: %s"):format(path, err or "cannot read it"))
        return
      end
      local sides = lines[path]
      sides[read.side] = got or false
      if got then
        changes[path][read.side] = #got
      end
      if read.file.context then
        if not got then
          -- Why, on one line, without the source's prefix.
          local why = require("duet.util").error_message(err or "cannot read it")
          changes[path].missing, changes[path].error = true, (why:gsub("^source: ", ""))
        end
        lines[path] = nil
      elseif sides.old ~= nil and sides.new ~= nil then
        if sides.old and sides.new then
          changes[path].hunks = diff.hunks(sides.old, sides.new, opts)
        end
        lines[path] = nil
      end
      left = left - 1
      if left == 0 then
        cb(changes)
      else
        start()
      end
    end)
  end
  for _ = 1, math.min(MAX_READS, #reads) do
    start()
  end
end

---Run `walkthrough`: check the tour, resolve the changes, check the tour against them and open
---it on their review; the request is settled once the user submits or discards it. Returns
---nothing (the request settles later) or `nil, err` for bad arguments or a review already
---open for this session; a tour that does not fit the diff rejects the request later, with
---every problem, and opens nothing.
---@param args table the tool's arguments: title, overview, groups, purpose, base, against, staged, untracked
---@param req duet.broker.Request
---@return nil
---@return string|nil err
function M.call(args, req)
  local common = require("duet.tools.common")
  args = common.arg(args) or {}
  local waiting = require("duet.review.waiting")
  if waiting.busy(req.session_id) then
    return nil, "walkthrough: a review is already open for this session; wait for the user to finish it"
  end
  local root, _, root_err = common.session(req, "strict", "walkthrough")
  if not root then
    return nil, root_err
  end
  -- As `base`: an argument of its own, checked before the tour.
  local purpose = common.arg(args.purpose) or "changes"
  if not PURPOSES[purpose] then
    return nil, 'walkthrough: purpose must be "changes" or "review"'
  end
  local spec, spec_err = common.review_spec("walkthrough", args, root)
  if not spec then
    return nil, spec_err
  end
  local model = require("duet.review.walkthrough.model")
  local walk, err = model.parse(args)
  if not walk then
    return nil, err
  end
  local answers, prompt = answers_for(purpose)
  waiting.hold(req)
  require("duet.review.source").resolve(spec, function(source, resolve_err)
    if not req:pending() then
      return
    end
    if not source then
      waiting.reject(req, ("walkthrough: %s"):format(resolve_err or "cannot resolve the changes"))
      return
    end
    source:files(function(files, files_err)
      if not req:pending() then
        return
      end
      if not files then
        waiting.reject(req, ("walkthrough: %s"):format(files_err or "cannot list the changes"))
        return
      end
      -- By path, and a renamed file by its old path too (a path wins over an old one).
      local listed = {} ---@type table<string, duet.review.File>
      for _, file in ipairs(files) do
        if file.old_path then
          listed[file.old_path] = file
        end
      end
      for _, file in ipairs(files) do
        listed[file.path] = file
      end
      -- A step on a file not in the diff is a context step, on its repository-relative path.
      local context = {} ---@type string[]
      local outside = {} ---@type table<string, true>
      local in_git = {} ---@type table<string, true>
      -- The listed files by their path in lower case, for a file system that ignores case.
      local lower = {} ---@type table<string, duet.review.File>
      for key, file in pairs(listed) do
        lower[key:lower()] = file
      end
      ---The path of the file of the diff the repository-relative path `rel` names: as listed,
      ---or in another case when both are the same file on disk (a case-insensitive file
      ---system). Nil when it names none.
      ---@param rel string
      ---@return string|nil
      local function listed_as(rel)
        if listed[rel] then
          return listed[rel].path
        end
        local file = lower[rel:lower()]
        if not file then
          return nil
        end
        local a = vim.uv.fs_stat(vim.fs.joinpath(source.root, rel))
        local b = vim.uv.fs_stat(vim.fs.joinpath(source.root, file.path))
        if a and b and a.dev == b.dev and a.ino == b.ino then
          return file.path
        end
        return nil
      end
      for _, step in ipairs(model.steps(walk)) do
        if step.file then
          local path = diff_path(step.file, root, source.root, listed)
          local rel = not listed[path] and repo_path(step.file, root, source.root) or nil
          local diff = listed[path] and listed[path].path or (rel and listed_as(rel))
          if diff then
            step.file = diff
          else
            step.context = true
            if rel and ("/" .. rel .. "/"):find("/.git/", 1, true) then
              -- Git's own files (.git/config, …) are no code to show.
              step.file = rel
              in_git[rel] = true
            elseif rel then
              step.file = rel
              if not vim.tbl_contains(context, rel) then
                context[#context + 1] = rel
              end
            else
              outside[step.file] = true
            end
          end
        end
      end
      -- The view lists the context files after the changes (and so does `R`, resolving the spec).
      local all_files = files
      if #context > 0 then
        spec.context = context
        source:set_context(context)
        all_files = vim.list_extend({}, files)
        for _, path in ipairs(context) do
          all_files[#all_files + 1] = { path = path, status = "M", added = 0, removed = 0, context = true }
        end
      end
      local needed = {} ---@type table<string, true>
      for _, step in ipairs(model.steps(walk)) do
        if step.file and step.line then
          needed[step.file] = true
        end
      end
      read_changes(source, all_files, needed, function(changes, read_err)
        if not req:pending() then
          return
        end
        if not changes then
          waiting.reject(req, "walkthrough: " .. (read_err or "cannot read the changes"))
          return
        end
        for path in pairs(outside) do
          changes[path] = { hunks = {}, outside = true }
        end
        for path in pairs(in_git) do
          changes[path] = { hunks = {}, git = true }
        end
        local problems = model.check(walk, changes)
        if #problems > 0 then
          waiting.reject(req, "walkthrough: " .. table.concat(problems, "; "))
          return
        end
        -- The changes no step covers: the hunks the view's diff shows, in the review's order.
        local diff_files = {} ---@type duet.walkthrough.DiffFile[]
        for _, file in ipairs(files) do
          diff_files[#diff_files + 1] = { path = file.path, hunks = changes[file.path].hunks }
        end
        model.add_uncovered(walk, model.uncovered(walk, diff_files))
        -- As request_review: the renderer is resolved before waiting.open() changes anything.
        local renderer, renderer_err = require("duet.review.render").resolve()
        if not renderer then
          waiting.reject(req, "walkthrough: " .. (renderer_err or "no renderer"):gsub("^review: ", ""))
          return
        end
        waiting.open(req, {
          name = "walkthrough",
          source = source,
          answers = answers,
          prompt = prompt,
          open = function(hooks)
            return require("duet.review.walkthrough").open(
              walk,
              vim.tbl_extend("force", hooks, {
                source = source,
                spec = spec,
                renderer = renderer,
                reopen = "ask the agent to call walkthrough again",
                -- The history records it, so a resend keeps the wording (none: the default).
                purpose = purpose == "review" and "review" or nil,
                kind = "walkthrough",
              })
            )
          end,
        })
      end)
    end)
  end)
end

return M
