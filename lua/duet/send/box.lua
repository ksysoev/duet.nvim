---@brief What duet.send decides from the agent's input box (see duet.agents.read_screen):
--- whether the agent shows the paste, and whether it has taken Enter in. Pure.

local M = {}

---Why a submitting send waits (see Session:when_ready's `empty_input`): the agent's input box
---holds text, which the paste would be added to and submitted with.
M.INPUT_HOLDS_TEXT = "its input box holds text"

---Remove whitespace, no-break spaces included: an agent's input box may wrap a text,
---indent its rows, or put a no-break space after a mode character (Claude Code shows `!ls`
---as `!` and U+00A0 then `ls`). Pure.
---@param text string
---@return string
function M.compact(text)
  return (text:gsub("%s", ""):gsub("\194\160", ""))
end

---Whether the input box `box` holds text (see duet.ScreenState's `input`: the text typed in
---it, "" when it is empty or shows its placeholder). nil (the box can't be read) and blank
---rows don't count. Pure.
---@param box string|nil
---@return boolean
function M.holds_text(box)
  return box ~= nil and M.compact(box) ~= ""
end

-- The most characters of the box's text M.holds_text_reason quotes.
M.QUOTE_CHARS = 60

---The reason a submitting send waits for `box`, a box that holds text: M.INPUT_HOLDS_TEXT and
---the text in quotes, on one line (a newline shown as `⏎`), cut to M.QUOTE_CHARS characters,
---e.g. `its input box holds text: "fix the⏎tests"`. It names what is in the way, such as a
---placeholder the adapter doesn't know. Pure.
---@param box string
---@return string
function M.holds_text_reason(box)
  local text = vim.trim(box):gsub("\r?\n", "⏎")
  return ('%s: "%s"'):format(M.INPUT_HOLDS_TEXT, require("duet.util").shorten(text, M.QUOTE_CHARS))
end

---Whether `box` shows the text whose probe is `probe` (see duet.send.probe): it has changed
---since `before`, and holds the text when it has a probe. Pasted text goes at the end of the
---box, so a box that only holds the same words elsewhere doesn't count (an adapter reads a
---placeholder as "", but one it doesn't know, e.g. after an update of the agent, is text).
---Without a probe (several lines, or a long text, which an agent may show as a summary), any
---change counts.
---@param box string|nil the input box now (nil: not on screen)
---@param before string|nil the box before the paste
---@param probe string|nil the text's probe
---@return boolean
function M.paste_shown(box, before, probe)
  if box == nil or box == before then
    return false
  end
  return not probe or vim.endswith(M.compact(box), probe)
end

---Whether a check of the grace poll (between the paste and Enter) passes: the agent is
---ready, and, with an adapter that reads the input box, the box shows the paste (see
---M.paste_shown). Not ready (a dialog, or a redraw that leaves the box off screen) never
---passes; ready with no input reading always does.
---@param ready boolean the agent is ready for input
---@param reading boolean duet reads the input box for this send
---@param box string|nil the input box now
---@param before string|nil the box before the paste
---@param probe string|nil the text's probe
---@return boolean
function M.paste_check(ready, reading, box, before, probe)
  if not ready then
    return false
  elseif not reading then
    return true
  end
  return M.paste_shown(box, before, probe)
end

---@class duet.send.EnterAt
---@field before? string the input box before the paste
---@field shown? string the input box when Enter went in
---@field probe? string the text's probe (see duet.send.probe)

---Whether the agent has taken Enter in: the box has changed since Enter, and is back to
---what it showed before the paste, or no longer shows the text (without a probe: holds less
---than at Enter, so a summary drawn late doesn't count). A box that is missing (a redraw)
---counts as not changed yet.
---@param box string|nil the input box now
---@param at duet.send.EnterAt
---@return boolean
function M.enter_taken(box, at)
  local compact = M.compact
  if box == nil or box == at.shown then
    return false
  elseif box == at.before then
    return true
  elseif at.probe then
    return not vim.endswith(compact(box), at.probe)
  end
  return #compact(box) < #compact(at.shown or "")
end

---How to wait after Enter: "done" when duet doesn't read the input box (go on at once),
---"wait" when it does but the paste never showed (drawn later, the paste would pass for
---Enter taken in: wait the whole settle time), else "poll" (until M.enter_taken, at most the
---settle time).
---@param reading boolean duet reads the input box for this send
---@param seen boolean the paste showed in the box before Enter
---@return "done"|"wait"|"poll"
function M.after_enter(reading, seen)
  if not reading then
    return "done"
  elseif not seen then
    return "wait"
  end
  return "poll"
end

return M
