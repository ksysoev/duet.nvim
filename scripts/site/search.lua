-- The site's search index: one entry per section, heading and tag, written as JSON in
-- search-index.js (`window.DUET_SEARCH_INDEX = [...]`), which the pages load with a <script>
-- tag, so search works from file:// too. search.js does the matching. Pure.

local here = debug.getinfo(1, "S").source:sub(2):match("^(.*)/[^/]*$") or "."
---@type site.Tags
local tags = dofile(here .. "/tags.lua")

---@class site.Entry
---@field t string the text shown and matched
---@field k "section"|"heading"|"tag"
---@field h string the href, relative to any page
---@field s string the section's title ("" on the index page)

---@class site.Search
local M = {}

---The index's entries, in the manual's order: per section its title, then its headings and
---tags as they come; the index page's tags first.
---@param doc site.Doc
---@return site.Entry[]
function M.entries(doc)
  local entries = {}
  for _, t in ipairs(doc.index_tags) do
    entries[#entries + 1] = { t = t.name, k = "tag", h = "index.html#" .. tags.encode(t.name), s = "" }
  end
  for _, section in ipairs(doc.sections) do
    local title = ("%d. %s"):format(section.number, section.title)
    entries[#entries + 1] = { t = title, k = "section", h = section.slug, s = title }
    local items = {} ---@type { line: integer, i: integer, e: site.Entry }[]
    local function add(line, e)
      items[#items + 1] = { line = line, i = #items + 1, e = e }
    end
    for _, b in ipairs(section.blocks) do
      if b.kind == "heading" then
        add(b.line, { t = b.text, k = "heading", h = section.slug .. "#" .. b.id, s = title })
      end
    end
    for _, t in ipairs(section.tags) do
      add(t.line, { t = t.name, k = "tag", h = section.slug .. "#" .. tags.encode(t.name), s = title })
    end
    -- By line (a stable sort): a heading before the tags on its row.
    table.sort(items, function(a, b)
      if a.line ~= b.line then
        return a.line < b.line
      end
      return a.i < b.i
    end)
    for _, item in ipairs(items) do
      entries[#entries + 1] = item.e
    end
  end
  return entries
end

---The index as JSON, one entry per line, keys in a fixed order (the output does not change
---between runs).
---@param entries site.Entry[]
---@return string
function M.json(entries)
  local lines = {}
  for _, e in ipairs(entries) do
    lines[#lines + 1] = ('{"t":%s,"k":%s,"h":%s,"s":%s}'):format(
      vim.json.encode(e.t),
      vim.json.encode(e.k),
      vim.json.encode(e.h),
      vim.json.encode(e.s)
    )
  end
  return "[\n" .. table.concat(lines, ",\n") .. "\n]"
end

---search-index.js: the JSON index as a script.
---@param entries site.Entry[]
---@return string
function M.script(entries)
  return "window.DUET_SEARCH_INDEX = " .. M.json(entries) .. ";\n"
end

return M
