# claude-accounts

Several Claude Code accounts in one thurbox: each account's login and quota,
a session on the account you pick, and moving a session to another account
with its conversation.

## What you see

A float, not a slot: `Alt+A` or the palette's **Claude accounts: open** shows
one line per account with its plan, the 5-hour and weekly quota left as bars,
and how many sessions run on it. A ★ marks the preferred account. A session on
a non-default account gets a `◆<label>` chip in the session list,
and the default account gets none. The float never shows an email
address.

## Interface

- Reads:
  - Claude Code config directories: `~/.claude` for `default`, and
    `~/.claude-<name>` for each other account.
  - `claude auth status --json`, run with `CLAUDE_CONFIG_DIR`: `loggedIn`,
    `loginExpiresAt`, `subscriptionType` or `planTier`.
  - `<config dir>/.credentials.json`: `claudeAiOauth.accessToken` and
    `claudeAiOauth.expiresAt`. The token goes only to
    `GET https://api.anthropic.com/api/oauth/usage`, for `five_hour` and
    `seven_day` `{ utilization, resets_at }`.
  - `fleet list tasks --json` and `fleet get task <name>`.
  - From thurbox: `thurbox.sessions`, `thurbox.repos`, `thurbox.granted`,
    `store.selected`.
  - The variable `CLAUDE_ACCOUNTS_MOVE_TIMEOUT`: seconds, default 180.
- Runs: the helper `bin/claude-accounts` with `python3`, through the `run`
  capability, on this machine only: `list`, `add <name>`, `sync`,
  `prefer <name>`, `remove <name>`, `move <task> <account>`. It calls
  `claude` and `fleet`. A session starts through the `sessions` capability.
- Writes:
  - Fleet harness profiles `<Fleet config dir>/harnesses/claude-<name>.toml`
    and `claude-default.toml`. Their first line is
    `# thurbox-claude-accounts account=<name> dir=<dir>`. The helper never
    changes or removes a profile without that line.
  - Account directories `~/.claude-<name>`, mode 0700, with links to
    `settings.json`, `CLAUDE.md`, `skills`, `commands`, `agents`, `plugins`
    and `keybindings.json` of `~/.claude` when they exist.
  - On a move: a copy of `projects/<project>/<conversation>.jsonl` in the
    target account, a Task `<task>-<account>` with
    `CLAUDE_ACCOUNTS_RESUME=<conversation>` in its environment, the labels
    `claude-accounts.thurbox.dev/moved-from` and
    `claude-accounts.thurbox.dev/moved-to`, and a pause of the original.
  - `$XDG_STATE_HOME/thurbox-claude-accounts/preferred`: one account name.
- Exposes:
  - `store.accounts.claude`: a list
    `{ { name = "default", home = "<absolute dir>" }, { name = "<name>", home = "<absolute dir>" }, … }`,
    default first, rewritten at each read. Other keys of `store.accounts`
    are kept.
  - The helper's answer: one line per result, fields separated by tabs.
    `list` prints per account `account`, name, config dir, harness,
    preferred (`1`/`0`), logged in (`yes`/`no`/`?`), login expiry, plan,
    5-hour % left, weekly % left, 5-hour reset, weekly reset. `add` prints
    `ok added <name>`, `sync` `ok synced`, `prefer` `ok preferred <name>`,
    `remove` `ok removed <name> <dir>`, `move`
    `ok moved <task> <new task> <account>`. A refusal is `error<TAB><message>`
    with exit status 1; an unknown verb is `error<TAB>usage: …` with exit
    status 2.
  - Palette actions `claudeaccounts.toggle`, `claudeaccounts.new_on_preferred`,
    `claudeaccounts.add_open`, `claudeaccounts.refresh_open`, none with
    arguments. The action `claudeaccounts.select { name }` selects that
    account in the open float.
  - `store.focus_session`, set to `<fleet>:<new task>` after a move, so
    thurbox selects the moved session.
  - Its state in `thurbox-cli ui state`, mod `claudeaccounts`: `{ open }`.
  - No setting and no `user.*` event.
- Keys: `Alt+A` (global) opens and closes the float. While it is open: `j`
  `k` `up` `down` move, `enter` starts a session on the account, `m` moves the
  selected session, `p` prefers, `a` adds, `x` removes, `r` reads again,
  `esc` `q` close.
- Mouse: a click selects a row, a double-click starts a session, the wheel
  moves the selection, a click outside closes.

## Setup

1. Make sure thurbox is 3.42.1 or later, with Fleet. From 3.42.1, Fleet reads
   a harness profile written while it runs, within about a second, so adding
   an account needs no restart.
2. Make sure `python3` and `sh` are on PATH.
3. Run `thurbox-cli mod check`. The float needs no slot in `layout.lua`.
4. Ask the user which accounts they want, and add each with `a` in the float
   or `bin/claude-accounts add <name>`. The name is lowercase letters,
   digits and `-`, not `default`.
5. A new account is logged out. Give the user the command the float shows,
   `CLAUDE_CONFIG_DIR=~/.claude-<name> claude auth login`, to run in a
   terminal. Do not log in for them.
6. If `~/.claude/settings.json` sets `apiKeyHelper` or an API key in `env`,
   tell the user every account shares it through the link, and that the
   account needs a `settings.json` of its own instead.

## Integration

- This mod provides `accounts`: `store.accounts.claude`, a list of
  `{ name, home }` with one entry per Claude Code account, `home` being the
  account's absolute `CLAUDE_CONFIG_DIR`. The same names and directories come
  from `bin/claude-accounts list` (fields 2 and 3). If an installed mod
  accepts `accounts`, tell the user it can use these accounts, and fill it in
  only if they agree.
- This mod accepts no topic.

## Watch out

- Each read sends each account's OAuth token to Anthropic's usage API. The
  helper never prints, stores or refreshes a token: an expired one gives no
  bar until Claude Code refreshes it. On macOS, where the token is in the
  Keychain, there are no bars.
- Fleet holds every session of a logged-out account until its login check
  passes. `enter` on such an account starts nothing and shows how to log in.
- A move keeps the original until the moved session reports the same
  conversation, then pauses it and never deletes it. Do not wake the
  original after a move. Only sessions on this machine move.
- When Fleet changes its bundled `claude` profile, update the mod and run
  `bin/claude-accounts sync` to write the profiles again.
- Linux only. Windows is not supported: the launcher needs `sh`.
- Another mod may claim `Alt+A`. `mod check` names a clash.

## Remove

1. For each added account, run `bin/claude-accounts remove <name>`. It
   deletes only the account's marked profile and is refused while any Task,
   paused or not, names its harness. Move or delete those Tasks first.
2. Delete `<Fleet config dir>/harnesses/claude-default.toml` if its first
   line is `# thurbox-claude-accounts account=default …` and no Task names
   `claude-default`.
3. The account directories `~/.claude-<name>` hold the user's logins and
   conversations. Ask before deleting any.
4. Delete `$XDG_STATE_HOME/thurbox-claude-accounts/`.
5. Moved Tasks and their originals stay. Tell the user they are theirs to
   keep or delete.
6. If another mod was filled from `accounts`, clear those entries in it.

## Done when

`thurbox-cli mod check` exits 0 and loads `claudeaccounts`, and `Alt+A` shows
one line per account with its plan and quota bars, or `○ logged out` for an
account that is not logged in yet.
