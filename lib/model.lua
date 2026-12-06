local M = {}

local DEFAULT_HARNESSES = { claude = true, ["claude-code"] = true, ["claude-default"] = true }

local function split(line)
  local fields = {}
  for field in (line .. "\t"):gmatch("([^\t]*)\t") do
    fields[#fields + 1] = field
  end
  return fields
end

local function known(value)
  if value == nil or value == "" or value == "-" or value == "?" then
    return nil
  end
  return value
end

local function lines(text)
  return (text or ""):gmatch("[^\n]+")
end

function M.parse(stdout)
  local accounts = {}
  for line in lines(stdout) do
    local f = split(line)
    if f[1] == "error" then
      return nil, f[2] or "the helper failed"
    elseif f[1] == "account" then
      accounts[#accounts + 1] = {
        name = f[2],
        dir = f[3],
        harness = f[4],
        preferred = f[5] == "1",
        logged = f[6] or "?",
        expires = known(f[7]),
        plan = known(f[8]),
        session = tonumber(known(f[9]) or ""),
        week = tonumber(known(f[10]) or ""),
        session_reset = known(f[11]),
        week_reset = known(f[12]),
        quota_state = known(f[13]),
      }
    end
  end
  if #accounts == 0 then
    return nil, "no accounts in the answer"
  end
  return accounts
end

function M.result(stdout)
  for line in lines(stdout) do
    local f = split(line)
    if f[1] == "ok" then
      return { ok = true, verb = f[2], fields = { table.unpack(f, 3) } }
    elseif f[1] == "error" then
      return { ok = false, message = f[2] or "failed" }
    end
  end
  return { ok = false, message = "no answer from the helper" }
end

function M.account_of(accounts, agent)
  if DEFAULT_HARNESSES[agent or ""] then
    return "default"
  end
  for _, account in ipairs(accounts or {}) do
    if account.harness == agent then
      return account.name
    end
  end
  return nil
end

function M.counts(accounts, sessions)
  local counts = {}
  for _, session in ipairs(sessions or {}) do
    local name = M.account_of(accounts, session.agent)
    if name then
      counts[name] = (counts[name] or 0) + 1
    end
  end
  return counts
end

function M.preferred(accounts)
  for _, account in ipairs(accounts or {}) do
    if account.preferred then
      return account
    end
  end
  return (accounts or {})[1]
end

local function days_from_civil(y, m, d)
  y = m <= 2 and y - 1 or y
  local era = math.floor((y >= 0 and y or y - 399) / 400)
  local yoe = y - era * 400
  local doy = math.floor((153 * (m + (m > 2 and -3 or 9)) + 2) / 5) + d - 1
  local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
  return era * 146097 + doe - 719468
end

function M.iso_ms(text)
  local y, mo, d, h, mi, s = (text or ""):match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
  if not y then
    return nil
  end
  local offset = 0
  local sign, oh, om = text:match("([+-])(%d%d):(%d%d)$")
  if sign then
    offset = (tonumber(oh) * 60 + tonumber(om)) * 60 * (sign == "+" and 1 or -1)
  end
  local days = days_from_civil(tonumber(y), tonumber(mo), tonumber(d))
  local seconds = days * 86400 + tonumber(h) * 3600 + tonumber(mi) * 60 + tonumber(s) - offset
  return seconds * 1000
end

function M.until_text(now_ms, iso)
  local at = M.iso_ms(iso)
  if not at or not now_ms then
    return nil
  end
  local minutes = math.floor((at - now_ms) / 60000)
  if minutes <= 0 then
    return at > now_ms and "1m" or "now"
  end
  if minutes < 60 then
    return ("%dm"):format(minutes)
  end
  if minutes < 24 * 60 then
    return ("%dh%02dm"):format(math.floor(minutes / 60), minutes % 60)
  end
  return ("%dd%dh"):format(math.floor(minutes / 1440), math.floor((minutes % 1440) / 60))
end

function M.quote(word)
  return "'" .. tostring(word):gsub("'", "'\\''") .. "'"
end

function M.valid_name(name)
  return type(name) == "string"
    and name ~= "default"
    and #name <= 31
    and name:match("^[a-z0-9][a-z0-9-]*$") ~= nil
end

function M.task_of(session_id)
  return (session_id or ""):match("^[^:]+:(.+)$") or session_id
end

function M.repo_path(session, repos)
  if not session then
    return nil
  end
  for _, repo in ipairs(repos or {}) do
    if repo.name == session.repo then
      return repo.path
    end
  end
  for _, path in ipairs(session.repos or {}) do
    if path:sub(1, 1) == "/" then
      return path
    end
  end
  local cwd = session.cwd
  return cwd and cwd:sub(1, 1) == "/" and cwd or nil
end

function M.session_name(account, repo, sessions)
  local base = (repo or ""):match("([^/]+)/*$") or "session"
  base = base:lower():gsub("[^a-z0-9]+", "-"):gsub("^-+", ""):gsub("-+$", "")
  local taken = {}
  for _, session in ipairs(sessions or {}) do
    taken[session.name or ""] = true
  end
  local n = 1
  while taken[("%s-%s-%d"):format(account, base, n)] do
    n = n + 1
  end
  return ("%s-%s-%d"):format(account, base, n)
end

local function line_session(node, spans)
  if node.id and (node.class or ""):find("session-row", 1, true) then
    return node.id
  end
  local id = spans[1] and spans[1].id
  if not id then
    return nil
  end
  for _, span in ipairs(spans) do
    if span.id ~= id then
      return nil
    end
  end
  return id
end

local function width(text)
  return utf8.len(text) or #text
end

local function chip_into(spans, chip)
  local need = width(chip.text) + 1
  local function place(index, kept, before, after)
    local span = spans[index]
    local function like(text, style)
      return { text = text, style = style or span.style, id = span.id, role = span.role }
    end
    spans[index] = like(kept)
    table.insert(spans, index + 1, like(before))
    table.insert(spans, index + 2, like(chip.text, chip.style))
    table.insert(spans, index + 3, like(after))
  end
  for index = #spans, 1, -1 do
    local text = spans[index].text or ""
    local pad = text:match("( +)$")
    if pad and #pad > need then
      place(index, text:sub(1, #text - need), "", " ")
      return
    end
  end
  for index = #spans, 1, -1 do
    local text = spans[index].text or ""
    local keep = width(text) - need - 1
    if keep >= 3 then
      place(index, text:sub(1, utf8.offset(text, keep + 1) - 1) .. "…", " ", "")
      return
    end
  end
end

function M.tag_tree(node, accounts_by_session, tag_of)
  if type(node) ~= "table" then
    return node
  end
  if node.type == "text" then
    for _, spans in ipairs(node.text or {}) do
      local id = type(spans) == "table" and line_session(node, spans)
      local name = id and accounts_by_session[id]
      if name then
        local near = spans[1] and spans[1].style
        chip_into(spans, tag_of(name, near))
      end
    end
  end
  for _, child in ipairs(node.children or {}) do
    M.tag_tree(child, accounts_by_session, tag_of)
  end
  return node
end

return M
