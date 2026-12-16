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
- The helper writes only profiles it marks, account directories it creates,
  copies of transcripts, and its own state under
  `$XDG_STATE_HOME/thurbox-claude-accounts/`. It deletes only a Task it
  created in a move that was not confirmed, and a marked profile on `remove`.
- A move never deletes or pauses the original before the moved session is
  confirmed on the same conversation.
- Tests and captures use mock accounts and a fake `claude`; never a real login.

## Tests

| Command | Proves |
| --- | --- |
| `selene . && stylua --check .` | The Lua is sound and stays in the sandbox |
| `tests/run.sh` | No captures committed; the model under Lua 5.4; the helper against fakes |
| `tests/recipe.sh` | mod.toml's [agent] and RECIPE.md follow thurbox's recipe contract |
| `tests/version.sh <tag>` | mod.toml at a release tag names that tag; run by the Release workflow |
| `tests/e2e/move_session.sh` | A move with real Fleet and runtime-mux |
| `tests/e2e/new_session.sh` | A session on an account added while Fleet runs |
| `tests/e2e/pane.sh` | The pane in a real thurbox |
| `tests/e2e/session_list.sh` | The account marker in the session list |

The e2e tests run under a throwaway HOME and refuse an interface outside it.

## Publishing

Publishing uses the `publish` skill and `.publish.yaml`. Squash merge only,
with a conventional PR title.
