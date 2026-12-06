local model = require("thurbox-claude-accounts.lib.model")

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
  "account\tdefault\t/h/.claude\tclaude\t0\tyes\t2027-01-01T00:00:00Z\tmax\t34\t59\t2026-12-06T20:30:00Z\t2026-12-08T17:00:00Z\tfresh",
  "account\twork\t/h/.claude-work\tclaude-work\t1\tno\t-\t-\t?\t?\t-\t-\tauth_required",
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
  eq(d.session_reset, "2026-12-06T20:30:00Z")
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

check("time until a reset, from the host clock", function()
  local now = model.iso_ms("2026-12-06T18:00:00Z")
  eq(model.iso_ms("1970-01-01T00:00:01Z"), 1000)
  eq(model.until_text(now, "2026-12-06T20:30:00.164420+00:00"), "2h30m")
  eq(model.until_text(now, "2026-12-08T17:00:00Z"), "1d23h")
  eq(model.until_text(now, "2026-12-06T18:00:30Z"), "1m")
  eq(model.until_text(now, "2026-12-06T17:00:00Z"), "now")
  eq(model.until_text(now, nil), nil)
  eq(model.until_text(nil, "2026-12-06T20:30:00Z"), nil)
end)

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

print(("%d passed, %d failed"):format(passed, failures))
os.exit(failures == 0 and 0 or 1)
