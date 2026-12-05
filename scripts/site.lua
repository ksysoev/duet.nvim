-- Build the documentation site (GitHub Pages) from the manual, doc/duet.txt:
--
--   nvim --clean -l scripts/site.lua [<out dir> [<help file>]]   (or: mise run site, into .site/)
--
-- One page per numbered section, the landing page (index.html, with the install snippets of the
-- manual's Setup section), the stylesheet, search.js and the search index.
-- Links to Neovim's own help go to neovim.io, from the tags of the running Neovim
-- ($VIMRUNTIME/doc/tags). A link with no target, two anchors with one id or a code span the
-- parser could not close (one wrapped onto the next line) fail the build: each error on
-- stderr, by line (`doc/duet.txt:<line>: …`), exit 1, nothing written.
-- The modules in scripts/site/ do the work (pure); this file reads and writes.

local here = vim.fn.fnamemodify(arg[0], ":p:h")
local root = vim.fn.fnamemodify(here, ":h")
-- The help file, and its name in errors: doc/duet.txt unless another is given (the tests).
local SOURCE = arg[2] or "doc/duet.txt"

---@type site.Vimdoc
local vimdoc = dofile(here .. "/site/vimdoc.lua")
---@type site.Tags
local tags = dofile(here .. "/site/tags.lua")
---@type site.Html
local html = dofile(here .. "/site/html.lua")
---@type site.Search
local search = dofile(here .. "/site/search.lua")

---@param msg string
local function fail(msg)
  -- selene: allow(incorrect_standard_library_use)
  io.stderr:write(msg .. "\n")
  os.exit(1)
end

---@param path string
---@return string
local function read(path)
  local f, err = io.open(path, "rb")
  if not f then
    fail("site: " .. tostring(err))
    return ""
  end
  local text = f:read("*a")
  f:close()
  return text
end

---@param path string
---@param text string
local function write(path, text)
  local f, err = io.open(path, "wb")
  if not f then
    fail("site: " .. tostring(err))
    return
  end
  f:write(text)
  f:close()
end

local out = arg[1] or ".site"
local nvim_tags = vim.env.VIMRUNTIME .. "/doc/tags"
if vim.fn.filereadable(nvim_tags) == 0 then
  fail("site: no Neovim help tags at " .. nvim_tags)
end

local doc = vimdoc.parse(read(arg[2] or (root .. "/" .. SOURCE)))
local index, index_errors = tags.build(doc, SOURCE)
index.nvim = tags.parse_nvim(read(nvim_tags))
local errors = tags.problems(doc, SOURCE)
vim.list_extend(errors, index_errors)
vim.list_extend(errors, tags.check(doc, index, SOURCE))
errors = tags.sort(errors, SOURCE)
if #errors > 0 then
  fail(table.concat(errors, "\n") .. ("\nsite: %d error(s), nothing written"):format(#errors))
end

local function resolve(name, page)
  return tags.resolve(index, name, page)
end
local landing, landing_err = html.index(doc, resolve)
if not landing then
  fail("site: " .. tostring(landing_err) .. "\nsite: nothing written")
end
---@cast landing string

---@type table<string, string> file name → content
local files = {
  ["index.html"] = landing,
  ["search-index.js"] = search.script(search.entries(doc)),
  ["style.css"] = read(here .. "/site/style.css"),
  ["search.js"] = read(here .. "/site/search.js"),
}
for n, section in ipairs(doc.sections) do
  files[section.slug] = html.section(doc, n, resolve)
end

local made, mkdir_err = pcall(vim.fn.mkdir, out, "p")
if not made or vim.fn.isdirectory(out) == 0 then
  fail(("site: cannot make the output folder %s: %s"):format(out, mkdir_err or "not a folder"))
end
-- Pages of an earlier build that this one has not (a section renamed) go.
for name, kind in vim.fs.dir(out) do
  if kind == "file" and name:find("%.html$") and not files[name] then
    os.remove(out .. "/" .. name)
  end
end
for name, text in pairs(files) do
  write(out .. "/" .. name, text)
end
-- selene: allow(incorrect_standard_library_use)
io.stdout:write(("site: %d pages in %s\n"):format(#doc.sections + 1, out))
