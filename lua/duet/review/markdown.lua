---@brief Inline markdown in short texts drawn as virtual lines (a walkthrough step's note, a
--- group's summary): render() gives the rows of some lines wrapped to a width, each a list of
--- runs of text with the highlight of its markdown span, the markers hidden. Spans and hidden
--- markers are those of Neovim's own `markdown_inline` parser and its `highlights` query (bold,
--- italic, code, strikethrough, a link's label; a link's URL hidden). Parsed one line at a time:
--- a list item (`- `, `* `, `+ `, `1. `) keeps its bullet as written, and its rows after the first
--- start under its text; a fenced block (``` or ~~~) is drawn as written, fences included. Text
--- with no markdown wraps as duet.buf.wrap() does. Pure: no window or buffer.

local M = {}

---A run of text: its text, and its DuetMarkdown* group (nil: the base highlight).
---@alias duet.markdown.Run { [1]: string, [2]: string|nil }

---A row: its runs, at least one.
---@alias duet.markdown.Row duet.markdown.Run[]

---The highlight groups of the spans, each linked by default to the treesitter group of its kind.
M.GROUPS = {
  DuetMarkdownStrong = "@markup.strong",
  DuetMarkdownItalic = "@markup.italic",
  DuetMarkdownCode = "@markup.raw",
  DuetMarkdownLink = "@markup.link.label",
  DuetMarkdownStrike = "@markup.strikethrough",
}

-- The query's captures that give a span its group.
local CAPTURES = {
  ["markup.strong"] = "DuetMarkdownStrong",
  ["markup.italic"] = "DuetMarkdownItalic",
  ["markup.raw"] = "DuetMarkdownCode",
  ["markup.link.label"] = "DuetMarkdownLink",
  ["markup.strikethrough"] = "DuetMarkdownStrike",
}

-- The links drawn as their label alone, and the nodes of a label there.
local LINKS = { inline_link = true, image = true }
local LABELS = { link_text = true, image_description = true }

---Define the DuetMarkdown* groups, as defaults: a user's definition wins.
function M.define_highlights()
  for group, link in pairs(M.GROUPS) do
    vim.api.nvim_set_hl(0, group, { link = link, default = true })
  end
end

---A character of the text shown: its bytes and its group.
---@alias duet.markdown.Char { [1]: string, [2]: string|nil }

---The characters of `runs`, each with its run's group.
---@param runs duet.markdown.Run[]
---@return duet.markdown.Char[]
local function chars_of(runs)
  local out = {} ---@type duet.markdown.Char[]
  for _, run in ipairs(runs) do
    for ch in run[1]:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
      out[#out + 1] = { ch, run[2] }
    end
  end
  return out
end

---The text of `chars`.
---@param chars duet.markdown.Char[]
---@return string
local function text_of(chars)
  local parts = {} ---@type string[]
  for i, c in ipairs(chars) do
    parts[i] = c[1]
  end
  return table.concat(parts)
end

---`chars` as runs, the neighbours of one group merged; one empty run for none.
---@param chars duet.markdown.Char[]
---@return duet.markdown.Row
local function runs_of(chars)
  local row = {} ---@type duet.markdown.Row
  for _, c in ipairs(chars) do
    local last = row[#row]
    if last and last[2] == c[2] then
      last[1] = last[1] .. c[1]
    else
      row[#row + 1] = { c[1], c[2] }
    end
  end
  if #row == 0 then
    row[1] = { "" }
  end
  return row
end

---The runs of `text` (one line) as shown: the markers the query conceals left out, each span in
---its group (the innermost where spans nest).
---@param text string
---@return duet.markdown.Run[]|nil runs
---@return string|nil err
local function inline(text)
  local ok, added, why = pcall(vim.treesitter.language.add, "markdown_inline")
  if not ok or not added then
    return nil, ("markdown: no markdown_inline parser: %s"):format(tostring(ok and (why or "not found") or added))
  end
  local parsed, result = pcall(function()
    local parser = vim.treesitter.get_string_parser(text, "markdown_inline")
    local tree = parser:parse()[1]
    local query = vim.treesitter.query.get("markdown_inline", "highlights")
    if not (tree and query) then
      error("no tree or no highlights query", 0)
    end
    -- By byte: hidden, shown as another text (an entity's character), in a span's group.
    local hidden, shown, group, size = {}, {}, {}, {} ---@type table<integer, true>, table<integer, string>, table<integer, string>, table<integer, integer>
    ---@param from integer
    ---@param to integer
    local function hide(from, to)
      for i = from + 1, to do
        hidden[i] = true
      end
    end
    for id, node, metadata in query:iter_captures(tree:root(), text) do
      local _, from, _, to = node:range()
      local capture = query.captures[id]
      local conceal = metadata.conceal
      if conceal == nil and metadata[id] then
        conceal = metadata[id].conceal
      end
      local parent = node:parent()
      local link = parent and LINKS[parent:type()] and parent or nil
      local name = CAPTURES[capture] ---@type string|nil
      if capture == "markup.link" then
        -- A link's brackets and URL: hidden for an inline link or image only, below; a
        -- reference or shortcut link (`[1]`, `items[i]`, `- [ ] x`) is shown as written.
        conceal = nil
      elseif capture == "markup.link.label" then
        if link and LABELS[node:type()] then
          -- The label shown, the rest of the link hidden (its URL, its title).
          local _, link_from, _, link_to = link:range()
          hide(link_from, from)
          hide(to, link_to)
        else
          name = nil
        end
      end
      if node:type() == "backslash_escape" then
        -- `\*`: the character, without its backslash (Neovim's query does not hide it).
        hide(from, from + 1)
      end
      if conceal ~= nil then
        -- The capture's range with its #offset! (a backslash escape: the backslash alone).
        local range = vim.treesitter.get_range(node, text, metadata[id])
        from, to = range[3], range[6]
      end
      if conceal == "" then
        hide(from, to)
      elseif type(conceal) == "string" then
        -- An entity (`&lt;`): its character in place of its text.
        hide(from + 1, to)
        shown[from + 1] = conceal
      end
      for i = from + 1, to do
        if name and (not size[i] or to - from <= size[i]) then
          group[i], size[i] = name, to - from
        end
      end
    end
    local runs = {} ---@type duet.markdown.Run[]
    for i = 1, #text do
      if not hidden[i] then
        local piece = shown[i] or text:sub(i, i)
        local last = runs[#runs]
        if last and last[2] == group[i] then
          last[1] = last[1] .. piece
        else
          runs[#runs + 1] = { piece, group[i] }
        end
      end
    end
    return runs
  end)
  if not parsed then
    return nil, ("markdown: %s"):format(tostring(result))
  end
  return result
end

---Wrap `chars` (a line's text, without its indent) to rows of `room` cells at most, as
---duet.buf.wrap() does: words split at white space, joined by one space (in the group of the
---first white space between them), a word wider than the room cut by characters. The first row
---starts with `first`, the others with `rest` (an indent: runs in the base group).
---@param chars duet.markdown.Char[]
---@param first string
---@param rest string
---@param width integer
---@param out duet.markdown.Row[]
local function wrap(chars, first, rest, width, out)
  local words = {} ---@type { chars: duet.markdown.Char[], gap: string|nil }[]
  local gap ---@type string|nil
  local in_gap = true
  for _, c in ipairs(chars) do
    if c[1]:find("^%s$") then
      if not in_gap then
        in_gap, gap = true, c[2]
      end
    else
      if in_gap then
        words[#words + 1] = { chars = {}, gap = gap }
        in_gap = false
      end
      local word = words[#words].chars
      word[#word + 1] = c
    end
  end
  local rows = {} ---@type duet.markdown.Char[][]
  local cur = {} ---@type duet.markdown.Char[]
  local function room()
    return math.max(width - vim.fn.strdisplaywidth(#rows == 0 and first or rest), 1)
  end
  for _, word in ipairs(words) do
    local w = word.chars
    while vim.fn.strdisplaywidth(text_of(w)) > room() do
      if #cur > 0 then
        rows[#rows + 1] = cur
        cur = {}
      end
      local take = #w
      while take > 1 and vim.fn.strdisplaywidth(text_of(vim.list_slice(w, 1, take))) > room() do
        take = take - 1
      end
      rows[#rows + 1] = vim.list_slice(w, 1, take)
      w = vim.list_slice(w, take + 1)
    end
    if #cur == 0 then
      cur = w
    elseif vim.fn.strdisplaywidth(text_of(cur) .. " " .. text_of(w)) <= room() then
      cur[#cur + 1] = { " ", word.gap }
      vim.list_extend(cur, w)
    else
      rows[#rows + 1] = cur
      cur = w
    end
  end
  -- Empty after a cut (a character wider than the room) when the line has rows already.
  if #cur > 0 or #rows == 0 then
    rows[#rows + 1] = cur
  end
  for i, row in ipairs(rows) do
    local lead = i == 1 and first or rest
    local runs = runs_of(row)
    if lead ~= "" then
      if runs[1][2] == nil then
        runs[1][1] = lead .. runs[1][1]
      else
        table.insert(runs, 1, { lead })
      end
    end
    out[#out + 1] = runs
  end
end

---A fence that opens a fenced block: its character and length, or nil.
---@param line string
---@return string|nil char
---@return integer|nil length
local function fence_of(line)
  local fence, info = line:match("^%s*(```+)(.*)$")
  -- A backtick in the info string: not a fence (CommonMark), e.g. ```code``` a code span.
  if fence and info:find("`", 1, true) then
    return nil
  end
  fence = fence or line:match("^%s*(~~~+)")
  if fence then
    return fence:sub(1, 1), #fence
  end
  return nil
end

---Whether `line` closes a block opened by `length` times `char`.
---@param line string
---@param char string
---@param length integer
---@return boolean
local function closes(line, char, length)
  local fence = line:match("^%s*(" .. vim.pesc(char) .. "+)%s*$")
  return fence ~= nil and #fence >= length
end

---The rows of `lines` wrapped to `width` cells, the inline markdown of each line drawn: its
---markers hidden, its spans in their DuetMarkdown* group (run[2]; nil: the base). A list item's
---bullet is shown as written and its rows after the first are indented under its text; a line's
---own indent is kept on each of its rows; a fenced block is wrapped as written. nil and why when
---the markdown_inline parser or its query cannot be used.
---@param lines string[]
---@param width integer
---@return duet.markdown.Row[]|nil rows
---@return string|nil err
function M.render(lines, width)
  local out = {} ---@type duet.markdown.Row[]
  local fence_char, fence_len ---@type string|nil, integer|nil
  for _, line in ipairs(lines) do
    if fence_char and fence_len then
      if closes(line, fence_char, fence_len) then
        fence_char, fence_len = nil, nil
      end
      for _, piece in ipairs(require("duet.buf").wrap(line, width)) do
        out[#out + 1] = { { piece } }
      end
    elseif fence_of(line) then
      fence_char, fence_len = fence_of(line)
      for _, piece in ipairs(require("duet.buf").wrap(line, width)) do
        out[#out + 1] = { { piece } }
      end
    elseif not line:find("%S") then
      out[#out + 1] = { { "" } }
    else
      local indent = line:match("^%s*")
      local lead = (" "):rep(vim.fn.strdisplaywidth(indent))
      local bullet = line:match("^%s*([-*+]%s+)%S") or line:match("^%s*(%d+%.%s+)%S")
      local first, rest = lead, lead
      if bullet then
        local hang = (" "):rep(vim.fn.strdisplaywidth(indent .. bullet))
        if width - #hang >= 1 then
          first, rest = lead .. bullet, hang
        else
          bullet = nil
        end
      end
      local runs, err = inline(line:sub(#indent + (bullet and #bullet or 0) + 1))
      if not runs then
        return nil, err
      end
      wrap(chars_of(runs), first, rest, width, out)
    end
  end
  return out
end

return M
