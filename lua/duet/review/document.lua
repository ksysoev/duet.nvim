---@brief A document to review (|duet-review-document|): a plan, a spec or any text, annotated
--- without a diff. It is a review source (duet.review.SourceLike) of one file, the document,
--- whose path is its title: annotations on it are `## <title>:N ( )`. The document renderer
--- (duet.review.render.document) shows it. Also reads a document from a file. No UI here.

local M = {}

---@class duet.review.Document
---@field title string one line: the file name of its annotations, and of its buffer (`duet://doc/<title>`)
---@field lines string[] the text
---@field filetype? string default: the filetype of the title, else markdown
---@field root? string the project's root, for the annotation store and messages (default: the current tab's project)

---Check a document: a non-empty one-line title and a list of lines.
---@param doc any
---@return string|nil err "document: …"
function M.check(doc)
  if type(doc) ~= "table" then
    return "document: must be a table"
  end
  if type(doc.title) ~= "string" or vim.trim(doc.title) == "" then
    return "document: title must be a non-empty string"
  end
  if doc.title:find("[\r\n]") then
    return "document: title must be one line"
  end
  if type(doc.lines) ~= "table" or (next(doc.lines) ~= nil and not vim.islist(doc.lines)) then
    return "document: lines must be a list of strings"
  end
  for _, line in ipairs(doc.lines) do
    if type(line) ~= "string" then
      return "document: lines must be a list of strings"
    end
  end
  if doc.filetype ~= nil and (type(doc.filetype) ~= "string" or doc.filetype == "") then
    return "document: filetype must be a non-empty string"
  end
  if doc.root ~= nil and (type(doc.root) ~= "string" or doc.root == "") then
    return "document: root must be a non-empty string"
  end
  return nil
end

---The review source of a document (see duet.review.SourceLike).
---@class duet.review.DocumentSource: duet.review.SourceLike
---@field private title string
---@field private lines string[]
local DocumentSource = {}
DocumentSource.__index = DocumentSource

---Call `cb` with the arguments on a later turn, as a source's callbacks run.
---@param cb function
---@param ... any
local function later(cb, ...)
  local args = vim.F.pack_len(...)
  vim.schedule(function()
    cb(vim.F.unpack_len(args))
  end)
end

---The document's title and a hash of its text: saved annotations come back only for the same
---title and text, where their line numbers are right.
---@return string
function DocumentSource:scope()
  return "document\n" .. self.title .. "\n" .. vim.fn.sha256(table.concat(self.lines, "\n"))
end

---@param cb fun(description: duet.review.Description|nil, err: string|nil)
function DocumentSource:describe(cb)
  later(cb, { label = "document: " .. self.title })
end

---One file, the document.
---@param cb fun(files: duet.review.File[]|nil, err: string|nil)
function DocumentSource:files(cb)
  later(cb, { { path = self.title, status = "M", added = 0, removed = 0 } })
end

---A document has no old version.
---@param _ duet.review.File
---@param cb fun(lines: string[]|nil, err: string|nil)
function DocumentSource:old_lines(_, cb)
  later(cb, {})
end

---@param _ duet.review.File
---@param cb fun(lines: string[]|nil, err: string|nil)
function DocumentSource:new_lines(_, cb)
  later(cb, self.lines)
end

---@return string old
---@return string new
function DocumentSource:labels()
  return "", "doc"
end

---A document is never the file's own buffer.
---@return nil
function DocumentSource:real_path()
  return nil
end

---A document review never shows a file's own buffer, so its help leaves out that buffer's keys.
---@return boolean
function DocumentSource:own_buffer()
  return false
end

---The review source of `doc` (checked with check() first).
---@param doc duet.review.Document
---@return duet.review.DocumentSource
function M.source(doc)
  return setmetatable({
    root = doc.root or require("duet.terminal").root(),
    title = doc.title,
    lines = doc.lines,
  }, DocumentSource)
end

---The filetype of a document: its own, else the title's, else markdown.
---@param doc duet.review.Document
---@return string
function M.filetype(doc)
  if doc.filetype then
    return doc.filetype
  end
  local ok, ft = pcall(vim.filetype.match, { filename = doc.title, contents = doc.lines })
  return ok and ft or "markdown"
end

---Read the file at `path` (relative to `root`, or absolute) as a document's lines: as a buffer
---reads it, without a UTF-8 BOM and without the "\r"s of a dos file.
---@param path string
---@param root string
---@param prefix? string of the errors (default "document")
---@return string[]|nil lines
---@return string|nil err e.g. "document: no such file: …"; the absolute path when it is read
function M.read(path, root, prefix)
  prefix = prefix or "document"
  if type(path) ~= "string" or path == "" then
    return nil, ("%s: path must be a non-empty string"):format(prefix)
  end
  path = vim.fs.normalize(path, { expand_env = false })
  if vim.fn.isabsolutepath(path) == 0 then
    path = vim.fs.normalize(vim.fs.joinpath(root, path), { expand_env = false })
  end
  local stat = vim.uv.fs_stat(path)
  if not stat then
    return nil, ("%s: no such file: %s"):format(prefix, path)
  elseif stat.type == "directory" then
    return nil, ("%s: %s is a directory, not a file"):format(prefix, path)
  elseif stat.type ~= "file" then
    -- A FIFO would block the read, a device such as /dev/zero would never end it.
    return nil, ("%s: %s is not a regular file"):format(prefix, path)
  end
  local fd, open_err = io.open(path, "rb")
  if not fd then
    return nil, ("%s: cannot read %s: %s"):format(prefix, path, open_err)
  end
  local content = fd:read("*a") or ""
  fd:close()
  return M.text_lines(content), path
end

---The lines of `text` as a buffer reads them: without a UTF-8 BOM, and without the "\r"s of a
---dos text (every line ends in "\r\n"); a final newline ends the last line.
---@param text string
---@return string[]
function M.text_lines(text)
  text = text:gsub("^\239\187\191", "")
  if text:find("\r\n", 1, true) and not text:gsub("\r\n", ""):find("\n", 1, true) then
    text = text:gsub("\r\n", "\n")
  end
  return require("duet.buf").lines(text)
end

return M
