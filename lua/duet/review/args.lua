---@brief The arguments of `:Duet diff` and `:Duet review` (pure), as revdiff takes them, turned
--- into a review spec (|duet.review.Spec|): >
---   [base] [against] [--staged] [--worktree] [--untracked] [--only=P]... [--include=P]... [--exclude=P]...
--- <
--- A path flag takes its value after `=` or as the next word (a word that starts with `-` is
--- not taken: give such a path after `=`); `-I` is `--include` and `-X` is `--exclude`.
--- `--worktree` names the uncommitted changes (no refs, no `--staged`), so `:Duet review` skips
--- its smart default. `:Duet review` also takes `--annotations=<file>` (once): a revdiff file whose
--- annotations the review opens with (spec.annotations).
--- See |:Duet-diff| and |:Duet-review|, whose smart default (smart_default()) is here too.

local M = {}

-- Flags without a value: the spec field each sets.
local SWITCHES = { ["--staged"] = "staged", ["--untracked"] = "untracked", ["--worktree"] = "worktree" }

-- Flags that take a path: the spec list each adds to.
local LISTS = {
  ["--only"] = "files",
  ["--include"] = "include",
  ["-I"] = "include",
  ["--exclude"] = "exclude",
  ["-X"] = "exclude",
}

-- Flags that take a file, given once, and the commands that take them: the spec field each sets.
local FILES = { ["--annotations"] = { field = "annotations", commands = { review = true } } }

---Take the value of a flag that needs one: after `=`, else the next word unless it starts with `-`.
---@param words string[]
---@param i integer the flag's index
---@param value? string the value after `=`
---@return string|nil value nil or "" when there is none
---@return integer i the index of the last word taken
local function flag_value(words, i, value)
  if not value then
    local next_word = words[i + 1]
    if next_word and next_word:sub(1, 1) ~= "-" then
      return next_word, i + 1
    end
  end
  return value, i
end

---Parse the words after `:Duet diff` (or `:Duet review`).
---@param words string[]
---@param name? string the command, the prefix of the errors (default "diff"); "review" takes
---`--annotations` too
---@return duet.review.Spec|nil spec
---@return string|nil err e.g. `"diff: unknown flag '--foo'"`
function M.parse(words, name)
  local cmd = name or "diff"
  local spec, refs = {}, {}
  local i = 1
  while i <= #words do
    local word = words[i]
    local flag, value = word:match("^(%-%-?[^=]+)=(.*)$")
    flag = flag or word
    if SWITCHES[flag] then
      if value then
        return nil, ("%s: %s takes no value"):format(cmd, flag)
      end
      spec[SWITCHES[flag]] = true
    elseif LISTS[flag] then
      value, i = flag_value(words, i, value)
      if not value or value == "" then
        return nil, ("%s: %s needs a path"):format(cmd, flag)
      end
      local key = LISTS[flag]
      spec[key] = spec[key] or {}
      table.insert(spec[key], value)
    elseif FILES[flag] and FILES[flag].commands[cmd] then
      value, i = flag_value(words, i, value)
      if not value or value == "" then
        return nil, ("%s: %s needs a file"):format(cmd, flag)
      end
      local key = FILES[flag].field
      if spec[key] then
        return nil, ("%s: %s is given twice"):format(cmd, flag)
      end
      spec[key] = value
    elseif word:sub(1, 1) == "-" then
      return nil, ("%s: unknown flag '%s'"):format(cmd, word)
    else
      refs[#refs + 1] = word
    end
    i = i + 1
  end
  if #refs > 2 then
    return nil, ("%s: at most two refs, got %d: %s"):format(cmd, #refs, table.concat(refs, " "))
  end
  if spec.worktree and (#refs > 0 or spec.staged) then
    return nil, ("%s: --worktree takes no refs or --staged"):format(cmd)
  end
  spec.base, spec.against = refs[1], refs[2]
  return spec
end

---The command line that gives `spec` again (pure): `cmd`, then the refs and flags parse()
---takes. A path is quoted after `=` only as Vim's command line needs (spaces escaped). A spec
---without a base and `--staged` (the uncommitted changes) gets `--worktree`, so `:Duet review`
---opens that scope again rather than its smart default. `--annotations` is left out: opening the
---review again must not add the file's annotations again.
---@param cmd string e.g. "Duet review"
---@param spec duet.review.Spec
---@return string
function M.command(cmd, spec)
  local words = { cmd }
  local function add(word)
    words[#words + 1] = (word:gsub("([%s\\])", "\\%1"))
  end
  if spec.base then
    add(spec.base)
  end
  if spec.against then
    add(spec.against)
  end
  if spec.staged then
    add("--staged")
  end
  if spec.untracked then
    add("--untracked")
  end
  if not spec.base and not spec.staged then
    add("--worktree")
  end
  for _, pair in ipairs({ { "files", "--only=" }, { "include", "--include=" }, { "exclude", "--exclude=" } }) do
    for _, path in ipairs(spec[pair[1]] or {}) do
      add(pair[2] .. path)
    end
  end
  return table.concat(words, " ")
end

---A choice of the smart default: its label and the spec fields it sets.
---@class duet.review.Choice
---@field label string
---@field fields duet.review.Spec

---What the smart default of `:Duet review` picks: the spec fields, or choices to ask about.
---@class duet.review.SmartDefault
---@field fields? duet.review.Spec
---@field ask? duet.review.Choice[]

---The scope of `:Duet review` without refs or `--staged`, from the repository's state (pure):
---on the default branch (or main, master), the uncommitted changes when there are some, else
---the last commit; on another branch or a detached HEAD, the branch against the default one
---(`<default>...HEAD`), and with uncommitted changes, a choice between the two (without a
---default branch, the uncommitted changes).
---@param state duet.review.RepoState
---@return duet.review.SmartDefault|nil
---@return string|nil err the last commit has no parent
function M.smart_default(state)
  local default = state.default or "default"
  local branch = { base = default .. "...HEAD" }
  -- origin/HEAD's target is named `origin/<branch>`: the local branch has its short name.
  local default_name = state.default and state.default:gsub("^origin/", "")
  -- At the default branch's commit (detached there, or a branch not moved on yet), the
  -- branch against the default one is empty: as on the default branch.
  local on_default = state.at_default
    or state.branch ~= nil and (state.branch == default_name or state.branch == "main" or state.branch == "master")
  if on_default then
    if state.dirty then
      return { fields = {} }
    end
    if not state.has_parent then
      return nil, "review: HEAD has no parent commit: give a base"
    end
    return { fields = { base = "HEAD~1", against = "HEAD" } }
  end
  if state.dirty then
    if not state.default then
      -- No branch to compare with: the uncommitted changes are the only scope that works.
      return { fields = {} }
    end
    return {
      ask = {
        { label = "Uncommitted changes", fields = {} },
        { label = "Branch vs " .. default, fields = branch },
      },
    }
  end
  return { fields = branch }
end

---Complete the word being typed: the flags of the command that start with it.
---@param arglead string
---@param name? string the command (default "diff"); "review" has `--annotations=` too
---@return string[]
function M.complete(arglead, name)
  local flags = { "--staged", "--worktree", "--untracked", "--only=", "--include=", "--exclude=" }
  for flag, file in pairs(FILES) do
    if file.commands[name or "diff"] then
      flags[#flags + 1] = flag .. "="
    end
  end
  local out = {}
  for _, flag in ipairs(flags) do
    if vim.startswith(flag, arglead) then
      out[#out + 1] = flag
    end
  end
  return out
end

return M
