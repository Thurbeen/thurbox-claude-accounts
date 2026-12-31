local model = require("thurbox-claude-accounts.lib.model")
local render_look = require("thurbox-claude-accounts.lib.render")
local modal = require("lib.modal")
local textinput = require("lib.textinput")
local ui = require("lib.ui")

local NAME = "claudeaccounts"
local LIST_KEY = "accounts"
local LIST_TTL = 60
local MOVE_TIMEOUT = 600
local CLOSED_TTL = 300
local COLS = 96

local held = { runs = nil, accounts = nil, error = nil, unfinished = {} }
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
  if held.accounts then
    out[#out + 1] = { id = "acct:+" }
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

local function session_label(session)
  local name = session and model.account_of(accounts(), session.agent)
  for _, account in ipairs(accounts()) do
    if account.name == name and name ~= "default" then
      return model.label(name, account.alias)
    end
  end
  return nil
end

local function say(text, level, command_line, notes)
  state.note = { text = text, level = level or "info", command = command_line, notes = notes }
end

local function login_command(account)
  if account.name == "default" then
    return "claude auth login"
  end
  return "CLAUDE_CONFIG_DIR=" .. account.dir .. " claude auth login"
end

local DONE = {
  added = function(f)
    return ("added %s: enter on it shows how to log in"):format(f[1])
  end,
  preferred = function(f)
    return f[1] .. " is preferred for new sessions"
  end,
  removed = function(f)
    return "removed " .. f[1] .. "; its directory stays"
  end,
  moved = function(f)
    if f[1] == f[2] then
      return ("moved: %s now runs on %s"):format(f[1], f[3])
    end
    return ("moved: %s now runs on %s as %s"):format(f[1], f[3], f[2])
  end,
}

local function start_job(label, args, about)
  job_serial = job_serial + 1
  local words = { helper() }
  for _, arg in ipairs(args) do
    words[#words + 1] = model.quote(arg)
  end
  state.job = {
    key = "job:" .. job_serial,
    cmd = table.concat(words, " "),
    label = label,
    about = about,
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
  held.unfinished = model.unfinished(got.stdout)
  local parsed, err = model.parse(got.stdout)
  if parsed then
    held.accounts, held.error = parsed, nil
    store.accounts = model.publish_accounts(store.accounts, parsed)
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
  if result.ok and result.verb == "checked" then
    local about = job.about
    state.note = nil
    state.confirm = {
      kind = "move",
      account = about.account,
      task = about.task,
      key = about.key,
      fleet = about.fleet,
      notes = result.notes,
      text = model.move_question(about.name, about.from, about.account, result.fields[4]),
    }
    return
  end
  if result.ok and result.verb == "moved" and job.about then
    store.focus_session = job.about.fleet .. ":" .. result.fields[2]
  end
  if result.ok then
    local done = DONE[result.verb]
    if done then
      say(done(result.fields), "ok", nil, result.notes)
    else
      say(result.verb, "ok")
    end
  else
    say(result.message, "bad")
  end
  refresh()
end

local function close()
  state.open, state.mode, state.field, state.confirm, state.picking = nil, nil, nil, nil, nil
end

local function new_session(account)
  if account.logged == "no" then
    say(
      account.name .. " is logged out: log in from a terminal, then press r",
      "bad",
      login_command(account)
    )
    return
  end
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
  local task = model.task_of(session.id)
  if session.host then
    say(session.name .. " runs on another machine: only local sessions move", "bad")
    return
  end
  local label = "checking " .. session.name .. " and " .. account.name
  start_job(label, { "check", task, account.name, session.key }, {
    key = session.key,
    account = account.name,
    name = session.name,
    from = from,
    task = task,
    fleet = session.id:match("^([^:]+):"),
  })
end

local function finish_move(task)
  local fleet = ((thurbox.sessions or {})[1] or {}).id
  for _, move in ipairs(held.unfinished) do
    if move.task == task and not state.job then
      local back = move.phase == "restoring"
      start_job(
        back and ("bringing " .. task .. " back to " .. move.from)
          or ("finishing the move of " .. task .. " to " .. move.to),
        { "move", task, back and move.from or move.to },
        fleet and { fleet = fleet:match("^([^:]+):") }
      )
    end
  end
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
      { "move", ask.task, ask.account, ask.key },
      { fleet = ask.fleet }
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
    local item = cursor():item()
    if item and not item.account then
      state.mode, state.field = "add", textinput.new("")
    elseif state.picking and item then
      state.picking = nil
      ask_move(item.account)
    elseif item then
      new_session(item.account)
    end
  end,
  ["claudeaccounts.new_on_preferred"] = function()
    state.new_on_preferred = true
    if not held.accounts then
      refresh()
    end
  end,
  ["claudeaccounts.move"] = function()
    local session = selected_session()
    if not session or not model.account_of(accounts(), session.agent) then
      say("select a session that runs a Claude account first", "bad")
      return
    end
    state.picking = true
    local from = model.account_of(accounts(), session.agent)
    for _, item in ipairs(items()) do
      if item.account and item.account.name ~= from and item.account.logged ~= "no" then
        cursor():select_by_id(item.id)
        break
      end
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
  ["claudeaccounts.finish"] = function()
    local move = held.unfinished[1]
    if move then
      finish_move(move.task)
    end
  end,
  ["claudeaccounts.close"] = function()
    if state.picking then
      state.picking = nil
    else
      close()
    end
  end,
}

local ALLOWED_DURING_JOB = {
  ["claudeaccounts.next"] = true,
  ["claudeaccounts.previous"] = true,
  ["claudeaccounts.close"] = true,
}

local function act(action)
  if not state.job or ALLOWED_DURING_JOB[action] then
    ACTIONS[action]()
  end
end

local KEYS = {
  j = "claudeaccounts.next",
  l = "claudeaccounts.next",
  right = "claudeaccounts.next",
  h = "claudeaccounts.previous",
  left = "claudeaccounts.previous",
  down = "claudeaccounts.next",
  k = "claudeaccounts.previous",
  up = "claudeaccounts.previous",
  enter = "claudeaccounts.new_session",
  m = "claudeaccounts.move",
  p = "claudeaccounts.prefer",
  a = "claudeaccounts.add",
  x = "claudeaccounts.remove",
  r = "claudeaccounts.refresh",
  f = "claudeaccounts.finish",
  esc = "claudeaccounts.close",
  q = "claudeaccounts.close",
}

local function list_is_due()
  local ttl = state.open and LIST_TTL or CLOSED_TTL
  return state.refresh or not held.asked_ms or thurbox.taken_at_ms - held.asked_ms >= ttl * 1000
end

local function ask_only_when_due()
  if list_is_due() then
    run(LIST_KEY, helper() .. " list", {
      machine = "local",
      ttl = state.open and LIST_TTL or CLOSED_TTL,
      timeout = 60,
      refresh = state.refresh or nil,
    })
    state.refresh, held.asked_ms = nil, thurbox.taken_at_ms
  end
  local job = state.job
  if job and not job.asked then
    run(job.key, job.cmd, { machine = "local", ttl = 86400, timeout = job.timeout })
    job.asked = true
    state.job = job
  end
end

local function start_waiting_session()
  if state.new_on_preferred and held.accounts then
    state.new_on_preferred = nil
    new_session(model.preferred(held.accounts))
  end
end

local function render(ctx)
  local granted = (thurbox.granted or {}).run
  if granted then
    ask_only_when_due()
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
  local session = selected_session()
  local sessions_by = {}
  for _, each in ipairs(thurbox.sessions or {}) do
    local name = model.account_of(accounts(), each.agent)
    if name then
      sessions_by[name] = sessions_by[name] or {}
      table.insert(sessions_by[name], each.name)
    end
  end
  local low = 0
  for _, account in ipairs(accounts()) do
    if (account.session and account.session <= 30) or (account.week and account.week <= 30) then
      low = low + 1
    end
  end
  local view = {
    accounts = accounts(),
    selected = c.index,
    session = session,
    session_account = session and model.account_of(accounts(), session.agent),
    session_label = session_label(session),
    sessions_by = sessions_by,
    now = thurbox.taken_at_ms,
    picking = state.picking,
    confirm = state.confirm,
    mode = state.mode,
    unfinished = held.unfinished,
    field_value = state.field and state.field.value,
    job = state.job,
    error = held.error,
    note = state.note,
    summary = ("%d accounts%s"):format(#accounts(), low > 0 and (" · " .. low .. " low") or ""),
  }
  return render_look.pane(view, ctx)
end

local function accept()
  if state.confirm then
    confirmed()
  elseif state.mode and add_named((state.field or textinput.new("")).value) then
    state.mode, state.field = nil, nil
  end
end

local function cancel()
  if state.confirm then
    state.confirm = nil
  elseif state.mode then
    state.mode, state.field = nil, nil
  else
    state.picking = nil
  end
end

local function press(button)
  if button == "confirm" then
    accept()
  elseif button == "cancel" then
    cancel()
  elseif not state.confirm and not state.mode and not state.job then
    ACTIONS["claudeaccounts." .. button]()
  end
end

local function on_mode_key(key)
  if state.confirm then
    if key.key == "enter" or key.char == "y" then
      accept()
    elseif key.key == "esc" or key.char == "n" then
      cancel()
    end
    return true
  end
  if key.key == "esc" then
    cancel()
    return true
  end
  local field = state.field or textinput.new("")
  if key.key == "enter" then
    accept()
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
  decorates = "sessions",
  decorate = function(tree)
    return render_look.tag_rows(tree, held.accounts)
  end,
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
    { key = "m", action = "claudeaccounts.move", desc = "move session" },
    { key = "p", action = "claudeaccounts.prefer", desc = "prefer" },
    { key = "a", action = "claudeaccounts.add", desc = "add" },
    { key = "x", action = "claudeaccounts.remove", desc = "remove" },
    { key = "r", action = "claudeaccounts.refresh", desc = "refresh" },
    { key = "f", action = "claudeaccounts.finish", desc = "finish an interrupted move" },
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
    if state.open and not state.mode and not state.confirm and ACTIONS[action] then
      act(action)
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
    elseif state.picking and key.key == "enter" then
      act("claudeaccounts.new_session")
      return true
    end
    local action = not (key.ctrl or key.alt or key.cmd)
      and (KEYS[key.char or key.key] or KEYS[key.key])
    if action then
      act(action)
    end
    return true
  end,
  on_click = function(hit)
    if not state.open then
      return false
    end
    local kind, name = (hit.id or ""):match("^(%l+):(.+)$")
    if kind == "do" then
      press(name)
      return true
    end
    if not name or state.mode or state.confirm or state.job then
      return true
    end
    if kind == "finish" then
      finish_move(name)
    elseif kind == "move" then
      cursor():select_by_id("acct:" .. name)
      state.picking = nil
      ask_move(selected_account())
    elseif kind == "acct" then
      cursor():select_by_id(hit.id)
      if name == "+" then
        state.mode, state.field = "add", textinput.new("")
        return true
      end
      if hit.clicks == 2 or state.picking then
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
