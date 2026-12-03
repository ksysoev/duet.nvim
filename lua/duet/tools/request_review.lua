---@brief The `request_review` MCP tool: the agent asks the user to review its changes. A review
--- session (duet.review.session) opens in a new tab, and the call waits until the user is done:
--- `q` answers with the annotations in the revdiff format (duet.review.format), `Q` or closing
--- the tab with "closed without comments". One such review per agent session at a time. When
--- the agent stops waiting (it cancelled the call, or it timed out), the review stays open and
--- `q` sends the annotations as a prompt, as |:Duet-review| does. See |duet-tools-request_review|.
--- The tool parses its arguments and resolves the changes; duet.review.waiting owns the waiting.

local M = {}

M.APPROVED = "No annotations. The user approved the changes."
M.CLOSED = "The user closed the review without comments."
-- The answer of a `q` in a review that cannot take annotations (its store failed to open).
M.NO_STORE = "The review could not take annotations: %s. Ask the user for their review."

---The review spec of the arguments, from `root`.
---@param args table
---@param root string
---@return duet.review.Spec|nil spec
---@return string|nil description
---@return string|nil err
local function parse(args, root)
  local common = require("duet.tools.common")
  local values, err = common.check("request_review", args, {
    { name = "base", kind = "string" },
    { name = "against", kind = "string" },
    { name = "description", kind = "string" },
    { name = "staged", kind = "boolean" },
    { name = "untracked", kind = "boolean" },
  })
  if not values then
    return nil, nil, err
  end
  for _, name in ipairs({ "base", "against", "description" }) do
    if values[name] == "" then
      values[name] = nil
    end
  end
  if values.description then
    values.description = values.description:gsub("\r\n?", "\n")
  end
  if values.against and not values.base then
    return nil, nil, "request_review: against needs base"
  end
  local list, files_err = common.check("request_review", args, {
    { name = "files", kind = "strings", non_empty = true, desc = "an array of paths" },
  })
  if not list then
    return nil, nil, files_err
  end
  local files = list.files
  if files and #files == 0 then
    files = nil
  end
  return {
    cwd = root,
    base = values.base,
    against = values.against,
    staged = values.staged or nil,
    files = files,
    -- An agent creates files: they are in its review unless it says otherwise.
    untracked = values.untracked ~= false,
  },
    values.description
end

---Run `request_review`: resolve the changes to review and open them; the request is settled
---once the user submits or discards the review. Returns nothing (the request settles later)
---or `nil, err` for bad arguments or a review already open for this session.
---@param args table the tool's arguments: base, against, staged, untracked, files, description
---@param req duet.broker.Request
---@return nil
---@return string|nil err
function M.call(args, req)
  local common = require("duet.tools.common")
  args = common.arg(args) or {}
  local waiting = require("duet.review.waiting")
  if waiting.busy(req.session_id) then
    return nil, "request_review: a review is already open for this session; wait for the user to finish it"
  end
  local root, _, root_err = common.session(req, "strict", "request_review")
  if not root then
    return nil, root_err
  end
  local spec, description, err = parse(args, root)
  if not spec then
    return nil, err
  end
  waiting.hold(req)
  require("duet.review.source").resolve(spec, function(source, resolve_err)
    if not req:pending() then
      return
    end
    if not source then
      waiting.reject(req, ("request_review: %s"):format(resolve_err or "cannot resolve the review"))
      return
    end
    -- The renderer review.renderer names, resolved before waiting.open() closes the session's
    -- earlier review and leaves Terminal mode: one that cannot load changes nothing.
    local renderer, renderer_err = require("duet.review.render").resolve()
    if not renderer then
      waiting.reject(req, "request_review: " .. (renderer_err or "no renderer"):gsub("^review: ", ""))
      return
    end
    waiting.open(req, {
      name = "request_review",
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
        return require("duet.review.session").ReviewSession.new(vim.tbl_extend("force", hooks, {
          source = source,
          spec = spec,
          renderer = renderer,
          description = description,
          reopen = ("open it again with :%s"):format(require("duet.review.args").command("Duet review", spec)),
        }))
      end,
    })
  end)
end

return M
