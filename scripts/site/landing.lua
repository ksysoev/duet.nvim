-- The landing page, the site's index: the README's content (scripts/site/readme.lua) in the
-- landing page's frame: the buttons, the hero clip, each feature beside its clip, the README's
-- other sections, the "Read on" list of the manual's sections and the footer. Pure: the models
-- and a link resolver in, the page's main HTML out.

local here = debug.getinfo(1, "S").source:sub(2):match("^(.*)/[^/]*$") or "."
---@type site.Tags
local tags = dofile(here .. "/tags.lua")

---@class site.Landing
local M = {}

M.REPO = "https://github.com/ksysoev/duet.nvim"
M.ROADMAP = M.REPO .. "/issues/1"
M.LICENSE = M.REPO .. "/blob/main/LICENSE"

---Where a README link to a file of the repo goes: <path> on GitHub.
M.BLOB = M.REPO .. "/blob/main/"

---The site's URL on GitHub Pages: a README link under it is a link to a page of the site.
M.SITE_URL = "https://ksysoev.github.io/duet.nvim/"

---Where the Site workflow publishes the demo GIFs it renders (demo/render.sh): <clip>.gif.
M.DEMO_URL = M.SITE_URL .. "demo/"

---The id of the README's section the Install button goes to.
M.INSTALL_ID = "install"

---@param s string
---@return string
local function esc(s)
  return (s:gsub('[&<>"]', { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;", ['"'] = "&quot;" }))
end

---Where a README link goes from the landing page: a page of the site (under `SITE_URL`) as a
---relative link, checked against the build's pages and anchors; a file of the repo (a relative
---path) on GitHub; any other URL as it is.
---@param url string
---@param index site.Index
---@return string|nil href
---@return string|nil err
function M.link(url, index)
  local site = url == M.SITE_URL:sub(1, -2) and "" or url:sub(1, #M.SITE_URL) == M.SITE_URL and url:sub(#M.SITE_URL + 1)
  if site then
    local page, query, id = site:match("^([^?#]*)(%??[^#]*)#?(.*)$")
    page = page == "" and "index.html" or page
    local ids = index.anchors[page]
    if not ids then
      return nil, ("no page %s on the site for the link %s"):format(page, url)
    end
    -- An anchor as written (`#:Duet-review`) or encoded (`#%3ADuet-review`), as browsers take both.
    if id ~= "" and not ids[id] then
      if not ids[tags.encode(id)] then
        return nil, ("no anchor #%s on %s for the link %s"):format(id, page, url)
      end
      id = tags.encode(id)
    end
    return page .. query .. (id == "" and "" or "#" .. id)
  end
  if url:find("^%a[%w+.-]*:") then
    return url
  end
  if url == "" or url:sub(1, 1) == "#" then
    return nil,
      ("a link to %s in the README, which the landing page does not have"):format(url == "" and "nothing" or url)
  end
  return M.BLOB .. (url:gsub("^%./", ""):gsub("^/", ""))
end

---A clip, lazy-loaded unless it is the `hero` (above the fold, so it loads first).
---@param clip site.Clip
---@param hero? boolean
---@return string
function M.img(clip, hero)
  return ('<img src="%s" alt="%s" width="%d" height="%d" %s decoding="async">'):format(
    esc(clip.src),
    esc(clip.alt),
    clip.width,
    clip.height,
    hero and 'fetchpriority="high"' or 'loading="lazy"'
  )
end

---A README section: a `###` one, or any with a clip, is a feature (its clip beside its text; a
---list without a clip is "And more"), a `##` one a part of its own; a heading with nothing under
---it (`## Features`) gives nothing.
---@param s site.ReadmeSection
---@return string
local function section(s)
  if s.html == "" and not s.clip then
    return ""
  end
  local heading = ("<h2>%s</h2>"):format(s.title)
  if s.level == 2 and not s.clip then
    return ('<section class="part %s" id="%s">\n%s\n%s\n</section>'):format(s.id, s.id, heading, s.html)
  end
  if s.list and not s.clip then
    return ('<section class="more-features" id="%s">\n%s\n%s\n</section>'):format(s.id, heading, s.html)
  end
  local figure = s.clip and ("<figure>%s</figure>\n"):format(M.img(s.clip)) or ""
  return ('<section class="feature" id="%s">\n%s<div class="text">\n%s\n%s\n</div>\n</section>'):format(
    s.id,
    figure,
    heading,
    s.html
  )
end

---The landing page's main content.
---@param doc site.Doc
---@param readme site.Readme
---@param resolve fun(name: string): string|nil a tag's href from the index page
---@return string|nil html
---@return string|nil err
function M.main(doc, readme, resolve)
  local first = doc.sections[1]
  if not first then
    return nil, "the manual has no numbered section for the landing page to link to"
  end
  local start = resolve("duet-getting-started")
  if not start then
    return nil, "the landing page links to tags the manual does not have: *duet-getting-started*"
  end
  local install = vim.iter(readme.sections):any(function(s)
    return s.id == M.INSTALL_ID and s.level == 2
  end)
  if not install then
    return nil, "the README has no section ## Install for the landing page's Install button"
  end

  local anchors = {}
  for _, t in ipairs(doc.index_tags) do
    anchors[#anchors + 1] = ('<span id="%s"></span>'):format(esc(tags.encode(t.name)))
  end
  local contents = {}
  for _, s in ipairs(doc.sections) do
    contents[#contents + 1] = ('<li><a href="%s">%s</a></li>'):format(esc(s.slug), esc(s.title))
  end
  local sections = {}
  for _, s in ipairs(readme.sections) do
    local html = section(s)
    if html ~= "" then
      sections[#sections + 1] = html
    end
  end
  local caption = readme.caption and ('\n<figcaption class="demo-caption">%s</figcaption>'):format(readme.caption) or ""

  return table.concat({
    table.concat(anchors),
    '<section class="intro">',
    ("<h1>%s</h1>"):format(readme.title),
    ('<p class="tagline">%s</p>'):format(readme.tagline),
    table.concat(readme.intro, "\n"),
    '<p class="actions">',
    ('<a class="button primary" href="%s">Get started</a>'):format(esc(start)),
    ('<a class="button" href="%s">Read the manual</a>'):format(esc(first.slug)),
    ('<a class="button" href="#%s">Install</a>'):format(M.INSTALL_ID),
    ('<a class="button" href="%s">GitHub</a>'):format(esc(M.REPO)),
    "</p>",
    "</section>",
    '<section class="feature hero">',
    ("<figure>%s%s</figure>"):format(M.img(readme.hero, true), caption),
    "</section>",
    table.concat(sections, "\n"),
    '<section class="read-on">',
    "<h2>Read on</h2>",
    "<p>The manual, the plugin's own help (<code>:help duet</code>), one page per section:</p>",
    ('<ol class="contents">\n%s\n</ol>'):format(table.concat(contents, "\n")),
    "</section>",
  }, "\n")
end

---The landing page's footer: the license, the links, the early-development note.
---@param doc site.Doc
---@return string
function M.footer(doc)
  local docs = doc.sections[1] and esc(doc.sections[1].slug) or "index.html"
  return table.concat({
    ('<p><a href="%s">GitHub</a> · <a href="%s">Manual</a> · <a href="%s">Roadmap</a> · <a href="%s">MIT License</a></p>'):format(
      esc(M.REPO),
      docs,
      esc(M.ROADMAP),
      esc(M.LICENSE)
    ),
    "<p>duet is in early development: it works day to day, but expect breaking changes.</p>",
  }, "\n")
end

return M
