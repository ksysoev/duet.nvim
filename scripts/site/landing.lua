-- The landing page, the site's index: what duet does with the demo clips, how to install it
-- (the snippets taken from the manual's Setup section, so they never drift from it) and where
-- to read on. Pure: the model and a link resolver in, the page's main HTML out.

local here = debug.getinfo(1, "S").source:sub(2):match("^(.*)/[^/]*$") or "."
---@type site.Tags
local tags = dofile(here .. "/tags.lua")

---@class site.Landing
local M = {}

M.REPO = "https://github.com/ksysoev/duet.nvim"
M.ROADMAP = M.REPO .. "/issues/1"
M.LICENSE = M.REPO .. "/blob/main/LICENSE"

---The README's tagline (a test checks the README still has it).
M.TAGLINE = "Pair with your AI coding agent in Neovim: review its changes line by line, and let it drive your editor."

---Where the Site workflow publishes the demo GIFs it renders (demo/render.sh): <clip>.gif.
M.DEMO_URL = "https://ksysoev.github.io/duet.nvim/demo/"

---The caption by the clips, on the landing page and in the README (a test checks the README has it).
M.DEMO_CAPTION = "The clips are rendered on CI by replaying a recorded Claude Code session."

---@class site.Gif
---@field url string the README's: DEMO_URL .. "<clip>.gif" for a clip CI renders
---@field alt string
---@field width integer the GIF's own size, so the page keeps its place while it loads
---@field height integer

---The demo clips, as the README embeds them (a test checks the README has each URL, and that each
---is a clip CI renders, but for the ones still waiting for a fixture).
---@type table<string, site.Gif>
M.GIFS = {
  review = {
    url = M.DEMO_URL .. "review.gif",
    alt = "duet: Claude asks for a review in Neovim, a line is annotated, Claude fixes it",
    width = 1280,
    height = 720,
  },
  walkthrough = {
    url = M.DEMO_URL .. "walkthrough.gif",
    alt = "duet: Claude walks the user through its change in a review tab: a Mermaid diagram of it in a float,"
      .. " each step marked in the diff with its note; a question is added on a step, handed back, and Claude"
      .. " answers it",
    width = 1280,
    height = 720,
  },
  plan = {
    url = M.DEMO_URL .. "plan.gif",
    alt = "duet: Claude's plan opens as a review in Neovim, a line of it is annotated, and Claude revises the plan"
      .. " with the note",
    width = 1280,
    height = 720,
  },
  ["review-pr"] = {
    url = M.DEMO_URL .. "review-pr.gif",
    alt = "duet: :Duet review-pr has Claude walk the user through a pull request ordered by risk; a step is"
      .. " annotated, and Claude drafts the PR review from the note for approval",
    width = 1280,
    height = 720,
  },
}

---The tags of the manual's Setup section whose next code block is an install snippet.
M.SNIPPET_TAGS = { lazy = "duet-installation", rocks = "duet-rocks" }

---@param s string
---@return string
local function esc(s)
  return (s:gsub('[&<>"]', { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;", ['"'] = "&quot;" }))
end

---The first code block under the tag `name` in the manual: after it, before the next tag or
---heading (so a block that moved away is missed rather than another one taken).
---@param doc site.Doc
---@param name string
---@return site.Block|nil
local function code_after(doc, name)
  for _, s in ipairs(doc.sections) do
    local seen = false
    for _, b in ipairs(s.blocks) do
      if seen and b.kind == "code" then
        return b
      end
      if seen and (b.kind == "heading" or b.kind == "tags") then
        return nil
      end
      for _, t in ipairs(b.tags or {}) do
        if t.name == name then
          seen = true
        end
      end
    end
  end
  return nil
end

---@class site.Snippet
---@field lang string
---@field code string

---The install snippets of the manual's Setup section: the code block after `*duet-installation*`
---(lazy.nvim) and the one after `*duet-rocks*` (rocks.nvim).
---@param doc site.Doc
---@return table<string, site.Snippet>|nil snippets by key of `SNIPPET_TAGS`
---@return string|nil err
function M.snippets(doc)
  local out = {}
  for key, name in pairs(M.SNIPPET_TAGS) do
    local b = code_after(doc, name)
    if not b then
      return nil, ("no code block after *%s* for the landing page's install snippet"):format(name)
    end
    out[key] = { lang = b.lang or "", code = table.concat(b.lines, "\n") }
  end
  return out
end

---A clip, lazy-loaded unless it is the `hero` (above the fold, so it loads first).
---@param gif site.Gif
---@param hero? boolean
---@return string
function M.img(gif, hero)
  return ('<img src="%s" alt="%s" width="%d" height="%d" %s decoding="async">'):format(
    esc(gif.url),
    esc(gif.alt),
    gif.width,
    gif.height,
    hero and 'fetchpriority="high"' or 'loading="lazy"'
  )
end

---@param snippet site.Snippet
---@return string
local function pre(snippet)
  local class = snippet.lang ~= "" and (' class="language-%s"'):format(esc(snippet.lang)) or ""
  return ('<pre class="code"><code%s>%s</code></pre>'):format(class, esc(snippet.code))
end

---The landing page's main content.
---@param doc site.Doc
---@param resolve fun(name: string): string|nil a tag's href from the index page
---@return string|nil html
---@return string|nil err
function M.main(doc, resolve)
  local snippets, err = M.snippets(doc)
  if not snippets then
    return nil, err
  end
  local missing = {}
  ---@param name string
  ---@return string
  local function link(name)
    local href = resolve(name)
    if not href then
      missing[#missing + 1] = "*" .. name .. "*"
      return "#"
    end
    return esc(href)
  end
  local first = doc.sections[1]
  if not first then
    return nil, "the manual has no numbered section for the landing page to link to"
  end
  local docs = esc(first.slug)

  local anchors = {}
  for _, t in ipairs(doc.index_tags) do
    anchors[#anchors + 1] = ('<span id="%s"></span>'):format(esc(tags.encode(t.name)))
  end
  local contents = {}
  for _, s in ipairs(doc.sections) do
    contents[#contents + 1] = ('<li><a href="%s">%s</a></li>'):format(esc(s.slug), esc(s.title))
  end

  ---@param gif site.Gif
  ---@param title string
  ---@param body string
  ---@param more string the href of the manual's text on it
  ---@param class? string
  ---@return string
  local function feature(gif, title, body, more, class)
    return table.concat({
      ('<section class="feature%s">'):format(class and " " .. class or ""),
      ("<figure>%s</figure>"):format(M.img(gif, class == "hero")),
      '<div class="text">',
      ("<h2>%s</h2>"):format(title),
      ("<p>%s</p>"):format(body),
      ('<p class="more"><a href="%s">More in the manual</a></p>'):format(more),
      "</div>",
      "</section>",
    }, "\n")
  end

  local html = table.concat({
    table.concat(anchors),
    '<section class="intro">',
    "<h1>duet.nvim</h1>",
    ('<p class="tagline">%s</p>'):format(esc(M.TAGLINE)),
    "<p>duet runs your AI coding agent's CLI in a Neovim terminal, lets the agent drive the editor through"
      .. " an MCP server, and adds a review loop: annotate diffs, documents and plans line by line, and hand"
      .. " the notes back to the agent. It is agent-agnostic; Claude Code and Codex CLI are built in.</p>",
    '<p class="actions">',
    ('<a class="button primary" href="%s">Get started</a>'):format(link("duet-getting-started")),
    ('<a class="button" href="%s">Read the manual</a>'):format(docs),
    '<a class="button" href="#install">Install</a>',
    ('<a class="button" href="%s">GitHub</a>'):format(esc(M.REPO)),
    "</p>",
    "</section>",
    feature(
      M.GIFS.walkthrough,
      "Code walkthrough",
      "Ask the agent to walk you through its change, or run <code>:Duet walkthrough</code>: the review tab"
        .. " lists its tour, the overview, then groups of steps, each marked in the diff. A Mermaid diagram in"
        .. " the tour shows in a float over the diff (<kbd>gm</kbd>). Step through with <kbd>]s</kbd> and"
        .. " <kbd>[s</kbd>, annotate as you go, and <code>q</code> hands your notes back.",
      link(":Duet-walkthrough"),
      "hero"
    ),
    feature(
      M.GIFS.review,
      "Review loop",
      "<code>:Duet review</code> opens the agent's changes in a diff tab: annotate lines, ranges or files, and"
        .. " <code>q</code> sends your notes to the agent. The agent can ask for a review itself and wait for"
        .. " your annotations as the answer. <code>:Duet annotate</code> annotates a document.",
      link("duet-review")
    ),
    feature(
      M.GIFS.plan,
      "Plan review",
      "With Claude Code, a plan the agent wrote in plan mode opens as a review before it starts. Annotate its"
        .. " lines, and <code>q</code> sends your notes back as its feedback: the agent stays in plan mode and"
        .. " revises the plan.",
      link("duet-plan")
    ),
    feature(
      M.GIFS["review-pr"],
      "PR review",
      "<code>:Duet review-pr PR 123</code> has the agent walk you through a pull request, anyone's, ordered by"
        .. " risk: its concerns checked first, the low-risk files last with reasons. Your annotations become a"
        .. " draft PR review, posted with <code>gh</code> only once you approve it.",
      link(":Duet-review-pr")
    ),
    ('<p class="demo-caption">%s</p>'):format(esc(M.DEMO_CAPTION)),
    '<section class="more-features">',
    "<h2>And more</h2>",
    "<ul>",
    (
      "<li><strong>The agent drives your editor.</strong> duet gives the agent an MCP server with tools for the"
      .. " editor: <code>open_file</code> shows a file at the lines it means, <code>show</code> puts a document or"
      .. ' file in a buffer, and <code>get_context</code> reads what you are looking at. <a href="%s">Tools</a></li>'
    ):format(link("duet-tools")),
    (
      "<li><strong>Send context.</strong> <code>:Duet send</code> and <code>:Duet ask</code>"
      .. " send the agent text with placeholders such as <code>{file}</code>, <code>{selection}</code> and"
      .. ' <code>{diagnostics}</code>, filled in from the editor. <a href="%s">Sending</a></li>'
    ):format(link("duet-send")),
    "</ul>",
    "</section>",
    '<section class="install" id="install">',
    "<h2>Install</h2>",
    "<p>Requirements:</p>",
    "<ul>",
    "<li>Neovim &gt;= 0.11 (no other plugin needed)</li>",
    "<li><code>git</code>, for reviews</li>",
    "<li>An agent CLI: Claude Code (<code>claude</code>, the default) or Codex CLI (<code>codex</code>)</li>",
    "</ul>",
    "<p>With lazy.nvim, with keys of your choice:</p>",
    pre(snippets.lazy),
    "<p>With rocks.nvim, from LuaRocks:</p>",
    pre(snippets.rocks),
    ('<p>Other ways to install, and the options: <a href="%s">Setup</a>.</p>'):format(link("duet-installation")),
    "</section>",
    '<section class="read-on">',
    "<h2>Read on</h2>",
    "<p>The manual, the plugin's own help (<code>:help duet</code>), one page per section:</p>",
    ('<ol class="contents">\n%s\n</ol>'):format(table.concat(contents, "\n")),
    "</section>",
  }, "\n")
  if #missing > 0 then
    return nil, "the landing page links to tags the manual does not have: " .. table.concat(missing, ", ")
  end
  return html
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
