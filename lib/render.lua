local theme = require("lib.theme")
local widgets = require("lib.widgets")
local modal = require("lib.modal")
local hover = require("lib.hover")
local looks = require("thurbox-claude-accounts.lib.looks")
local model = require("thurbox-claude-accounts.lib.model")

local M = {}

local function line(spans, opts)
  local node = { type = "text", len = 1, text = { spans } }
  for k, v in pairs(opts or {}) do
    node[k] = v
  end
  return node
end

local function header(view, width)
  local s = view.session
  if view.picking then
    return {
      { text = " Move ", style = { fg = theme.warn, bold = true } },
      { text = s.name, style = { fg = theme.text, bold = true } },
      { text = " from " .. view.session_account .. " to…", style = { fg = theme.warn } },
    }
  end
  if not s then
    return { { text = " No session selected", style = { fg = theme.muted } } }
  end
  return {
    { text = " ▸ ", style = { fg = theme.accent } },
    {
      text = widgets.truncate(s.name, math.max(8, width - 30)),
      style = { fg = theme.text, bold = true },
    },
    { text = " runs on ", style = { fg = theme.muted } },
    {
      text = view.session_account or (s.agent .. " · not a Claude account"),
      style = { fg = theme.accent, bold = true },
    },
    {
      text = view.session_label and (" ◆" .. view.session_label) or "",
      style = { fg = theme.muted },
    },
  }
end

local function strip(view)
  if view.confirm then
    return { { text = " " .. view.confirm.text, style = { fg = theme.warn, bold = true } } }
  end
  if view.job then
    return { { text = " " .. view.job.label .. "…", style = { fg = theme.warn } } }
  end
  if view.error then
    return { { text = " " .. view.error, style = { fg = theme.bad } } }
  end
  if view.note then
    local colour = view.note.level == "bad" and theme.bad
      or view.note.level == "warn" and theme.warn
      or view.note.level == "ok" and theme.ok
      or theme.muted
    return { { text = " " .. view.note.text, style = { fg = colour } } }
  end
  return { { text = "" } }
end

local function hints(view)
  if view.confirm then
    return { { "enter", "confirm", "confirm" }, { "esc", "cancel", "cancel" } }
  end
  if view.picking then
    return { { "←→↑↓", "target" }, { "enter", "move here" }, { "esc", "cancel", "cancel" } }
  end
  if view.mode == "add" then
    return { { "enter", "add", "confirm" }, { "esc", "cancel", "cancel" } }
  end
  return {
    { "enter", "new session", "new_session" },
    { "m", "move", "move" },
    { "p", "prefer", "prefer" },
    { "a", "add", "add" },
    { "x", "remove", "remove" },
    { "r", "refresh", "refresh" },
  }
end

local function hint_line(view)
  local spans = {}
  for _, pair in ipairs(hints(view)) do
    local id = pair[3] and "do:" .. pair[3]
    local role = id and "button"
    spans[#spans + 1] = { text = " " .. pair[1], style = { fg = theme.hint }, id = id, role = role }
    spans[#spans + 1] =
      { text = " " .. pair[2] .. " ", style = { fg = theme.muted }, id = id, role = role }
  end
  return spans
end

local function frame(view, cols, children)
  local rows = 2
  for _, child in ipairs(children) do
    rows = rows + (child.len or 1)
  end
  local title = "Claude accounts"
  return modal.frame(
    title,
    { cols = cols, rows = rows, crumbs = view.summary, children = children }
  )
end

local function add_spans(view, label)
  if view.mode == "add" then
    return {
      { text = "   name ", style = { fg = theme.accent, bold = true } },
      { text = (view.field_value or "") .. "▏", style = { fg = theme.text } },
      { text = "  then enter on it shows how to log in", style = { fg = theme.muted } },
    }
  end
  local lit = view.selected == #view.accounts + 1 or hover.id("acct:+")
  return { { text = "   " .. label, style = { fg = lit and theme.accent or theme.muted } } }
end

local function can_take_session(view, account)
  return view.session_account
    and account.name ~= view.session_account
    and account.logged ~= "no"
    and not view.job
end

local function target_ok(view, account)
  return not view.picking or can_take_session(view, account)
end

local function wrapped(text, width)
  local out, current = {}, ""
  for word in text:gmatch("%S+") do
    if current ~= "" and widgets.len(current) + widgets.len(word) + 1 > width then
      out[#out + 1], current = current, word
    else
      current = current == "" and word or current .. " " .. word
    end
  end
  out[#out + 1] = current
  return out
end

local function notes_of(view)
  if view.confirm then
    return view.confirm.notes or {}
  elseif view.job or view.error or not view.note then
    return {}
  end
  return view.note.notes or {}
end

function M.pane(view, ctx)
  local wanted = 88
  if view.note and view.note.command then
    wanted = math.max(wanted, widgets.len(view.note.command) + 8)
  end
  local cols = math.min(wanted, math.max(60, ctx.width - 4))
  local children = { line(header(view, cols)), line({}) }
  for index, account in ipairs(view.accounts) do
    local ok = target_ok(view, account)
    local spans = {
      { text = account.preferred and " ★ " or "   ", style = { fg = theme.accent } },
      {
        text = widgets.pad(widgets.truncate(account.name, 10), 11),
        style = { fg = ok and theme.text or theme.muted, bold = true },
      },
      { text = widgets.pad(account.plan or "", 5), style = { fg = theme.muted } },
    }
    if account.logged == "no" then
      spans[#spans + 1] = { text = "○ logged out", style = { fg = theme.bad } }
      spans[#spans + 1] = { text = " · enter: how to log in", style = { fg = theme.muted } }
    else
      spans[#spans + 1] = { text = "5h ", style = { fg = theme.muted } }
      for _, s in ipairs(looks.bar(account.session, 10)) do
        spans[#spans + 1] = s
      end
      spans[#spans + 1] = {
        text = " " .. widgets.pad(account.session and (account.session .. "%") or "?", 4, "right"),
        style = { fg = looks.tone(account.session), bold = true },
      }
      spans[#spans + 1] = { text = "  wk ", style = { fg = theme.muted } }
      for _, s in ipairs(looks.bar(account.week, 10)) do
        spans[#spans + 1] = s
      end
      spans[#spans + 1] = {
        text = " " .. widgets.pad(account.week and (account.week .. "%") or "?", 4, "right"),
        style = { fg = looks.tone(account.week), bold = true },
      }
    end
    local n = #(view.sessions_by[account.name] or {})
    spans[#spans + 1] = {
      text = n > 0 and ("  " .. n .. (n == 1 and " session" or " sessions")) or "",
      style = { fg = theme.muted },
    }
    if can_take_session(view, account) and not view.confirm then
      spans[#spans + 1] = {
        text = "  → move here",
        style = { fg = theme.accent },
        id = "move:" .. account.name,
        role = "button",
      }
    end
    children[#children + 1] = line(spans, {
      id = "acct:" .. account.name,
      role = "row",
      style = index == view.selected and { bg = theme.role("selection_bg") }
        or (hover.id("acct:" .. account.name) and hover.row_style() or nil),
    })
  end
  children[#children + 1] =
    line(add_spans(view, "+ add account…"), { id = "acct:+", role = "row" })
  for _, move in ipairs(view.unfinished or {}) do
    local text = move.phase == "waiting"
        and (" ⚠ %s waits on %s: answer Claude in it, then click here or press f"):format(
          move.task,
          move.to
        )
      or move.phase == "restoring" and (" ⚠ %s is not running: click here or press f to bring it back to %s"):format(
        move.task,
        move.from
      )
      or (" ⚠ the move of %s to %s stopped: click here or press f to finish it"):format(
        move.task,
        move.to
      )
    children[#children + 1] = line(
      { { text = text, style = { fg = theme.warn, bold = true } } },
      { id = "finish:" .. move.task, role = "button" }
    )
  end
  children[#children + 1] = line({})
  children[#children + 1] = line(strip(view))
  for _, note in ipairs(notes_of(view)) do
    for index, text in ipairs(wrapped(note, cols - 8)) do
      children[#children + 1] =
        line({ { text = (index == 1 and " · " or "   ") .. text, style = { fg = theme.warn } } })
    end
  end
  if view.note and view.note.command and not (view.confirm or view.job or view.error) then
    children[#children + 1] =
      line({ { text = "   " .. view.note.command, style = { fg = theme.accent, bold = true } } })
  end
  children[#children + 1] = line(hint_line(view))
  return frame(view, cols, children)
end

function M.chip_colour(account)
  local tight = account.session
  if account.week and (not tight or account.week < tight) then
    tight = account.week
  end
  local tone = account.logged == "no" and theme.bad or looks.tone(tight)
  return model.chip_colour(account, theme.role, tone)
end

function M.tag_rows(tree, accounts)
  if not accounts then
    return tree
  end
  local by_id = {}
  for _, session in ipairs(thurbox.sessions or {}) do
    by_id[session.id] = model.account_of(accounts, session.agent)
  end
  local chips = {}
  for _, account in ipairs(accounts) do
    chips[account.name] = {
      text = "◆" .. model.label(account.name, account.alias),
      fg = M.chip_colour(account),
    }
  end
  return model.tag_tree(tree, by_id, function(name, near)
    local chip = chips[name]
    if name == "default" or not chip then
      return nil
    end
    return { text = chip.text, style = { fg = chip.fg, bg = near and near.bg } }
  end)
end

return M
