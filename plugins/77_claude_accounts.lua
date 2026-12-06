local model = require("thurbox-claude-accounts.lib.model")
local modal = require("lib.modal")
local textinput = require("lib.textinput")
local theme = require("lib.theme")
local ui = require("lib.ui")
local widgets = require("lib.widgets")

local NAME = "claudeaccounts"
local LIST_KEY = "accounts"
local LIST_TTL = 60
local MOVE_TIMEOUT = 600
local CLOSED_TTL = 300
local COLS = 96

local held = { runs = nil, accounts = nil, error = nil }
local job_serial = 0

local function helper()
  return model.quote((thurbox.ui_dir or ".") .. "/thurbox-claude-accounts/bin/claude-accounts")
end

local function accounts()
  return held.accounts or {}
end

local function items()
  local out = {}
  for _, account in ipairs(accounts()) do
    out[#out + 1] = { id = "acct:" .. account.name, account = account }
  end
  return out
end

local function cursor()
  return ui.cursor(NAME, items())
end

local function selected_account()
  local item = cursor():item()
  return item and item.account or nil
end

local function selected_session()
  local id = store.selected
  for _, session in ipairs(thurbox.sessions or {}) do
    if session.id == id then
      return session
    end
  end
  return nil
end

local function say(text, level)
  state.note = { text = text, level = level or "info" }
end

local DONE = {
  added = function(f)
    return ("added %s: press enter on it to start a session and log in"):format(f[1])
  end,
  preferred = function(f)
    return f[1] .. " is preferred for new sessions"
  end,
  removed = function(f)
    return "removed " .. f[1] .. "; its directory stays"
  end,
  moved = function(f)
    return ("moved: %s now runs on %s as %s"):format(f[1], f[3], f[2])
  end,
}

local function start_job(label, args, fleet)
  job_serial = job_serial + 1
  local words = { helper() }
  for _, arg in ipairs(args) do
    words[#words + 1] = model.quote(arg)
  end
  state.job = {
    key = "job:" .. job_serial,
    cmd = table.concat(words, " "),
    label = label,
    fleet = fleet,
    timeout = args[1] == "move" and MOVE_TIMEOUT or 60,
  }
  say(label .. "…")
end

local function refresh()
  state.refresh = true
end

local function read_list()
  local got = (thurbox.runs or {})[LIST_KEY]
  if rawequal(got, held.runs) then
    return
  end
  held.runs = got
  if not got or got.state == "pending" then
    return
  end
  local parsed, err = model.parse(got.stdout)
  if parsed then
    held.accounts, held.error = parsed, nil
  else
    held.error = got.error or err
  end
end

local function poll_job()
  local job = state.job
  if not job then
    return
  end
  local got = (thurbox.runs or {})[job.key]
  if not got or got.state == "pending" then
    return
  end
  local result = model.result(got.stdout)
  if not result.ok and got.timed_out then
    result.message = "timed out"
  end
  state.job = nil
  run_forget(job.key)
  if result.ok and result.verb == "moved" and job.fleet then
    store.focus_session = job.fleet .. ":" .. result.fields[2]
  end
  if result.ok then
    local done = DONE[result.verb]
    say(done and done(result.fields) or result.verb, "ok")
  else
    say(result.message, "bad")
  end
  refresh()
end

local function close()
  state.open, state.mode, state.field, state.confirm = nil, nil, nil, nil
end

local function new_session(account)
  local session = selected_session()
  local repo = model.repo_path(session, thurbox.repos)
  if not repo then
    say("select a session first: the new one starts in its repository", "bad")
    return
  end
  local agent = account.name == "default" and "claude" or account.harness
  command("create", {
    repo = repo,
    agent = agent,
    text = model.session_name(account.name, repo, thurbox.sessions),
  })
  say(("new session on %s in %s"):format(account.name, repo), "ok")
end

local function ask_move(account)
  local session = selected_session()
  if not session then
    say("select the session to move first", "bad")
    return
  end
  local from = model.account_of(accounts(), session.agent)
  if not from then
    say(session.name .. " does not run a Claude account", "bad")
    return
  end
  if from == account.name then
    say(session.name .. " already runs on " .. account.name, "bad")
    return
  end
  state.confirm = {
    kind = "move",
    account = account.name,
    task = model.task_of(session.id),
    fleet = session.id:match("^([^:]+):"),
    text = ("Move %s from %s to %s? Its conversation is copied; the original is paused, not deleted."):format(
      session.name,
      from,
      account.name
    ),
  }
end

local function ask_remove(account)
  if account.name == "default" then
    say("the default account cannot be removed", "bad")
    return
  end
  state.confirm = {
    kind = "remove",
    account = account.name,
    text = ("Remove account %s? Its Fleet profile goes; %s and its login stay."):format(
      account.name,
      account.dir
    ),
  }
end

local function confirmed()
  local ask = state.confirm
  state.confirm = nil
  if not ask then
    return
  end
  if ask.kind == "move" then
    start_job(
      "moving " .. ask.task .. " to " .. ask.account,
      { "move", ask.task, ask.account },
      ask.fleet
    )
  else
    start_job("removing " .. ask.account, { "remove", ask.account })
  end
end

local function add_named(name)
  if not model.valid_name(name) then
    say("a name is lowercase letters, digits and -, not 'default'", "bad")
    return false
  end
  start_job("adding " .. name, { "add", name })
  return true
end

local ACTIONS = {
  ["claudeaccounts.next"] = function()
    cursor():move(1)
  end,
  ["claudeaccounts.previous"] = function()
    cursor():move(-1)
  end,
  ["claudeaccounts.new_session"] = function()
    local account = selected_account()
    if account then
      new_session(account)
    end
  end,
  ["claudeaccounts.new_on_preferred"] = function()
    state.new_on_preferred = true
    if not held.accounts then
      refresh()
    end
  end,
  ["claudeaccounts.move"] = function()
    local account = selected_account()
    if account then
      ask_move(account)
    end
  end,
  ["claudeaccounts.prefer"] = function()
    local account = selected_account()
    if account then
      start_job("preferring " .. account.name, { "prefer", account.name })
    end
  end,
  ["claudeaccounts.add"] = function()
    state.mode, state.field = "add", textinput.new("")
  end,
  ["claudeaccounts.remove"] = function()
    local account = selected_account()
    if account then
      ask_remove(account)
    end
  end,
  ["claudeaccounts.refresh"] = function()
    refresh()
    say("refreshing…")
  end,
  ["claudeaccounts.close"] = close,
}

local KEYS = {
  j = "claudeaccounts.next",
  down = "claudeaccounts.next",
  k = "claudeaccounts.previous",
  up = "claudeaccounts.previous",
  enter = "claudeaccounts.new_session",
  m = "claudeaccounts.move",
  p = "claudeaccounts.prefer",
  a = "claudeaccounts.add",
  x = "claudeaccounts.remove",
  r = "claudeaccounts.refresh",
  esc = "claudeaccounts.close",
  q = "claudeaccounts.close",
}

local function meter(percent, width)
  if not percent then
    return ("?"):rep(1) .. (" "):rep(width - 1)
  end
  local filled = math.floor(percent * width / 100 + 0.5)
  return ("█"):rep(filled) .. ("░"):rep(width - filled)
end

local function tone(percent)
  if not percent then
    return theme.muted
  elseif percent < 15 then
    return theme.bad
  elseif percent < 40 then
    return theme.warn
  end
  return theme.ok
end

local function account_row(counts, now)
  return function(item, is_selected)
    local a = item.account
    local logged = a.logged == "yes" and "● logged in "
      or a.logged == "no" and "○ logged out"
      or "? unknown   "
    local login_tone = a.logged == "yes" and theme.ok
      or a.logged == "no" and theme.bad
      or theme.muted
    local five = a.session and (a.session .. "%") or "?"
    local week = a.week and (a.week .. "%") or "?"
    local reset = model.until_text(now, a.session_reset)
    local sessions = counts[a.name] or 0
    local muted = is_selected and nil or { fg = theme.muted }
    return {
      { text = a.preferred and " ★ " or "   ", style = { fg = theme.accent } },
      { text = widgets.pad(widgets.truncate(a.name, 12), 12) .. " " },
      { text = widgets.pad(widgets.truncate(a.plan or "-", 6), 6) .. " ", style = muted },
      { text = logged .. "  ", style = { fg = login_tone } },
      { text = "5h " },
      { text = meter(a.session, 10), style = { fg = tone(a.session) } },
      { text = " " .. widgets.pad(five, 4, "right") },
      { text = " " .. widgets.pad(reset and ("↻" .. reset) or "", 8) .. " ", style = muted },
      { text = "week " },
      { text = meter(a.week, 6), style = { fg = tone(a.week) } },
      { text = " " .. widgets.pad(week, 4, "right") .. "  " },
      { text = ("%d session%s"):format(sessions, sessions == 1 and "" or "s"), style = muted },
    }
  end
end

local function session_line()
  local session = selected_session()
  if not session then
    return { { text = " No session selected", style = { fg = theme.muted } } }
  end
  local account = model.account_of(accounts(), session.agent)
  return {
    { text = " Session ", style = { fg = theme.muted } },
    { text = widgets.truncate(session.name, 40), style = { fg = theme.text } },
    { text = " · on ", style = { fg = theme.muted } },
    {
      text = account or (session.agent .. " (not a Claude account)"),
      style = { fg = account and theme.accent or theme.muted },
    },
  }
end

local function note_line()
  local note = state.note
  if state.job then
    return { { text = " " .. state.job.label .. "…", style = { fg = theme.warn } } }
  end
  if held.error then
    return { { text = " " .. held.error, style = { fg = theme.bad } } }
  end
  if not note then
    return { { text = "" } }
  end
  local colour = note.level == "bad" and theme.bad or note.level == "ok" and theme.ok or theme.muted
  return { { text = " " .. note.text, style = { fg = colour } } }
end

local function footer()
  if state.confirm then
    return modal.footer({ { "y/enter", "confirm" }, { "n/esc", "cancel" } }, "Confirm")
  end
  if state.mode == "add" then
    return modal.footer({ { "enter", "add" }, { "esc", "cancel" } }, "Add")
  end
  return ui.footer({
    actions = {
      "claudeaccounts.new_session",
      "claudeaccounts.move",
      "claudeaccounts.prefer",
      "claudeaccounts.add",
      "claudeaccounts.remove",
      "claudeaccounts.refresh",
    },
  })
end

local function ask_runs()
  local refreshing = state.refresh
  state.refresh = nil
  run(LIST_KEY, helper() .. " list", {
    machine = "local",
    ttl = state.open and LIST_TTL or CLOSED_TTL,
    timeout = 60,
    refresh = refreshing or nil,
  })
  local job = state.job
  if job then
    run(job.key, job.cmd, { machine = "local", ttl = 86400, timeout = job.timeout })
  end
end

local function start_waiting_session()
  if state.new_on_preferred and held.accounts then
    state.new_on_preferred = nil
    new_session(model.preferred(held.accounts))
  end
end

local function render(_)
  local granted = (thurbox.granted or {}).run
  if granted then
    ask_runs()
    read_list()
    poll_job()
    start_waiting_session()
  end
  if not state.open then
    return { type = "text", text = "" }
  end
  if not granted then
    return modal.frame("Claude accounts", {
      cols = COLS,
      rows = 4,
      children = {
        {
          type = "text",
          len = 1,
          text = " This pane needs the run capability: turn it on in Settings → Interface.",
        },
      },
    })
  end
  local list = items()
  local c = ui.cursor(NAME, list)
  local counts = model.counts(accounts(), thurbox.sessions)
  local height = math.max(#list, 1)
  local body = ui.list({
    items = list,
    cursor = c,
    width = COLS - 2,
    height = height,
    row = account_row(counts, thurbox.taken_at_ms),
    empty = held.error and " The accounts could not be read." or " Reading accounts…",
  })
  body.len = height

  local middle
  if state.confirm then
    middle = {
      type = "text",
      len = 1,
      text = { { { text = " " .. state.confirm.text, style = { fg = theme.warn } } } },
    }
  elseif state.mode == "add" then
    middle = textinput.node(
      state.field or textinput.new(""),
      { label = "New account name", focused = true }
    )
  else
    middle = { type = "text", len = 1, text = { note_line() } }
  end

  local children = {
    { type = "text", len = 1, text = { session_line() } },
    {
      type = "text",
      len = 1,
      text = { { { text = " " .. ("─"):rep(COLS - 4), style = { fg = theme.muted } } } },
    },
    body,
    { type = "text", len = 1, text = "" },
    middle,
    footer(),
  }
  local rows = 2
  for _, child in ipairs(children) do
    rows = rows + (child.len or 1)
  end
  return modal.frame("Claude accounts", { cols = COLS, rows = rows, children = children })
end

local function on_mode_key(key)
  if state.confirm then
    if key.key == "enter" or key.char == "y" then
      confirmed()
    elseif key.key == "esc" or key.char == "n" then
      state.confirm = nil
    end
    return true
  end
  if key.key == "esc" then
    state.mode, state.field = nil, nil
    return true
  end
  local field = state.field or textinput.new("")
  if key.key == "enter" then
    if add_named(field.value) then
      state.mode, state.field = nil, nil
    end
    return true
  end
  if textinput.key(field, key) then
    state.field = field
  end
  return true
end

return {
  name = NAME,
  slot = "float",
  floats = true,
  order = 77,
  focusable = false,
  requires_api = 6,
  capabilities = { "run", "sessions" },
  events = { "command.failed" },
  ui_state = function()
    return { open = state.open == true }
  end,
  keys = {
    {
      key = "alt+a",
      action = "claudeaccounts.toggle",
      desc = "Claude accounts: open",
      scope = "global",
      group = "Claude accounts",
    },
    { key = "down", action = "claudeaccounts.next", desc = "next account" },
    { key = "up", action = "claudeaccounts.previous", desc = "previous account" },
    { key = "enter", action = "claudeaccounts.new_session", desc = "new session" },
    { key = "m", action = "claudeaccounts.move", desc = "move session here" },
    { key = "p", action = "claudeaccounts.prefer", desc = "prefer" },
    { key = "a", action = "claudeaccounts.add", desc = "add" },
    { key = "x", action = "claudeaccounts.remove", desc = "remove" },
    { key = "r", action = "claudeaccounts.refresh", desc = "refresh" },
  },
  commands = {
    { action = "claudeaccounts.toggle", desc = "Claude accounts: open" },
    {
      action = "claudeaccounts.new_on_preferred",
      desc = "Claude accounts: new session on the preferred account",
    },
    { action = "claudeaccounts.add_open", desc = "Claude accounts: add an account" },
    { action = "claudeaccounts.refresh_open", desc = "Claude accounts: refresh" },
  },
  actions = {
    {
      name = "claudeaccounts.select",
      effect = "ui-write",
      args = { { name = "name", kind = "string", required = true } },
    },
  },
  render = render,
  on_action = function(action, args)
    if action == "claudeaccounts.toggle" then
      if state.open then
        close()
      else
        state.open = true
      end
      return true
    end
    if action == "claudeaccounts.add_open" or action == "claudeaccounts.refresh_open" then
      state.open = true
      ACTIONS[action == "claudeaccounts.add_open" and "claudeaccounts.add" or "claudeaccounts.refresh"]()
      return true
    end
    if action == "claudeaccounts.new_on_preferred" then
      ACTIONS[action]()
      return true
    end
    if action == "claudeaccounts.select" and state.open then
      cursor():select_by_id("acct:" .. tostring((args or {}).name))
      return true
    end
    local fn = state.open and not state.mode and not state.confirm and ACTIONS[action]
    if fn then
      fn()
      return true
    end
    return false
  end,
  on_event = function(_, payload)
    if (payload or {}).kind == "create" then
      say("could not create the session: " .. tostring(payload.error or "refused"), "bad")
    end
  end,
  on_key = function(key)
    if not state.open then
      return false
    end
    if state.confirm or state.mode then
      return on_mode_key(key)
    end
    local action = not (key.ctrl or key.alt or key.cmd)
      and (KEYS[key.char or key.key] or KEYS[key.key])
    if action then
      ACTIONS[action]()
    end
    return true
  end,
  on_click = function(hit)
    if not state.open then
      return false
    end
    local name = (hit.id or ""):match("^acct:(.+)$")
    if name and not state.mode and not state.confirm then
      cursor():select_by_id(hit.id)
      if hit.clicks == 2 then
        ACTIONS["claudeaccounts.new_session"]()
      end
    end
    return true
  end,
  on_outside = function()
    if state.open and not state.job then
      close()
    end
    return true
  end,
}
