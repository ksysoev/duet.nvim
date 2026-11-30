---@brief The arguments of `:Duet diff` (pure), as revdiff takes them, turned into a review spec
--- (|duet.review.Spec|): >
---   [base] [against] [--staged] [--untracked] [--only=P]... [--include=P]... [--exclude=P]...
--- <
--- A path flag takes its value after `=` or as the next word (a word that starts with `-` is
--- not taken: give such a path after `=`); `-I` is `--include` and `-X` is `--exclude`.
--- See |:Duet-diff|.

local M = {}

-- Flags without a value: the spec field each sets.
local SWITCHES = { ["--staged"] = "staged", ["--untracked"] = "untracked" }

-- Flags that take a path: the spec list each adds to.
local LISTS = {
  ["--only"] = "files",
  ["--include"] = "include",
  ["-I"] = "include",
  ["--exclude"] = "exclude",
  ["-X"] = "exclude",
}

---Parse the words after `:Duet diff`.
---@param words string[]
---@return duet.review.Spec|nil spec
---@return string|nil err e.g. `"diff: unknown flag '--foo'"`
function M.parse(words)
  local spec, refs = {}, {}
  local i = 1
  while i <= #words do
    local word = words[i]
    local name, value = word:match("^(%-%-?[^=]+)=(.*)$")
    name = name or word
    if SWITCHES[name] then
      if value then
        return nil, ("diff: %s takes no value"):format(name)
      end
      spec[SWITCHES[name]] = true
    elseif LISTS[name] then
      if not value then
        local next_word = words[i + 1]
        if next_word and next_word:sub(1, 1) ~= "-" then
          i = i + 1
          value = next_word
        end
      end
      if not value or value == "" then
        return nil, ("diff: %s needs a path"):format(name)
      end
      local key = LISTS[name]
      spec[key] = spec[key] or {}
      table.insert(spec[key], value)
    elseif word:sub(1, 1) == "-" then
      return nil, ("diff: unknown flag '%s'"):format(word)
    else
      refs[#refs + 1] = word
    end
    i = i + 1
  end
  if #refs > 2 then
    return nil, ("diff: at most two refs, got %d: %s"):format(#refs, table.concat(refs, " "))
  end
  spec.base, spec.against = refs[1], refs[2]
  return spec
end

---Complete the word being typed: the flags that start with it.
---@param arglead string
---@return string[]
function M.complete(arglead)
  local out = {}
  for _, flag in ipairs({ "--staged", "--untracked", "--only=", "--include=", "--exclude=" }) do
    if vim.startswith(flag, arglead) then
      out[#out + 1] = flag
    end
  end
  return out
end

return M
