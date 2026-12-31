# thurbox-claude-accounts

Several Claude Code accounts in one thurbox: see each account's login and
quota, start a session on the account you choose, and move a running session
to another account with its conversation.

![The accounts picker: one line per account with its plan, 5-hour and weekly quota bars and session count](https://github.com/Thurbeen/thurbox-claude-accounts/releases/download/v0.1.0/after-accounts.png)

## Install

```sh
thurbox-cli mod install git+https://github.com/Thurbeen/thurbox-claude-accounts
```

The clone lands at `<interface dir>/thurbox-claude-accounts/`. The pane is a
float, so it needs no layout slot. `Alt+A` opens it, and so does
**Claude accounts: open** in the command palette (`Ctrl+P`).

Requirements:

- thurbox 3.43.0 or later, with Fleet. A move needs its
  `spec.resumeConversation`. Fleet reads a profile written while it runs, so a
  new account starts sessions with no restart.
- `python3` on PATH. The helper `bin/claude-accounts` uses only its standard
  library.
- `sh` on PATH. A session's agent starts through it.

The quota bars come from the helper. For each account it reads the OAuth
access token that Claude Code stores in `<config dir>/.credentials.json` and
asks `https://api.anthropic.com/api/oauth/usage` for the account's usage. The
token goes to that address only. The helper never prints it, never stores it
elsewhere and never refreshes it: an expired token gives no bar until Claude
Code refreshes it. Where Claude Code keeps the token elsewhere (the macOS
Keychain), the accounts show no bars.

The pane declares two capabilities: `run`, to run the helper, and `sessions`,
to create a session.

## What an account is

An account is a Claude Code config directory and a Fleet harness profile that
points at it.

| Account | Config directory | Fleet harness |
| --- | --- | --- |
| `default` | `~/.claude` | `claude` (Fleet's own), and `claude-default` for moves |
| `<name>` | `~/.claude-<name>` | `claude-<name>` |

Claude Code keeps one login per config directory, and `CLAUDE_CONFIG_DIR`
selects the directory. The helper writes each profile to
`<Fleet config dir>/harnesses/claude-<name>.toml`. A profile is a copy of
Fleet's bundled `claude` profile with these changes:

- `[launch] env` sets `CLAUDE_CONFIG_DIR`.
- `[screen] rules = "claude"`, so Fleet reads the agent's state off its
  screen as it does for `claude`.
- `[login.check]` and `[login.probe]` run with the same `CLAUDE_CONFIG_DIR`.
  So each account gets its own Fleet Login, and a logged-out account holds
  only its own sessions.
- The agent starts through `sh -c`. When the Task's environment holds
  `CLAUDE_ACCOUNTS_RESUME` and Fleet passed no `--resume`, the script adds
  `--resume <conversation>`.

The first line of each profile marks it as written by this mod. The helper
never changes or removes a profile without that mark.

The default account gets two Fleet Logins on `~/.claude`: `claude.local`
and `claude-default.local`. Each runs its own login check.

A new account directory gets symbolic links to these items of `~/.claude`,
when they exist: `settings.json`, `CLAUDE.md`, `skills`, `commands`, `agents`,
`plugins` and `keybindings.json`. The login, `.claude.json`, the history and
the projects stay per account. **A shared `settings.json` is shared whole**:
when it sets `apiKeyHelper` or an API key in `env`, every account uses that
one credential. Replace the link with a file of the account's own in that
case.

## Use

| Key | Mouse | Action |
| --- | --- | --- |
| `j` / `k`, `↓` / `↑` | wheel, click | select an account |
| `enter` | double-click | start a session on the account, in the selected session's repository; on **+ add account…**, add one |
| `m`, account, `enter` | **→ move here** on the account's row | move the selected session to the account (asks once) |
| `p` | | prefer the account; **new session on the preferred account** in the palette uses it |
| `a` | | add an account by name |
| `x` | | remove the account's Fleet profile (asks first); its directory stays. Refused while a Task runs on the account |
| `r` | | read the accounts again |
| `f` | click on the ⚠ line | finish a move that was interrupted, or check one that waits for an answer |
| `esc` / `q` | click outside | close |

The key hints at the bottom, and **confirm** and **cancel** under a question,
are buttons.

A new account is logged out, and Fleet holds every session of a logged-out
account until its login check passes. So `enter` on a logged-out account
starts nothing: it shows the command that logs it in, for example
`CLAUDE_CONFIG_DIR=~/.claude-work claude auth login`. Run it in a terminal,
then press `r`. The account's row shows its quota, and its sessions start.

The pane never shows an email address. It shows one line per account: a ★ on
the preferred one, the plan, and the 5-hour and weekly quota left as bars. A
bar turns amber at 70% used and red at 90% used. The line ends with how many
sessions run on the account. A logged-out account says so, and `enter` on it shows how to log in.
The title counts the accounts and how many are low.

## The session list

A session on the default account shows nothing extra. A session on any other
account ends its row with a marker of `◆` and a label of at most 4 characters.

```text
○ alpha  idle · hook (claude) …        default: no marker
○ beta  idle · hook (claud… ◆wk        label set in the config
○ gamma  idle · hook (cla… ◆cap        derived: client-acme-production
```

The label is the account's `label` from the config, else the initials of a
hyphenated name (`client-acme-production` is `cap`), else the name. Every label
is cut to 4 characters. The marker is coloured like that account's tighter
quota window, or red when it is logged out. The pane shows the full account
names, and its header reads `runs on <account> ◆<label>`.

A row gets the marker when its node carries the session's id with the class
`session-row`, or when all its spans carry that id.

### Config

An optional file, `$XDG_CONFIG_HOME/thurbox-claude-accounts/config.toml`
(`~/.config/thurbox-claude-accounts/config.toml`), read by the helper at each
`list`. A missing or broken file means no overrides.

```toml
[accounts.work]
label = "wk"
colour = "accent"
```

| Key | Meaning |
| --- | --- |
| `label` | The marker's text, cut to 4 characters |
| `colour` | A thurbox theme role (`accent`, `accent_bright`, `status_done`, `branch_name`, …). An unknown role, or none, keeps the quota colour. The default account has no marker, so its entry is unused |

## Moving a session

Select the session in thurbox, open the pane, and click **→ move here** on an
account's row. The pane checks the move, says what will change, and asks once.

```text
all workspaces file://  ──▶ same name:  save ▶ delete ▶ create on the account ▶ confirm
                                          └────────── on failure ─────────▶ create on the old account
a worktree Fleet made   ──▶ new Task <task>-<account> ▶ confirm ▶ pause the original
```

The pane chooses; you do not need to know which one applies. Deleting a Task
releases a worktree that Fleet made, so only a session with nothing but
`file://` workspaces can keep its name. A Task that a CronTask, a Workflow or
a chat thread owns also gets a new Task.

A move is refused, with nothing changed, unless the session runs on this
machine, reported a conversation, and is idle with no background command, or
paused. The target account must be logged in.

Both moves copy these to the target account, and delete nothing from the old
one:

- the transcript `projects/<project>/<conversation>.jsonl` and the directory
  beside it. A shorter copy that the transcript continues is brought up to
  date. Any other file at that path is kept beside it, as
  `<conversation>.jsonl.replaced-<time>`.
- `session-env/<conversation>` and `file-history/<conversation>`.
- the project's memory, `projects/<project>/memory`. When both accounts have a
  file and they differ, the newer one wins. `MEMORY.md` gets the lines of both.
  The text it replaces is kept in
  `$XDG_STATE_HOME/thurbox-claude-accounts/memory-backup/`.

### When the session keeps its name

`fleet send <name>` and the children reach the moved session as before. It
keeps its labels, brief, amendments, model, environment and subscriptions, and
Fleet starts it on the conversation with `spec.resumeConversation`. The Task
itself is a new one, with a new uid. This is what changes:

| What | After the move |
| --- | --- |
| The brief | Fleet sends it again. A notice tells the session that it is the same work. |
| Messages not delivered yet | Sent to the new Task, each with its sender. |
| Children | They name the old uid, and Fleet never changes that. Fleet stops relaying their Questions, Artifacts and results to this session, and shows their Questions and results to you. The session gets a Board notice of each child's events instead, for at most 16 subscriptions. It is told which children are not covered. |
| A child that moves later | Names its parent's new uid, so Fleet relays from it again. |
| Declared changes, open Questions, a recorded result | They stay with the archived Task. The session is told to declare or record them again. |

A complete remedy for the children needs Fleet: a way to change a child's
`gateway.fleet.dev/parent-uid`, or to move a Task to another harness without a
new uid.

### Confirming

The move is confirmed when the session's agent reports either:

- the same conversation, or
- another conversation whose transcript holds the original's last message,
  named in `forkedFrom`. Between accounts of different organizations, Claude
  copies the conversation to a new id and cannot use the earlier thinking.

Any other conversation is a failure, however healthy the session looks. The
one exception is a session that an interrupted or waiting move left running: you
may have started another conversation in it, so finishing the move leaves it
alone and says so.

When the target account does not trust the folder, Claude asks and Fleet does
not answer. The pane says so before the move. After it, the session waits: open
it and answer. The ⚠ line goes away once the session reports. Moving the
session back before that undoes the move, and takes along the messages and
amendments that arrived since. Moving it back later is an ordinary move, so
the work done on the new account goes with it.

### When a step fails

| Failure | Same name | New Task |
| --- | --- | --- |
| Before anything is deleted | Nothing changed | Nothing changed |
| Fleet refuses the new Task, or the session does not continue the conversation (180 s) | The Task is created again on the old account, with its brief and undelivered messages | The new Task is deleted, and the original is as it was |
| The move is killed, or Fleet does not release the Task | The Task is saved in `moves/<task>.json`. The pane shows a ⚠ line: click it to finish, or run `move <task> <old account>` to undo | Run the move again |
| The original's transcript changes during the move | Checked again after the session stopped | Both stay, and the original is not paused. Delete the new Task and move again, or keep both |
| The original cannot be paused | Does not apply | The error says so. Pause it before you type in the moved session |

### Limits of a move

- **An original in a worktree is never deleted.** Deleting it would release
  the worktree that the moved session works in. Delete it only after that work
  is merged or no longer needed. Do not wake it after a move: two agents would
  then work in one directory.
- A new Task `<task>-<account>` does not carry the brief.
- Only sessions on this machine move. A session on a remote place needs the
  account's directory and profile on that place.
- The conversation moves, not the agent's process.
- Before it deletes a Task, the helper has Fleet accept the new one under the
  name `move-check-<uid>`, never started, and deletes it. It shows in
  `fleet archive list`.
- A session on another harness (`codex`, …) is not a Claude account and does
  not move.

## Limits

- thurbox finds a Claude transcript in its own `CLAUDE_CONFIG_DIR` only. A
  thurbox feature that reads transcripts may not find one of a session on
  another account.
- The profiles copy Fleet 3.38's bundled `claude` profile. When Fleet changes
  its own, update the mod and run `bin/claude-accounts sync` to write the
  profiles again.
- Tested on Linux only. Windows is not supported: the launcher needs `sh`.

## Interface

What the mod reads and what it exposes, so another mod or your own agent can
work with it. The mod reads nothing from other mods and writes nothing for
them.

### Reads

| What | Exact name | Shape |
| --- | --- | --- |
| Config directories | `~/.claude`, `~/.claude-<name>` | Claude Code config directories |
| Login | `claude auth status --json`, run with `CLAUDE_CONFIG_DIR` | `loggedIn`, `loginExpiresAt`, `subscriptionType` or `planTier` |
| Token for the quota | `<config dir>/.credentials.json` | `claudeAiOauth.accessToken`, `claudeAiOauth.expiresAt` (ms) |
| Usage | `GET https://api.anthropic.com/api/oauth/usage` | `five_hour` and `seven_day`, each `{ utilization, resets_at }` |
| Preferred account | `$XDG_STATE_HOME/thurbox-claude-accounts/preferred` | one account name |
| Account display | `$XDG_CONFIG_HOME/thurbox-claude-accounts/config.toml` | `[accounts.<name>]` with `label` and `colour`, both strings |
| Folder trust | `projects` in `~/.claude.json` or `<config dir>/.claude.json` | `hasTrustDialogAccepted` of the session's folder |
| Fleet | `fleet list tasks --json`, `fleet get task`, `fleet get board fleet`, `fleet version --json` | Fleet's JSON |
| thurbox | `thurbox.sessions`, `thurbox.repos`, `store.selected` | thurbox API 6 |
| Environment | `CLAUDE_ACCOUNTS_MOVE_TIMEOUT` | seconds, default 180 |

### Exposes

| What | Exact name | Shape |
| --- | --- | --- |
| Account list | `store.accounts.claude` | `{ { name = "default", home = "/home/you/.claude" }, { name = "<name>", home = "<config dir>" }, … }`, default first, refreshed at each read. Other keys of `store.accounts` are kept |
| Fleet harnesses | `<Fleet config dir>/harnesses/claude-<name>.toml`, `claude-default.toml` | Fleet harness profiles, first line `# thurbox-claude-accounts account=<name> dir=<dir>` |
| Session list | the `decorates = "sessions"` hook | `◆<label>` at the end of each row of a session on a non-default account; nothing on the default account |
| Task labels | `claude-accounts.thurbox.dev/moved-from`, `claude-accounts.thurbox.dev/moved-to` | Task names |
| Task label | `claude-accounts.thurbox.dev/move` | `<old uid>.<account>`, on a Task made again under its name |
| Task environment | `CLAUDE_ACCOUNTS_RESUME` | a conversation id, on Tasks that v0.1.2 and earlier moved; the profiles still read it |
| Unfinished moves | `$XDG_STATE_HOME/thurbox-claude-accounts/moves/<task>.json` | the saved Task and the move's phase, mode 0600 |
| Palette actions | `claudeaccounts.toggle`, `claudeaccounts.new_on_preferred`, `claudeaccounts.add_open`, `claudeaccounts.refresh_open` | no arguments |
| Catalog action | `claudeaccounts.select` | `{ name = "<account>" }`, selects that account in the pane |
| Key | `Alt+A` | opens the pane |
| CLI | `bin/claude-accounts list\|add <name>\|sync\|prefer <name>\|remove <name>\|check <task> <account>\|move <task> <account>` | tab-separated lines, below |

The CLI prints one line per result, fields separated by tabs. A refusal is
`error<TAB><message>` with exit status 1.

| Verb | Output |
| --- | --- |
| `list` | per account: `account`, name, config dir, harness, preferred (`1`/`0`), logged in (`yes`/`no`/`?`), login expiry, plan, 5-hour % left, weekly % left, 5-hour reset, weekly reset, label, colour. Unknown is `?` or `-` |
| `add <name>` | `ok added <name>` |
| `sync` | `ok synced` |
| `prefer <name>` | `ok preferred <name>` |
| `remove <name>` | `ok removed <name> <dir>` |
| `check <task> <account> [<session key>]` | `note <text>` lines, then `ok checked <task> <new task> <account> <same\|new\|finish\|undo>`; changes nothing |
| `move <task> <account> [<session key>]` | `note <text>` lines, then `ok moved <task> <new task> <account>` |

`list` also prints `unfinished <task> <from> <to> <phase>` for each move that
is not finished. With a session key, `check` and `move` refuse a Task whose
`status.session.key` is another one: the pane passes the selected session's, so
a session of another Fleet is never mistaken for a local Task of the same name.
`remove` is refused while an unfinished move names the account.

Fleet picks up a written profile on its next sweep, within about a second,
and holds a Task on that harness until then. The mod never restarts Fleet.

## Develop

| Command | Proves |
| --- | --- |
| `selene . && stylua --check .` | The Lua is sound and stays in the mod sandbox |
| `tests/run.sh` | The pure Lua model, under Lua 5.4, and the helper, against a fake `claude`, a fake `fleet` and a local usage server |
| `tests/e2e/new_session.sh` | A session on an account added while Fleet runs, with real Fleet and runtime-mux |
| `tests/e2e/move_session.sh` | A move of a session in a worktree, with real Fleet and runtime-mux, under a throwaway HOME |
| `tests/e2e/move_in_place.sh` | A move that keeps the name, with a brief, a child and undelivered messages; a copy between organizations; the rollback; an account that does not trust the folder |
| `tests/e2e/pane.sh` | The pane in a real thurbox: keys, mouse, palette, a move, a new account |
| `tests/e2e/session_list.sh` | The account marker on each row of the session list, with a configured and a derived label |
| `tests/recipe.sh` | `mod.toml`'s `[agent]` and `RECIPE.md` follow thurbox's recipe contract |
| `tests/version.sh <tag>` | `mod.toml` at that tag says `version = "<tag>"`. The Release workflow runs it on every `v*` tag |
| `tests/no-captures.sh` | No capture, screenshot or video is committed: pictures ship as release assets |
| `demo/record.sh` | Records the demo pictures and `demo.gif`, built from the after pictures, with the Doom theme into `media/`, which git ignores. Upload them to the release; `[gallery] media` in `mod.toml` names the `demo.gif` of a release |

The end-to-end tests use a fake `claude` that reports to Fleet as Claude
Code's hooks do, and mock accounts. They never read a real login.

The pane calls `run` only when it needs a new answer, not on every render.
thurbox collects a finished `run` only on a loop pass that brings no new `run`
call (`serve_runs` in `crates/thurbox/src/coordinator/mod.rs`), and it keeps
the answers. A pane that asks on every render can miss its answer until the
next key, which happens on a busy machine.

### Releasing

`mod.toml` on `main` already carries the version of the next release. Push
that version as a tag, wait for the Release workflow to pass on it, then
create the release from the existing tag. Run `demo/record.sh` and upload
the pictures and `demo.gif` from `media/` to the release; when the gallery
should show the new GIF, point `[gallery] media` in `mod.toml` at it. Then bump
`mod.toml` to the next patch in a pull request.

### Before and after

| Before | After |
| --- | --- |
| ![The command palette has no account command](https://github.com/Thurbeen/thurbox-claude-accounts/releases/download/v0.1.0/before-palette.png) | ![Picking the account to move a session to](https://github.com/Thurbeen/thurbox-claude-accounts/releases/download/v0.1.0/after-pick.png) |
| ![The session list without account chips](https://github.com/Thurbeen/thurbox-claude-accounts/releases/download/v0.1.0/before-sessions.png) | ![Moved: the session runs on work, on the same conversation, and its row says so](https://github.com/Thurbeen/thurbox-claude-accounts/releases/download/v0.1.0/after-moved.png) |
