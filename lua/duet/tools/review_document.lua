---@brief The `review_document` MCP tool: the agent asks the user to annotate a document (a plan,
--- a spec, any text), given as content or as a file. A document review (|duet-review-document|)
--- opens in a new tab, and the call waits until the user is done, as for `request_review`
--- (duet.tools.request_review): `q` answers with the annotations in the revdiff format
--- (`## <title>:N ( )`), `Q` or closing the tab with "closed without comments". See
--- |duet-tools-review_document|. duet.review.waiting owns the waiting.

local M = {}

M.APPROVED = "No annotations. The user approved the document."
M.CLOSED = "The user closed the review without comments."
-- The answer of a `q` in a review that cannot take annotations (its store failed to open).
M.NO_STORE = "The review could not take annotations: %s. Ask the user for their review."

---The document of the arguments: `content`, or the file at `path` (relative to `root`).
---@param args table
---@param root string
---@return duet.review.Document|nil doc
---@return string|nil err
local function parse(args, root)
  local values, err = require("duet.tools.common").check("review_document", args, {
    { name = "title", kind = "string" },
    { name = "content", kind = "string" },
    { name = "path", kind = "string", non_empty = true, desc = "a non-empty string" },
  })
  if not values then
    return nil, err
  end
  if (values.content == nil) == (values.path == nil) then
    return nil, "review_document: give exactly one of content and path"
  end
  local title = values.title
  if title ~= nil and vim.trim(title) == "" then
    title = nil
  end
  local lines
  if values.content then
    if not title then
      return nil, "review_document: title is required with content"
    end
    lines = require("duet.buf").lines((values.content:gsub("\r\n", "\n")))
  else
    local read_err
    lines, read_err = require("duet.review.document").read(values.path, root, "review_document")
    if not lines then
      return nil, read_err
    end
    title = title or values.path
  end
  ---@type duet.review.Document
  local doc = { title = vim.trim(title), lines = lines, root = root }
  local doc_err = require("duet.review.document").check(doc)
  if doc_err then
    return nil, (doc_err:gsub("^document: ", "review_document: "))
  end
  return doc
end

---Run `review_document`: open the document's review; the request is settled once the user
---submits or discards it. Returns nothing (the request settles later) or `nil, err` for bad
---arguments, a file that cannot be read or a review already open for this session.
---@param args table the tool's arguments: title, content, path
---@param req duet.broker.Request
---@return nil
---@return string|nil err
function M.call(args, req)
  local common = require("duet.tools.common")
  args = common.arg(args) or {}
  local waiting = require("duet.review.waiting")
  if waiting.busy(req.session_id) then
    return nil, "review_document: a review is already open for this session; wait for the user to finish it"
  end
  local root, _, root_err = common.session(req, "strict", "review_document")
  if not root then
    return nil, root_err
  end
  local doc, err = parse(args, root)
  if not doc then
    return nil, err
  end
  waiting.hold(req)
  -- On a later turn, as a review of changes opens once they are read: the handler returns first.
  vim.schedule(function()
    waiting.open(req, {
      name = "review_document",
      source = require("duet.review.document").source(doc),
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
          document = doc,
          reopen = "ask the agent to call review_document again",
        }))
      end,
    })
  end)
end

return M
