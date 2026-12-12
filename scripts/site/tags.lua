-- The site's tags: where each `*tag*` of the manual lands (page and anchor id), the links
-- (`|tag|`, `'option'`) resolved to those anchors or to Neovim's online help, and the link
-- check: a link with no target and two anchors with one id are errors. Pure.

---@class site.Anchor
---@field page string the page's file name
---@field id string the anchor id
---@field line integer

---@class site.Index
---@field tags table<string, site.Anchor> duet's tags
---@field nvim table<string, string> Neovim's tags: tag → help file ("options.txt")
---@field anchors table<string, table<string, table>> each page's anchor ids: page → id → what has it

---@class site.Tags
local M = {}

M.NVIM_DOC = "https://neovim.io/doc/user/"

---An anchor id the way neovim.io's help pages encode one (gen_help_html.lua's url_encode):
---each byte read as Latin-1 and written as UTF-8, then every byte but `A-Za-z0-9()'_.~-` as
---`%XX`. Links use it unchanged: `#%3ADuet`.
---@param s string
---@return string
function M.encode(s)
  local utf8 = s:gsub("[\128-\255]", function(c)
    local b = c:byte()
    return string.char(0xC0 + math.floor(b / 64), 0x80 + b % 64)
  end)
  return (utf8:gsub("[^A-Za-z0-9()'_.~-]", function(c)
    return ("%%%02X"):format(c:byte())
  end))
end

---Neovim's tags from the text of `$VIMRUNTIME/doc/tags` (`tag<Tab>file<Tab>pattern` lines).
---@param text string
---@return table<string, string> tag → help file
function M.parse_nvim(text)
  local tags = {}
  for line in vim.gsplit(text, "\n", { plain = true }) do
    local tag, file = line:match("^([^\t]+)\t([^\t]+)\t")
    if tag then
      tags[tag] = file
    end
  end
  return tags
end

---The URL of a Neovim help tag on neovim.io: one page per help file, `/doc/user/<name>/`
---(help.txt is the root, index.txt is vimindex).
---@param file string e.g. "options.txt"
---@param tag string
---@return string
function M.nvim_url(file, tag)
  local name = file:gsub("%.txt$", "")
  local page = name .. "/"
  if name == "help" then
    page = ""
  elseif name == "index" then
    page = "vimindex/"
  end
  return M.NVIM_DOC .. page .. "#" .. M.encode(tag)
end

---Index the manual's tags and check that no two anchors share an id on a page.
---@param doc site.Doc
---@param source string the help file's name in errors, e.g. "doc/duet.txt"
---@return site.Index index without Neovim's tags (set `index.nvim`)
---@return string[] errors
function M.build(doc, source)
  local ids = {} ---@type table<string, table<string, { what: string, line: integer }>>
  local index = { tags = {}, nvim = {}, anchors = ids }
  local errors = {}
  ids["index.html"] = {}
  for _, section in ipairs(doc.sections) do
    ids[section.slug] = ids[section.slug] or {}
  end

  ---@param page string
  ---@param id string
  ---@param what string
  ---@param line integer
  local function claim(page, id, what, line)
    ids[page] = ids[page] or {}
    local other = ids[page][id]
    if other then
      errors[#errors + 1] = ("%s:%d: duplicate anchor %q on %s: %s, also %s at line %d"):format(
        source,
        line,
        id,
        page,
        what,
        other.what,
        other.line
      )
    else
      ids[page][id] = { what = what, line = line }
    end
  end

  ---@param tag site.Tag
  ---@param page string
  local function add(tag, page)
    local other = index.tags[tag.name]
    if other then
      errors[#errors + 1] = ("%s:%d: duplicate tag *%s*, also at line %d"):format(
        source,
        tag.line,
        tag.name,
        other.line
      )
      return
    end
    local id = M.encode(tag.name)
    claim(page, id, "*" .. tag.name .. "*", tag.line)
    index.tags[tag.name] = { page = page, id = id, line = tag.line }
  end

  for _, tag in ipairs(doc.index_tags) do
    add(tag, "index.html")
  end
  for _, section in ipairs(doc.sections) do
    for _, tag in ipairs(section.tags) do
      add(tag, section.slug)
    end
    for _, block in ipairs(section.blocks) do
      if block.kind == "heading" then
        claim(section.slug, block.id, ("heading %q"):format(block.text), block.line)
      end
    end
  end
  return index, errors
end

---The parser's problems (an unclosed code span, …) as errors.
---@param doc site.Doc
---@param source string
---@return string[]
function M.problems(doc, source)
  return vim.tbl_map(function(p)
    return ("%s:%d: %s"):format(source, p.line, p.msg)
  end, doc.errors or {})
end

---Errors (`<source>:<line>: …`) by line, in the order given on a line.
---@param errors string[]
---@param source string
---@return string[]
function M.sort(errors, source)
  local keyed = {}
  for i, msg in ipairs(errors) do
    local line = tonumber(msg:sub(#source + 2):match("^(%d+):")) or 0
    keyed[i] = { line = line, i = i, msg = msg }
  end
  table.sort(keyed, function(a, b)
    if a.line ~= b.line then
      return a.line < b.line
    end
    return a.i < b.i
  end)
  return vim.tbl_map(function(e)
    return e.msg
  end, keyed)
end

---Where a link goes from `page`: `#id` on the same page, `<page>#id` on another, Neovim's help
---on neovim.io, or nil when nothing has the tag.
---@param index site.Index
---@param name string the tag, e.g. "duet-config" or "'runtimepath'"
---@param page string the linking page's file name
---@return string|nil
function M.resolve(index, name, page)
  local anchor = index.tags[name]
  if anchor then
    return (anchor.page == page and "" or anchor.page) .. "#" .. anchor.id
  end
  local file = index.nvim[name]
  if file then
    return M.nvim_url(file, name)
  end
  return nil
end

---@param runs site.Run[]
---@param fn fun(run: site.Run)
local function each_run(runs, fn)
  for _, run in ipairs(runs) do
    fn(run)
  end
end

---Call `fn` with every run of the manual's sections and the page it is on.
---@param doc site.Doc
---@param fn fun(run: site.Run, page: string)
function M.each_run(doc, fn)
  for _, section in ipairs(doc.sections) do
    local function on(run)
      fn(run, section.slug)
    end
    for _, block in ipairs(section.blocks) do
      if block.runs then
        each_run(block.runs, on)
      end
      for _, row in ipairs(block.rows or {}) do
        each_run(row, on)
      end
    end
  end
end

---The link check: an error for each `|tag|` and `'option'` link nothing has the tag of.
---@param doc site.Doc
---@param index site.Index
---@param source string
---@return string[] errors in line order
function M.check(doc, index, source)
  local errors = {} ---@type { line: integer, i: integer, msg: string }[]
  M.each_run(doc, function(run, page)
    if (run.k == "link" or run.k == "option") and not M.resolve(index, run.s, page) then
      local shown = run.k == "link" and ("|%s|"):format(run.s) or run.s
      local line = run.line or 0
      errors[#errors + 1] =
        { line = line, i = #errors + 1, msg = ("%s:%d: no target for %s"):format(source, line, shown) }
    end
  end)
  -- By line, in the order found on a line.
  table.sort(errors, function(a, b)
    if a.line ~= b.line then
      return a.line < b.line
    end
    return a.i < b.i
  end)
  return vim.tbl_map(function(e)
    return e.msg
  end, errors)
end

return M
