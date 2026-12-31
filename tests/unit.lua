package.preload["lib.theme"] = function()
  return { ok = "ok", warn = "warn", bad = "bad", muted = "muted" }
end
local model = require("thurbox-claude-accounts.lib.model")
local looks = require("thurbox-claude-accounts.lib.looks")

local failures, passed = 0, 0

local function check(name, fn)
  local ok, err = pcall(fn)
  if ok then
    passed = passed + 1
  else
    failures = failures + 1
    io.stderr:write("FAIL " .. name .. ": " .. tostring(err) .. "\n")
  end
end

local function eq(got, want, what)
  if got ~= want then
    error(("%s: got %s, want %s"):format(what or "value", tostring(got), tostring(want)), 2)
  end
end

local LIST = table.concat({
  "account\tdefault\t/h/.claude\tclaude\t0\tyes\t2027-01-01T00:00:00Z\tmax\t34\t59\t2026-12-06T20:30:00Z\t2026-12-08T17:00:00Z",
  "account\twork\t/h/.claude-work\tclaude-work\t1\tno\t-\t-\t?\t?\t-\t-",
  "noise",
}, "\n")

check("parse reads every account row and keeps unknown as nil", function()
  local accounts = assert(model.parse(LIST))
  eq(#accounts, 2, "rows")
  local d, w = accounts[1], accounts[2]
  eq(d.name, "default")
  eq(d.harness, "claude")
  eq(d.preferred, false)
  eq(d.logged, "yes")
  eq(d.plan, "max")
  eq(d.session, 34)
  eq(d.week, 59)
  eq(w.preferred, true)
  eq(w.logged, "no")
  eq(w.plan, nil)
  eq(w.session, nil)
  eq(w.expires, nil)
end)

check("parse reports an error line and an empty answer", function()
  local accounts, err = model.parse("error\tclaude not found\n")
  eq(accounts, nil)
  eq(err, "claude not found")
  local none, why = model.parse("")
  eq(none, nil)
  eq(why, "no accounts in the answer")
end)

check("result reads an action answer", function()
  local r = model.result("ok\tmoved\torig\torig-work\twork\n")
  eq(r.ok, true)
  eq(r.verb, "moved")
  eq(r.fields[1], "orig")
  eq(r.fields[2], "orig-work")
  local bad = model.result("error\torig is working: wait until it is idle\n")
  eq(bad.ok, false)
  eq(bad.message, "orig is working: wait until it is idle")
  eq(model.result("").ok, false)
end)

check("a result carries its notes", function()
  local r = model.result("note\tone\nnote\ttwo\nok\tchecked\tlead\tlead\twork\tsame\n")
  eq(r.verb, "checked")
  eq(table.concat(r.notes, ","), "one,two")
end)

check("unfinished moves are read beside the accounts", function()
  local text = "unfinished\tlead\tdefault\twork\twaiting\nunfinished\tb\twork\tdefault\tdeleting\n"
    .. LIST
  local moves = model.unfinished(text)
  eq(#moves, 2)
  eq(moves[1].task .. moves[1].from .. moves[1].to, "leaddefaultwork")
  eq(moves[1].phase, "waiting")
  eq(moves[2].phase, "deleting")
  eq(#assert(model.parse(text)), #assert(model.parse(LIST)))
end)

check("the question says what happens to the session", function()
  eq(
    model.move_question("A", "x", "y", "same"),
    "Move A from x to y? It keeps its name and conversation."
  )
  eq(
    model.move_question("A", "x", "y", "new"),
    "Move A from x to y? The original is paused, not deleted."
  )
  eq(model.move_question("A", "x", "y", "undo"), "Bring A back to y?")
  eq(model.move_question("A", "x", "y", "finish"), "Finish the move of A to y?")
end)

check("an agent maps to its account", function()
  local accounts = assert(model.parse(LIST))
  eq(model.account_of(accounts, "claude"), "default")
  eq(model.account_of(accounts, "claude-code"), "default")
  eq(model.account_of(accounts, "claude-default"), "default")
  eq(model.account_of(accounts, "claude-work"), "work")
  eq(model.account_of(accounts, "codex"), nil)
end)

check("sessions are counted per account", function()
  local accounts = assert(model.parse(LIST))
  local counts = model.counts(accounts, {
    { agent = "claude" },
    { agent = "claude-default" },
    { agent = "claude-work" },
    { agent = "codex" },
  })
  eq(counts.default, 2)
  eq(counts.work, 1)
end)

check("the preferred account, default when none is marked", function()
  local accounts = assert(model.parse(LIST))
  eq(model.preferred(accounts).name, "work")
  accounts[2].preferred = false
  eq(model.preferred(accounts).name, "default")
end)

check(
  "store.accounts.claude lists every account, default first, and keeps other providers",
  function()
    local accounts = assert(model.parse(LIST))
    accounts[1], accounts[2] = accounts[2], accounts[1]
    local published = model.publish_accounts({ codex = { { name = "x", home = "/x" } } }, accounts)
    eq(#published.claude, 2, "claude entries")
    eq(published.claude[1].name, "default", "default first")
    eq(published.claude[1].home, "/h/.claude", "default home")
    eq(published.claude[2].name, "work", "work")
    eq(published.claude[2].home, "/h/.claude-work", "work home")
    eq(published.codex[1].name, "x", "another provider's accounts stay")
    eq(model.publish_accounts(nil, accounts).claude[1].name, "default", "an empty store")
  end
)

check("a shell word is quoted whole", function()
  eq(model.quote("a b"), "'a b'")
  eq(model.quote("it's"), "'it'\\''s'")
end)

check("account names follow the helper's rule", function()
  eq(model.valid_name("work"), true)
  eq(model.valid_name("team-2"), true)
  eq(model.valid_name("default"), false)
  eq(model.valid_name("Work"), false)
  eq(model.valid_name("-x"), false)
  eq(model.valid_name(""), false)
  eq(model.valid_name(string.rep("a", 32)), false)
end)

check("a task name is the session id after its fleet", function()
  eq(model.task_of("local:fix-login"), "fix-login")
  eq(model.task_of("plain"), "plain")
end)

check("a session's repository is an absolute path, never its display name", function()
  local repos = { { name = "repo", path = "/w/repo" }, { name = "other", path = "/w/other" } }
  eq(model.repo_path({ repo = "repo", repos = {} }, repos), "/w/repo")
  eq(model.repo_path({ repo = "gone", repos = { "/x/gone" } }, repos), "/x/gone")
  eq(model.repo_path({ repo = "gone", repos = { "gone" } }, repos), nil)
  eq(model.repo_path({ repo = "gone", repos = { "gone" }, cwd = "/w/wt" }, repos), "/w/wt")
  eq(model.repo_path(nil, repos), nil)
end)

check("a new session gets the first free name for its account and repository", function()
  eq(model.session_name("work", "/w/My Repo", {}), "work-my-repo-1")
  eq(
    model.session_name("work", "/w/app", { { name = "work-app-1" }, { name = "work-app-2" } }),
    "work-app-3"
  )
end)

local function row_text(spans)
  local out = {}
  for _, span in ipairs(spans) do
    out[#out + 1] = span.text
  end
  return table.concat(out)
end

local function tag_of(name, near)
  return { text = "◆" .. name, style = { fg = "tone", bg = near and near.bg } }
end

check("a bundled session row gets its account chip in its padding", function()
  local row = {
    type = "text",
    id = "s1",
    class = "row session-row",
    text = { { { text = "○ docs-pass          " }, { text = "9s" } } },
  }
  local tree = { type = "box", children = { row } }
  model.tag_tree(tree, { s1 = "side" }, tag_of)
  eq(row_text(row.text[1]), "○ docs-pass    ◆side 9s", "row")
end)

check("a row whose spans all carry the session id is found by them", function()
  local spans = {
    { text = "▌", id = "s2", role = "card", style = { bg = "b" } },
    { text = "docs-pass        ", id = "s2", role = "card", style = { bg = "b" } },
    { text = "9s", id = "s2", role = "card", style = { bg = "b" } },
  }
  local header = { { text = "IDLE · 1 " }, { text = "──────────" } }
  local tree = { type = "box", children = { { type = "text", text = { header, spans } } } }
  model.tag_tree(tree, { s2 = "work" }, tag_of)
  eq(row_text(spans), "▌docs-pass  ◆work 9s", "row")
  eq(row_text(header), "IDLE · 1 ──────────", "header untouched")
  for _, span in ipairs(spans) do
    eq(span.id, "s2", "every span keeps the click target")
    eq(span.style and span.style.bg, "b", "every span keeps the card background")
  end
end)

check("a full row gives the end of its last long text to the chip", function()
  local spans = { { text = "○ fix-login  " }, { text = "idle · hook (clau…" } }
  local tree = { type = "text", id = "s1", class = "session-row", text = { spans } }
  model.tag_tree(tree, { s1 = "side" }, tag_of)
  eq(row_text(spans), "○ fix-login  idle · hook… ◆side", "row")
end)

check("a row too narrow for the chip is left as it was", function()
  local spans = { { text = "○ " }, { text = "docs" }, { text = "9s" } }
  local tree = { type = "text", id = "s1", class = "session-row", text = { spans } }
  model.tag_tree(tree, { s1 = "side" }, tag_of)
  eq(row_text(spans), "○ docs9s", "row")
end)

check(
  "an account's label is its alias, else initials, else its name, in 4 cells at most",
  function()
    eq(model.label("client-acme-production"), "cap", "initials of a long name")
    eq(model.label("work"), "work", "a short name")
    eq(model.label("enterprise"), "ente", "a long single word")
    eq(model.label("a-b-c-d-e"), "abcd", "initials stop at 4")
    eq(model.label("work", "wk"), "wk", "an alias wins")
    eq(model.label("work", "workstation"), "work", "an alias is cut to 4")
    eq(model.label("work", "é€ü☃x"), "é€ü☃", "an alias is cut by characters")
    eq(model.label("work", ""), "work", "an empty alias is no alias")
    eq(model.label("work", "  "), "work", "a blank alias is no alias")
    eq(model.label("work", " wk "), "wk", "an alias is trimmed")
  end
)

check("a configured colour that names a role wins, an unknown one keeps the fallback", function()
  local roles = { accent = "ACCENT" }
  local function role_of(name)
    return roles[name]
  end
  eq(model.chip_colour({ colour = "accent" }, role_of, "tone"), "ACCENT", "known role")
  eq(model.chip_colour({ colour = "nope" }, role_of, "tone"), "tone", "unknown role")
  eq(model.chip_colour({}, role_of, "tone"), "tone", "no colour")
end)

check("parse reads the alias and colour columns", function()
  local accounts = assert(
    model.parse(
      LIST .. "\naccount\tpro\t/h/.claude-pro\tclaude-pro\t0\tyes\t-\t-\t-\t-\t-\t-\tp\taccent"
    )
  )
  eq(accounts[3].alias, "p", "alias")
  eq(accounts[3].colour, "accent", "colour")
  eq(accounts[2].alias, nil, "no alias")
  eq(accounts[2].colour, nil, "no colour")
end)

check("a default row gets no chip, another gets a chip", function()
  local function row()
    return { { text = "○ docs-pass          " }, { text = "9s" } }
  end
  local mine, other = row(), row()
  local tree = {
    type = "box",
    children = {
      { type = "text", id = "a", class = "session-row", text = { mine } },
      { type = "text", id = "b", class = "session-row", text = { other } },
    },
  }
  model.tag_tree(tree, { a = "default", b = "side" }, function(name)
    if name ~= "default" then
      return { text = "◆sd" }
    end
  end)
  eq(row_text(mine), "○ docs-pass          9s", "default row")
  eq(row_text(other), "○ docs-pass      ◆sd 9s", "other row")
end)

check("a window turns amber at 70% used and red at 90% used", function()
  eq(looks.tone(31), "ok", "69% used")
  eq(looks.tone(30), "warn", "70% used")
  eq(looks.tone(11), "warn", "89% used")
  eq(looks.tone(10), "bad", "90% used")
  eq(looks.tone(nil), "muted", "unknown")
end)

check("a bar fills one cell per tenth left and keeps its width", function()
  local spans = looks.bar(34, 10)
  eq(spans[1].text, ("▰"):rep(3), "filled")
  eq(spans[2].text, ("▱"):rep(7), "rest")
  eq(looks.bar(nil, 10)[1].text, ("▱"):rep(10), "unknown is empty")
end)

print(("%d passed, %d failed"):format(passed, failures))
os.exit(failures == 0 and 0 or 1)
