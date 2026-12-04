---@brief The `walkthrough` MCP tool: the agent walks the user through its changes, as an ordered
--- tour (an overview, then groups of steps, each step on a range of a file of the diff or text
--- only). duet checks the tour against the diff and shows it on a review of the changes
--- (duet.review.walkthrough): the panel lists the steps, the description shows the overview or
--- the current step. The call waits as `request_review`'s does (duet.tools.request_review):
--- duet.review.waiting owns the waiting, one review per agent session across the tools. See
--- |duet-tools-walkthrough|.

local M = {}

M.APPROVED = "No annotations. The user approved the changes."
M.CLOSED = "The user closed the review without comments."
-- The answer of a `q` in a review that cannot take annotations (its store failed to open).
M.NO_STORE = "The review could not take annotations: %s. Ask the user for their review."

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

---Read the line counts of the sides of the files of `source` the steps of `walk` have a line on,
---then call `cb` with them (a file of the diff with no line on it: an empty table), or with an
---error naming the file that could not be read.
---@param walk duet.walkthrough.Walkthrough
---@param source duet.review.SourceLike
---@param listed table<string, duet.review.File>
---@param cb fun(counts: table<string, { old?: integer, new?: integer }>|nil, err: string|nil)
local function count_lines(walk, source, listed, cb)
  local counts = {} ---@type table<string, { old?: integer, new?: integer }>
  local reads = {} ---@type { file: duet.review.File, side: "old"|"new" }[]
  local wanted = {} ---@type table<string, true>
  for _, step in ipairs(require("duet.review.walkthrough.model").steps(walk)) do
    local file = step.file and listed[step.file]
    if file then
      counts[file.path] = counts[file.path] or {}
      local side = step.side == "-" and "old" or "new"
      if step.line and not wanted[file.path .. "\0" .. side] then
        wanted[file.path .. "\0" .. side] = true
        reads[#reads + 1] = { file = file, side = side }
      end
    end
  end
  local left, failed = #reads, false
  if left == 0 then
    -- On a later turn, as the reads would.
    vim.schedule(function()
      cb(counts)
    end)
    return
  end
  for _, read in ipairs(reads) do
    local method = read.side == "old" and source.old_lines or source.new_lines
    method(source, read.file, function(lines, err)
      if failed then
        return
      end
      if not lines then
        failed = true
        cb(nil, ("%s: %s"):format(read.file.path, err or "cannot read it"))
        return
      end
      counts[read.file.path][read.side] = #lines
      left = left - 1
      if left == 0 then
        cb(counts)
      end
    end)
  end
end

---Run `walkthrough`: check the tour, resolve the changes, check the tour against them and open
---it on their review; the request is settled once the user submits or discards it. Returns
---nothing (the request settles later) or `nil, err` for bad arguments or a review already
---open for this session; a tour that does not fit the diff rejects the request later, with
---every problem, and opens nothing.
---@param args table the tool's arguments: title, overview, groups, base, against, staged, untracked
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
  local spec, spec_err = common.review_spec("walkthrough", args, root)
  if not spec then
    return nil, spec_err
  end
  local model = require("duet.review.walkthrough.model")
  local walk, err = model.parse(args)
  if not walk then
    return nil, err
  end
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
      for _, step in ipairs(model.steps(walk)) do
        if step.file then
          step.file = diff_path(step.file, root, source.root, listed)
        end
      end
      count_lines(walk, source, listed, function(counts, count_err)
        if not req:pending() then
          return
        end
        if not counts then
          waiting.reject(req, "walkthrough: " .. (count_err or "cannot read the changes"))
          return
        end
        local problems = model.check(walk, counts)
        if #problems > 0 then
          waiting.reject(req, "walkthrough: " .. table.concat(problems, "; "))
          return
        end
        -- As request_review: the renderer is resolved before waiting.open() changes anything.
        local renderer, renderer_err = require("duet.review.render").resolve()
        if not renderer then
          waiting.reject(req, "walkthrough: " .. (renderer_err or "no renderer"):gsub("^review: ", ""))
          return
        end
        waiting.open(req, {
          name = "walkthrough",
          source = source,
          answers = {
            approved = M.APPROVED,
            closed = M.CLOSED,
            no_store = function(store_err)
              return M.NO_STORE:format(store_err)
            end,
            -- Questions among them: the instructions to answer them come first.
            annotated = function(text, annotations)
              return require("duet.review.deliver").with_questions(text, annotations)
            end,
          },
          open = function(hooks)
            return require("duet.review.walkthrough").open(
              walk,
              vim.tbl_extend("force", hooks, {
                source = source,
                spec = spec,
                renderer = renderer,
                reopen = "ask the agent to call walkthrough again",
              })
            )
          end,
        })
      end)
    end)
  end)
end

return M
