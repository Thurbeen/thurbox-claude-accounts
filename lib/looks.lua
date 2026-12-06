local theme = require("lib.theme")

local M = {}

local BUSY_USED = 70
local FULL_USED = 90
local RULE_TINT = 0.45

local function rule(colour)
  return theme.tint and theme.tint(colour, RULE_TINT) or theme.muted
end

function M.tone(remaining)
  if not remaining then
    return theme.muted
  end
  local used = 100 - remaining
  if used >= FULL_USED then
    return theme.bad
  elseif used >= BUSY_USED then
    return theme.warn
  end
  return theme.ok
end

function M.bar(remaining, cells)
  cells = math.max(0, cells)
  if not remaining then
    return { { text = ("▱"):rep(cells), style = { fg = rule(theme.muted) } } }
  end
  local filled = math.floor(math.max(0, math.min(remaining, 100)) * cells / 100 + 0.5)
  return {
    { text = ("▰"):rep(filled), style = { fg = M.tone(remaining) } },
    { text = ("▱"):rep(cells - filled), style = { fg = rule(theme.muted) } },
  }
end

return M
