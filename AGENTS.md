# Agent rules

thurbox-claude-accounts is a thurbox interface pane (Lua) and a helper
(`bin/claude-accounts`, Python 3 standard library). Read README.md first.

- For an issue, first write an end-to-end test that reproduces it, and see it
  fail for the intended reason. New behaviour starts with a failing test.
- Never give estimates of time, effort or completion.
- Keep it simple. Prefer a diagram to a long explanation.
- Check versions in registries and release pages; never guess one.
- Write no comments in code.

## Boundaries

- The pane does no I/O of its own. It runs the helper through `run` and draws
  its tab-separated answer. `lib/model.lua` is pure and unit tested.
- The helper never prints an email address, a token or a credential file's
  contents, and never reads a credential file. Tests assert it.
- The helper reads `projects` in an account's `.claude.json`, for the folder
  trust, and nothing else of it. It never writes trust and never answers a
  question of Claude's.
- The helper writes only profiles it marks, account directories it creates,
  copies of a conversation and of its project memory, and its own state under
  `$XDG_STATE_HOME/thurbox-claude-accounts/`. It never overwrites a memory
  file without a copy of the old text there.
- It deletes a marked profile on `remove`, a Task it created, and one Task it
  did not create: the original of a move that keeps the name. It deletes that
  one only when every `spec.workspace` URL is `file://`, the target's manifest
  was accepted in a rehearsal, and the Task is saved in `moves/<task>.json`.
- After that delete, every failure recreates the Task on its old account from
  the saved file, with what reached the new one since. Undo and finish first
  look whether the session already goes on: they never delete its work. The
  file goes only once the Task exists again.
- Any other move never deletes the original, and never pauses it before the
  moved session is confirmed.
- A moved session is confirmed on the original's conversation id, or on
  another id whose transcript names the original's last message in
  `forkedFrom`: between organizations, Claude copies a conversation to a new
  id. Any other conversation is a failed move. Never print, log or store the
  text Claude shows for the copy: it holds an email address.
- The pane asks for a run only when it needs a new answer. thurbox collects
  finished runs only on a pass with no new `run` call.
- Tests and captures use mock accounts and a fake `claude`; never a real login.

## Tests

| Command | Proves |
| --- | --- |
| `selene . && stylua --check .` | The Lua is sound and stays in the sandbox |
| `tests/run.sh` | No captures committed; the model under Lua 5.4; the helper against fakes |
| `tests/recipe.sh` | mod.toml's [agent] and RECIPE.md follow thurbox's recipe contract |
| `tests/version.sh <tag>` | mod.toml at a release tag names that tag; run by the Release workflow |
| `tests/e2e/move_session.sh` | A move of a worktree session with real Fleet and runtime-mux |
| `tests/e2e/move_in_place.sh` | A move that keeps the name: brief, children, undelivered messages, a copy between organizations, the rollback, folder trust |
| `tests/e2e/new_session.sh` | A session on an account added while Fleet runs |
| `tests/e2e/pane.sh` | The pane in a real thurbox |
| `tests/e2e/session_list.sh` | The account marker in the session list |

The e2e tests run under a throwaway HOME and refuse an interface outside it.

## Publishing

Publishing uses the `publish` skill and `.publish.yaml`. Squash merge only,
with a conventional PR title.
