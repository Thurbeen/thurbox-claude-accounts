import json
import os
import pathlib
import shutil
import stat
import subprocess
import tempfile
import tomllib
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
HELPER = os.path.join(HERE, "..", "bin", "claude-accounts")
FAKES = os.path.join(HERE, "fakes")
MOCK_EMAIL = "someone@example.invalid"


def rows(out, kind="account"):
    return [line.split("\t") for line in out.splitlines() if line.startswith(kind + "\t")]


class Sandbox(unittest.TestCase):
    def setUp(self):
        self.root = tempfile.mkdtemp(prefix="cacct-")
        self.home = os.path.join(self.root, "home")
        self.fleet_dir = os.path.join(self.root, "fleet")
        os.makedirs(os.path.join(self.home, ".claude", "skills"))
        os.makedirs(os.path.join(self.home, ".config", "fleet"))
        with open(os.path.join(self.home, ".claude", "settings.json"), "w") as f:
            f.write("{}")
        self.login("default", plan="max")
        self.env = {
            "HOME": self.home,
            "PATH": FAKES + os.pathsep + os.environ["PATH"],
            "FAKE_FLEET": self.fleet_dir,
            "CLAUDE_ACCOUNTS_POLL": "0.05",
        }
        self.usage = os.path.join(self.root, "usage.json")
        self.server = subprocess.Popen(
            [os.path.join(FAKES, "usage-server"), self.usage], stdout=subprocess.PIPE, text=True
        )
        port = self.server.stdout.readline().strip()
        self.env["CLAUDE_ACCOUNTS_USAGE_URL"] = f"http://127.0.0.1:{port}/usage"

    def tearDown(self):
        self.server.kill()
        self.server.wait()
        self.server.stdout.close()
        shutil.rmtree(self.root)

    def credentials(self, account, token, expires_in_s=3600):
        import time

        with open(os.path.join(self.dir_of(account), ".credentials.json"), "w") as f:
            json.dump(
                {"claudeAiOauth": {"accessToken": token, "expiresAt": int((time.time() + expires_in_s) * 1000)}},
                f,
            )

    def answer(self, token, five_used, week_used):
        answers = json.load(open(self.usage)) if os.path.exists(self.usage) else {}
        answers[token] = {
            "five_hour": {"utilization": five_used, "resets_at": "2026-12-06T20:30:00+00:00"},
            "seven_day": {"utilization": week_used, "resets_at": "2026-12-08T17:00:00+00:00"},
            "seven_day_opus": None,
        }
        with open(self.usage, "w") as f:
            json.dump(answers, f)

    def seen(self):
        path = self.usage + ".seen"
        return open(path).read().split("\n") if os.path.exists(path) else []

    def dir_of(self, account):
        return os.path.join(self.home, ".claude" if account == "default" else ".claude-" + account)

    def login(self, account, plan="pro"):
        os.makedirs(self.dir_of(account), exist_ok=True)
        with open(os.path.join(self.dir_of(account), "fake-auth.json"), "w") as f:
            json.dump(
                {
                    "loggedIn": True,
                    "email": MOCK_EMAIL,
                    "subscriptionType": plan,
                    "loginExpiresAt": "2027-01-01T00:00:00Z",
                },
                f,
            )

    def run_helper(self, *args, ok=True, extra=None):
        env = dict(self.env, **(extra or {}))
        done = subprocess.run(
            ["python3", HELPER, *args], env=env, capture_output=True, text=True, timeout=60
        )
        if ok:
            self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        else:
            self.assertNotEqual(done.returncode, 0, done.stdout)
        self.assertNotIn(MOCK_EMAIL, done.stdout + done.stderr)
        return done.stdout

    def profile(self, account):
        path = os.path.join(self.home, ".config", "fleet", "harnesses", f"claude-{account}.toml")
        with open(path, "rb") as f:
            return tomllib.load(f)


class ListAccounts(Sandbox):
    def test_default_account_shows_login_and_plan_without_email(self):
        [row] = rows(self.run_helper("list"))
        self.assertEqual(row[1:4], ["default", self.dir_of("default"), "claude"])
        self.assertEqual(row[5:8], ["yes", "2027-01-01T00:00:00Z", "max"])

    def test_quota_is_read_with_each_accounts_own_token(self):
        self.run_helper("add", "work")
        self.login("work")
        self.credentials("default", "tok-default")
        self.credentials("work", "tok-work")
        self.answer("tok-default", 34.0, 41)
        self.answer("tok-work", 82, 9.6)
        out = self.run_helper("list")
        accounts = {row[1]: row for row in rows(out)}
        self.assertEqual(accounts["default"][8:12], ["66", "59", "2026-12-06T20:30:00+00:00", "2026-12-08T17:00:00+00:00"])
        self.assertEqual(accounts["work"][8:10], ["18", "90"])
        self.assertIn("tok-default oauth-2025-04-20", self.seen())
        self.assertNotIn("tok-", out)

    def test_no_bar_without_a_usable_token(self):
        self.run_helper("add", "work")
        self.run_helper("add", "gone")
        self.credentials("default", "tok-expired", expires_in_s=-60)
        self.credentials("work", "tok-refused")
        out = self.run_helper("list")
        accounts = {row[1]: row for row in rows(out)}
        for name in ("default", "work", "gone"):
            self.assertEqual(accounts[name][8:10], ["?", "?"], name)
        self.assertFalse(any(line.startswith("tok-expired") for line in self.seen()), "an expired token was sent")
        self.assertNotIn("tok-", out)


class AddAccount(Sandbox):
    def test_add_makes_a_private_dir_shares_settings_and_writes_profiles(self):
        out = self.run_helper("add", "work")
        self.assertIn("ok\tadded\twork", out)
        work = self.dir_of("work")
        self.assertEqual(stat.S_IMODE(os.stat(work).st_mode), 0o700)
        self.assertEqual(os.readlink(os.path.join(work, "settings.json")), os.path.join(self.dir_of("default"), "settings.json"))
        self.assertTrue(os.path.islink(os.path.join(work, "skills")))
        self.assertFalse(os.path.exists(os.path.join(work, "CLAUDE.md")))
        profile = self.profile("work")
        self.assertEqual(profile["name"], "claude-work")
        self.assertEqual(profile["launch"]["env"]["CLAUDE_CONFIG_DIR"], work)
        self.assertEqual(profile["screen"]["rules"], "claude")
        self.assertEqual(profile["login"]["check"]["args"][:2], ["env", "CLAUDE_CONFIG_DIR=" + work])
        self.assertNotIn("CLAUDE_CONFIG_DIR", self.profile("default")["launch"]["env"])
        accounts = {row[1]: row for row in rows(self.run_helper("list"))}
        self.assertEqual(accounts["work"][3], "claude-work")
        self.assertEqual(accounts["work"][5], "no")

    def test_a_home_toml_cannot_hold_is_refused_before_any_profile_is_written(self):
        self.env["HOME"] = self.home = os.path.join(self.root, "h\x7fome")
        os.makedirs(os.path.join(self.home, ".claude"))
        self.run_helper("add", "work", ok=False)
        self.assertFalse(os.path.exists(os.path.join(self.home, ".config", "fleet", "harnesses", "claude-work.toml")))

    def test_profiles_keep_fleets_telemetry(self):
        self.run_helper("add", "work")
        self.assertEqual(self.profile("work")["telemetry"]["env"]["OTEL_SERVICE_NAME"], "claude")

    def test_add_refuses_bad_names_and_is_idempotent(self):
        for name in ["default", "Work", "a/b", "", "-x"]:
            self.run_helper("add", name, ok=False)
        self.run_helper("add", "work")
        self.login("work")
        self.run_helper("add", "work")
        self.assertTrue(os.path.exists(os.path.join(self.dir_of("work"), "fake-auth.json")))


class AccountConfig(Sandbox):
    def write_config(self, text):
        path = os.path.join(self.home, ".config", "thurbox-claude-accounts")
        os.makedirs(path, exist_ok=True)
        with open(os.path.join(path, "config.toml"), "w") as f:
            f.write(text)

    def listed(self):
        return {row[1]: row for row in rows(self.run_helper("list"))}

    def test_list_carries_the_alias_and_colour_from_the_config(self):
        self.run_helper("add", "work")
        self.write_config('[accounts.work]\nlabel = "wk"\ncolour = "accent"\n')
        accounts = self.listed()
        self.assertEqual(accounts["work"][12:14], ["wk", "accent"])
        self.assertEqual(accounts["default"][12:14], ["-", "-"])

    def test_list_has_both_columns_without_a_config(self):
        self.run_helper("add", "work")
        self.assertEqual(self.listed()["work"][12:14], ["-", "-"])

    def test_a_broken_or_odd_config_is_ignored(self):
        self.run_helper("add", "work")
        for text in ["[accounts\n", "accounts = 3\n", "[accounts]\nwork = 1\n", '[accounts.work]\nlabel = 5\ncolour = ["x"]\n']:
            self.write_config(text)
            self.assertEqual(self.listed()["work"][12:14], ["-", "-"], text)

    def test_a_blank_label_or_one_with_control_characters_is_cleaned(self):
        self.run_helper("add", "work")
        self.write_config('[accounts.work]\nlabel = "  "\ncolour = "\\u001bx"\n')
        self.assertEqual(self.listed()["work"][12], "-")
        self.assertEqual(self.listed()["work"][13], "x")

    def test_a_tab_or_newline_in_the_config_cannot_split_a_row(self):
        self.run_helper("add", "work")
        self.write_config('[accounts.work]\nlabel = "a\\tb\\nc"\n')
        self.assertEqual(self.listed()["work"][12], "a b c")


class PreferAndRemove(Sandbox):
    def test_prefer_marks_one_account_and_remove_keeps_the_dir(self):
        self.run_helper("add", "work")
        self.run_helper("prefer", "work")
        accounts = {row[1]: row for row in rows(self.run_helper("list"))}
        self.assertEqual((accounts["work"][4], accounts["default"][4]), ("1", "0"))
        self.run_helper("remove", "work")
        self.assertTrue(os.path.isdir(self.dir_of("work")))
        accounts = {row[1]: row for row in rows(self.run_helper("list"))}
        self.assertEqual(set(accounts), {"default"})
        self.assertEqual(accounts["default"][4], "1")

    def test_remove_refuses_while_a_session_runs_on_the_account(self):
        self.run_helper("add", "work")
        os.makedirs(os.path.join(self.fleet_dir, "tasks"), exist_ok=True)
        with open(os.path.join(self.fleet_dir, "tasks", "live.json"), "w") as f:
            json.dump({"metadata": {"name": "live"}, "spec": {"harness": "claude-work"}, "status": {}}, f)
        out = self.run_helper("remove", "work", ok=False)
        self.assertIn("live", out)
        self.assertTrue(os.path.exists(os.path.join(self.home, ".config", "fleet", "harnesses", "claude-work.toml")))

    def test_remove_refuses_a_profile_it_did_not_write(self):
        path = os.path.join(self.home, ".config", "fleet", "harnesses")
        os.makedirs(path)
        with open(os.path.join(path, "claude-mine.toml"), "w") as f:
            f.write('name = "claude-mine"\nprogram = "claude"\n')
        self.run_helper("remove", "mine", ok=False)
        self.assertTrue(os.path.exists(os.path.join(path, "claude-mine.toml")))


class Launcher(Sandbox):
    def launch(self, args, resume=None):
        self.run_helper("add", "work")
        launch = self.profile("work")["launch"]
        env = dict(self.env, **launch["env"])
        if resume:
            env["CLAUDE_ACCOUNTS_RESUME"] = resume
        done = subprocess.run(
            ["sh", *launch["args"], *args], env=env, capture_output=True, text=True, check=True
        )
        return json.loads(done.stdout)["argv"]

    def test_resume_is_added_once_and_only_when_fleet_gave_none(self):
        self.assertEqual(self.launch([], resume="c1")[-2:], ["--resume", "c1"])
        self.assertEqual(self.launch(["--resume", "c2"], resume="c1")[-2:], ["--resume", "c2"])
        self.assertNotIn("--resume", self.launch([]))
        self.assertIn("--settings", self.launch([]))


class MoveSandbox(Sandbox):
    def setUp(self):
        super().setUp()
        self.ws = os.path.join(self.root, "ws")
        os.makedirs(self.ws)
        self.slug = os.path.join(self.dir_of("default"), "projects", "-ws")
        os.makedirs(os.path.join(self.slug, "c1", "subagents"))
        with open(os.path.join(self.slug, "c1.jsonl"), "w") as f:
            f.write('{"type":"user"}\n')
        self.run_helper("add", "work")
        self.login("work")
        self.task("orig", harness="claude", conversation="c1", agent="idle")

    def task(self, name, harness, conversation, agent):
        os.makedirs(os.path.join(self.fleet_dir, "tasks"), exist_ok=True)
        with open(os.path.join(self.fleet_dir, "tasks", name + ".json"), "w") as f:
            json.dump(
                {
                    "metadata": {"name": name, "labels": {"thurbox.dev/name": "Fix login"}},
                    "spec": {"harness": harness, "host": "local", "workspace": ["git+file:///repo?branch=b#main"]},
                    "status": {
                        "workspace": {"dirs": [self.ws], "host": "local"},
                        "conversation": conversation,
                        "agentState": agent,
                        "sessionState": "Running",
                    },
                },
                f,
            )

    def load(self, name):
        path = os.path.join(self.fleet_dir, "tasks", name + ".json")
        return json.load(open(path)) if os.path.exists(path) else None

    def message(self, id_, kind="assistant", **more):
        return dict({"type": kind, "uuid": id_}, **more)

    def write_transcript(self, account, conversation, rows, slug="-ws"):
        folder = os.path.join(self.dir_of(account), "projects", slug)
        os.makedirs(folder, exist_ok=True)
        with open(os.path.join(folder, conversation + ".jsonl"), "w") as f:
            f.writelines(json.dumps(row) + "\n" for row in rows)


class Move(MoveSandbox):
    def test_move_copies_the_transcript_and_retires_the_original_only_once_confirmed(self):
        out = self.run_helper("move", "orig", "work", extra={"FAKE_FLEET_RESUMES": "1"})
        self.assertIn("ok\tmoved\torig\torig-work", out)
        self.assertTrue(os.path.exists(os.path.join(self.slug, "c1.jsonl")))
        copied = os.path.join(self.dir_of("work"), "projects", "-ws")
        self.assertTrue(os.path.exists(os.path.join(copied, "c1.jsonl")))
        self.assertTrue(os.path.isdir(os.path.join(copied, "c1", "subagents")))
        moved = self.load("orig-work")
        self.assertEqual(moved["spec"]["harness"], "claude-work")
        self.assertEqual(moved["spec"]["workspace"], ["file://" + self.ws])
        self.assertEqual(moved["spec"]["resumeConversation"], "c1")
        self.assertNotIn("env", moved["spec"])
        self.assertEqual(moved["metadata"]["labels"]["thurbox.dev/name"], "Fix login")
        self.assertEqual(moved["metadata"]["labels"]["claude-accounts.thurbox.dev/moved-from"], "orig")
        orig = self.load("orig")
        self.assertEqual(orig["status"]["sessionState"], "Paused")
        self.assertEqual(orig["metadata"]["labels"]["claude-accounts.thurbox.dev/moved-to"], "orig-work")
        self.assertEqual(orig["metadata"]["labels"]["thurbox.dev/name"], "Fix login (moved)")
        calls = open(os.path.join(self.fleet_dir, "calls.log")).read()
        self.assertLess(calls.index("apply"), calls.index("pause orig"))
        self.assertNotIn("delete", calls)

    def test_a_move_that_writes_claude_default_goes_on_without_a_restart(self):
        os.remove(os.path.join(self.home, ".config", "fleet", "harnesses", "claude-default.toml"))
        self.assertIn("ok\tmoved\torig\torig-work", self.run_helper("move", "orig", "work", extra={"FAKE_FLEET_RESUMES": "1"}))
        self.assertEqual(self.profile("default")["name"], "claude-default")

    def test_unconfirmed_move_removes_only_the_new_task(self):
        out = self.run_helper("move", "orig", "work", ok=False, extra={"CLAUDE_ACCOUNTS_MOVE_TIMEOUT": "0.3"})
        self.assertIn("error\t", out)
        self.assertIsNone(self.load("orig-work"))
        self.assertEqual(self.load("orig")["status"]["sessionState"], "Running")
        self.assertTrue(os.path.exists(os.path.join(self.slug, "c1.jsonl")))
        self.assertTrue(os.path.isdir(self.ws))

    def test_move_refuses_a_busy_same_account_or_conversationless_session(self):
        self.task("busy", harness="claude", conversation="c1", agent="working")
        self.run_helper("move", "busy", "work", ok=False)
        self.run_helper("move", "orig", "default", ok=False)
        self.task("fresh", harness="claude", conversation=None, agent="idle")
        self.run_helper("move", "fresh", "work", ok=False)
        self.run_helper("move", "orig", "nobody", ok=False)
        self.assertEqual(sorted(os.listdir(os.path.join(self.fleet_dir, "tasks"))), ["busy.json", "fresh.json", "orig.json"])

    def test_the_moved_task_keeps_the_original_spec_and_encodes_its_dirs(self):
        odd = os.path.join(self.root, "ws #1%")
        os.makedirs(odd)
        orig = self.load("orig")
        orig["spec"].update(model="opus", env={"A": "1"}, keepAlive=True, pauseAfterMs=5, brief=None)
        orig["status"]["workspace"]["dirs"] = [odd]
        json.dump(orig, open(os.path.join(self.fleet_dir, "tasks", "orig.json"), "w"))
        os.makedirs(os.path.join(self.dir_of("default"), "projects", "-odd"))
        shutil.move(os.path.join(self.slug, "c1.jsonl"), os.path.join(self.dir_of("default"), "projects", "-odd", "c1.jsonl"))
        self.run_helper("move", "orig", "work", extra={"FAKE_FLEET_RESUMES": "1"})
        spec = self.load("orig-work")["spec"]
        self.assertEqual(spec["model"], "opus")
        self.assertEqual(spec["env"], {"A": "1"})
        self.assertEqual(spec["resumeConversation"], "c1")
        self.assertEqual((spec["keepAlive"], spec["pauseAfterMs"]), (True, 5))
        self.assertEqual(spec["workspace"], [pathlib.Path(odd).as_uri()])
        self.assertNotIn("brief", spec)

    def test_a_rerun_finishes_a_confirmed_move_without_copying_again(self):
        self.run_helper("move", "orig", "work", extra={"FAKE_FLEET_RESUMES": "1", "FAKE_FLEET_PAUSE_FAILS": "1"}, ok=False)
        with open(os.path.join(self.dir_of("work"), "projects", "-ws", "c1.jsonl"), "a") as f:
            f.write('{"type":"user","moved":true}\n')
        out = self.run_helper("move", "orig", "work", extra={"FAKE_FLEET_RESUMES": "1"})
        self.assertIn("ok\tmoved", out)
        self.assertEqual(self.load("orig")["status"]["sessionState"], "Paused")

    def test_a_failed_pause_is_an_error_naming_the_live_original(self):
        out = self.run_helper("move", "orig", "work", ok=False, extra={"FAKE_FLEET_RESUMES": "1", "FAKE_FLEET_PAUSE_FAILS": "1"})
        self.assertIn("still running", out)

    def test_a_timeout_never_deletes_a_task_this_run_did_not_create(self):
        self.task("orig-work", harness="claude-work", conversation=None, agent=None)
        moved = self.load("orig-work")
        moved["metadata"]["labels"]["claude-accounts.thurbox.dev/moved-from"] = "orig"
        json.dump(moved, open(os.path.join(self.fleet_dir, "tasks", "orig-work.json"), "w"))
        self.run_helper("move", "orig", "work", ok=False, extra={"CLAUDE_ACCOUNTS_MOVE_TIMEOUT": "0.3"})
        self.assertIsNotNone(self.load("orig-work"))

    def test_the_original_writing_during_the_move_stops_it_before_the_original_is_retired(self):
        out = self.run_helper(
            "move", "orig", "work", ok=False,
            extra={"FAKE_FLEET_RESUMES": "1", "FAKE_FLEET_TOUCH": os.path.join(self.slug, "c1.jsonl")},
        )
        self.assertIn("changed during the move", out)
        orig = self.load("orig")
        self.assertEqual(orig["status"]["sessionState"], "Running")
        self.assertNotIn("claude-accounts.thurbox.dev/moved-to", orig["metadata"]["labels"])

    def test_a_paused_session_can_move(self):
        orig = self.load("orig")
        orig["status"].update(agentState=None, sessionState="Paused")
        json.dump(orig, open(os.path.join(self.fleet_dir, "tasks", "orig.json"), "w"))
        self.run_helper("move", "orig", "work", extra={"FAKE_FLEET_RESUMES": "1"})

    def test_a_copy_that_holds_the_last_message_of_the_original_confirms_the_move(self):
        self.write_transcript("default", "c1", [self.message("m1", "user"), self.message("m2")])
        self.write_transcript("work", "c2", [self.message("m2", forkedFrom={"sessionId": "c1", "messageUuid": "m2"})])
        out = self.run_helper("move", "orig", "work", extra={"FAKE_FLEET_RESUMES": "1", "FAKE_FLEET_CONVERSATION": "c2"})
        self.assertIn("ok\tmoved\torig\torig-work", out)

    def test_another_conversation_never_confirms_a_move(self):
        self.write_transcript("default", "c1", [self.message("m1", "user"), self.message("m2")])
        for rows in (
            [],
            [self.message("n1", "user"), self.message("n2")],
            [self.message("m1", "user", forkedFrom={"sessionId": "c1", "messageUuid": "m1"})],
        ):
            self.write_transcript("work", "c2", rows)
            self.run_helper(
                "move", "orig", "work", ok=False,
                extra={"FAKE_FLEET_RESUMES": "1", "FAKE_FLEET_CONVERSATION": "c2", "CLAUDE_ACCOUNTS_MOVE_TIMEOUT": "0.3"},
            )
            self.assertIsNone(self.load("orig-work"))
            self.assertEqual(self.load("orig")["status"]["sessionState"], "Running")

    def test_a_logged_out_target_is_refused_before_anything_is_copied(self):
        self.run_helper("add", "out")
        self.assertIn("not logged in", self.run_helper("move", "orig", "out", ok=False))
        self.assertFalse(os.path.exists(os.path.join(self.dir_of("out"), "projects")))

    def test_a_different_transcript_at_the_target_is_kept_beside_the_new_copy(self):
        self.write_transcript("default", "c1", [self.message("m1"), self.message("m2")])
        self.write_transcript("work", "c1", [self.message("other")])
        out = self.run_helper("move", "orig", "work", extra={"FAKE_FLEET_RESUMES": "1"})
        folder = pathlib.Path(self.dir_of("work"), "projects", "-ws")
        self.assertEqual((folder / "c1.jsonl").read_bytes(), pathlib.Path(self.slug, "c1.jsonl").read_bytes())
        [kept] = folder.glob("c1.jsonl.replaced-*")
        self.assertIn("other", kept.read_text())
        self.assertIn(str(kept), out)


class MoveInPlace(MoveSandbox):
    def setUp(self):
        super().setUp()
        self.lead = self.load("orig")
        self.lead["metadata"].update(name="lead", uid="u-old")
        self.lead["spec"].update(
            workspace=["file://" + self.ws],
            brief="Lead it.",
            dispatch=True,
            env={"A": "1", "CLAUDE_ACCOUNTS_RESUME": "c0"},
            amendments=[{"text": "and this", "reason": "late", "outputs": {"url": {"type": "string", "required": True}}}],
        )
        self.lead["status"].update(
            conversationReported=True,
            inbox=[{"key": "k", "from": "gateway/child/kid", "text": "Which port?"}, {"amends": 2, "text": "and this"}],
            declared=[{"kind": "ChangeRequest", "url": "https://example.invalid/1"}, {"kind": "Question", "id": "q9"}],
        )
        self.save(self.lead)

    def save(self, task):
        with open(os.path.join(self.fleet_dir, "tasks", task["metadata"]["name"] + ".json"), "w") as f:
            json.dump(task, f)

    def child(self, name, **labels):
        self.save({
            "metadata": {"name": name, "uid": "u-" + name, "labels": {
                "gateway.fleet.dev/parent": "lead", "gateway.fleet.dev/parent-uid": "u-old", **labels}},
            "spec": {"harness": "claude"}, "status": {},
        })

    def names(self):
        return sorted(f[:-5] for f in os.listdir(os.path.join(self.fleet_dir, "tasks")))

    def move_lead(self, account="work", ok=True, **extra):
        return self.run_helper("move", "lead", account, ok=ok, extra={"FAKE_FLEET_RESUMES": "1", **extra})

    def sent(self):
        return [entry["text"] for entry in self.load("lead")["status"].get("inbox", [])]

    def unfinished(self):
        return rows(self.run_helper("list"), "unfinished")

    def test_the_session_keeps_its_name_and_everything_a_task_can_carry(self):
        self.child("kid")
        out = self.move_lead()
        self.assertIn("ok\tmoved\tlead\tlead\twork", out)
        lead = self.load("lead")
        self.assertEqual(self.names(), ["kid", "lead", "orig"])
        spec = lead["spec"]
        self.assertEqual((spec["harness"], spec["brief"], spec["resumeConversation"]), ("claude-work", "Lead it.", "c1"))
        self.assertEqual(spec["env"], {"A": "1"})
        self.assertEqual(spec["amendments"], [{"text": "and this", "args": ["--reason=late", "--output=url=string!"]}])
        self.assertEqual(spec["subscriptions"], [{"board": "fleet", "filter": {"type": "fleet.task.*", "subject": "kid"}, "after": 41}])
        carried, told = self.sent()
        self.assertIn("gateway/child/kid", carried)
        self.assertIn("Which port?", carried)
        for part in ("your brief again", "kid", "https://example.invalid/1", "q9"):
            self.assertIn(part, told)
        self.assertEqual(self.unfinished(), [])

    def test_children_past_the_subscription_limit_are_named(self):
        for n in range(18):
            self.child(f"kid{n:02}")
        out = self.move_lead()
        self.assertEqual(len(self.load("lead")["spec"]["subscriptions"]), 16)
        self.assertIn("gets no notice of kid16, kid17", out)
        self.assertIn("kid16, kid17", self.sent()[-1])

    def test_a_child_that_moves_names_the_uid_its_parent_has_now(self):
        self.child("kid")
        kid = self.load("kid")
        kid["spec"]["workspace"] = ["file://" + self.ws]
        kid["status"] = dict(self.lead["status"], inbox=[], declared=[])
        self.save(kid)
        self.move_lead()
        self.run_helper("move", "kid", "work", extra={"FAKE_FLEET_RESUMES": "1"})
        self.assertEqual(self.load("kid")["metadata"]["labels"]["gateway.fleet.dev/parent-uid"], self.load("lead")["metadata"]["uid"])

    def test_a_failure_after_the_delete_brings_the_task_back_on_its_account(self):
        for failure in ({"FAKE_FLEET_REFUSES": "claude-work"}, {"FAKE_FLEET_RESUMES": "0", "CLAUDE_ACCOUNTS_MOVE_TIMEOUT": "0.3"}):
            self.save(self.lead)
            out = self.move_lead(ok=False, **failure)
            self.assertIn("back on default", out)
            lead = self.load("lead")
            self.assertEqual((lead["spec"]["harness"], lead["spec"]["brief"], lead["spec"]["resumeConversation"]), ("claude", "Lead it.", "c1"))
            self.assertIn("Which port?", self.sent()[0])
            self.assertEqual(self.unfinished(), [])

    def test_a_move_killed_after_the_delete_is_shown_and_finished_by_the_next_one(self):
        self.move_lead(ok=False, FAKE_FLEET_KILLS_MOVER_AFTER_DELETE="lead")
        self.assertIsNone(self.load("lead"))
        self.assertEqual(self.unfinished(), [["unfinished", "lead", "default", "work", "deleting"]])
        self.assertIn("\tfinish", self.run_helper("check", "lead", "work"))
        self.assertIn("ok\tmoved\tlead\tlead\twork", self.move_lead())
        self.assertEqual(self.load("lead")["spec"]["brief"], "Lead it.")
        self.assertEqual(self.unfinished(), [])

    def test_a_move_killed_after_the_delete_can_be_undone(self):
        self.move_lead(ok=False, FAKE_FLEET_KILLS_MOVER_AFTER_DELETE="lead")
        self.assertIn("\tundo", self.run_helper("check", "lead", "default"))
        self.move_lead("default")
        self.assertEqual(self.load("lead")["spec"]["harness"], "claude")

    def test_a_task_that_cannot_be_restored_stays_saved_and_is_restored_by_the_next_move(self):
        out = self.move_lead(ok=False, FAKE_FLEET_REFUSES="claude-work claude")
        self.assertIn("is not running", out)
        self.assertEqual([row[4] for row in self.unfinished()], ["restoring"])
        saved = os.path.join(self.home, ".local", "state", "thurbox-claude-accounts", "moves", "lead.json")
        self.assertEqual(stat.S_IMODE(os.stat(saved).st_mode), 0o600)
        self.move_lead(ok=False)
        self.assertEqual(self.load("lead")["spec"]["harness"], "claude")
        self.assertEqual(self.unfinished(), [])

    def test_a_session_that_waits_for_an_answer_is_kept_and_leaves_the_list_once_it_reports(self):
        out = self.move_lead(FAKE_FLEET_RESUMES="0", FAKE_FLEET_ASKS="1")
        self.assertIn("waits on work", out)
        self.assertEqual([row[4] for row in self.unfinished()], ["waiting"])
        self.assertEqual(rows(self.run_helper("list", extra={"FAKE_FLEET_RESUMES": "1"}), "unfinished"), [])
        self.assertEqual(self.load("lead")["spec"]["harness"], "claude-work")

    WAITS = {"FAKE_FLEET_RESUMES": "0", "FAKE_FLEET_ASKS": "1"}

    def late_message(self):
        lead = self.load("lead")
        lead["status"].setdefault("inbox", []).append({"key": "x", "from": "cli/x", "text": "LATE"})
        self.save(lead)

    def test_moving_back_once_the_session_answered_takes_its_new_work_along(self):
        self.move_lead(**self.WAITS)
        with open(os.path.join(self.dir_of("work"), "projects", "-ws", "c1.jsonl"), "a") as f:
            f.write(json.dumps(self.message("done-on-work")) + "\n")
        self.assertIn("\tsame", self.run_helper("check", "lead", "default", extra={"FAKE_FLEET_RESUMES": "1"}))
        self.move_lead("default")
        self.assertIn("done-on-work", open(os.path.join(self.slug, "c1.jsonl")).read())

    def test_undoing_a_waiting_move_keeps_late_messages_and_amendments_once(self):
        self.move_lead(**self.WAITS)
        self.late_message()
        lead = self.load("lead")
        lead["spec"]["amendments"].append({"text": "late amendment"})
        self.save(lead)
        self.move_lead("default", **self.WAITS)
        texts = self.sent()
        self.assertEqual(sum("LATE" in t for t in texts), 1)
        self.assertEqual(sum("Which port?" in t for t in texts), 1)
        self.assertEqual([a["text"] for a in self.load("lead")["spec"]["amendments"]], ["and this", "late amendment"])

    def test_undoing_a_move_that_deleted_nothing_leaves_the_task_alone(self):
        self.move_lead(ok=False, FAKE_FLEET_KILLS_MOVER_BEFORE_DELETE="lead")
        self.late_message()
        self.move_lead("default", ok=False)
        lead = self.load("lead")
        self.assertEqual(lead["metadata"]["uid"], "u-old")
        self.assertIn("LATE", self.sent())
        self.assertEqual(self.unfinished(), [])

    def test_a_message_that_arrives_with_the_delete_is_carried_over(self):
        self.move_lead(FAKE_FLEET_LATE_MESSAGE="just in time")
        self.assertTrue(any("just in time" in text for text in self.sent()))

    def test_finishing_never_deletes_the_moved_task_a_killed_move_made(self):
        self.move_lead(**self.WAITS)
        uid = self.load("lead")["metadata"]["uid"]
        saved = os.path.join(self.home, ".local", "state", "thurbox-claude-accounts", "moves", "lead.json")
        journal = json.load(open(saved))
        journal["phase"] = "released"
        json.dump(journal, open(saved, "w"))
        self.move_lead(FAKE_FLEET_RESUMES="0", FAKE_FLEET_ASKS="1")
        self.assertEqual(self.load("lead")["metadata"]["uid"], uid)
        self.assertEqual(sum("Which port?" in text for text in self.sent()), 1)

    def test_an_account_of_an_unfinished_move_cannot_be_removed(self):
        self.move_lead(ok=False, FAKE_FLEET_KILLS_MOVER_AFTER_DELETE="lead")
        self.assertIn("lead", self.run_helper("remove", "work", ok=False))

    def test_a_session_of_another_fleet_is_refused(self):
        self.lead["status"]["session"] = {"key": "task/lead/u-old/spawn"}
        self.save(self.lead)
        self.assertIn("another Fleet", self.run_helper("check", "lead", "work", "task/lead/u-else/spawn", ok=False))
        self.assertIn("another Fleet", self.move_lead_with_key("task/lead/u-else/spawn"))
        self.assertIn("\tsame", self.run_helper("check", "lead", "work", "task/lead/u-old/spawn"))

    def move_lead_with_key(self, key):
        return self.run_helper("move", "lead", "work", key, ok=False)

    def test_one_unreadable_answer_does_not_roll_a_move_back(self):
        out = self.move_lead(FAKE_FLEET_HICCUP=os.path.join(self.root, "hiccup"))
        self.assertIn("ok\tmoved\tlead\tlead\twork", out)

    def work_on(self, account, conversation="c1", row="done-there"):
        with open(os.path.join(self.dir_of(account), "projects", "-ws", conversation + ".jsonl"), "a") as f:
            f.write(json.dumps(self.message(row)) + "\n")

    def killed_while_filling(self):
        self.lead["status"]["inbox"] = [{"key": k, "from": "cli/x", "text": k} for k in ("one", "two")]
        self.save(self.lead)
        self.move_lead(ok=False, FAKE_FLEET_KILLS_MOVER_AFTER_SEND="lead")

    def test_moving_back_after_a_kill_while_filling_takes_the_work_and_every_message_along_once(self):
        self.killed_while_filling()
        self.work_on("work")
        self.move_lead("default")
        self.assertIn("done-there", open(os.path.join(self.slug, "c1.jsonl")).read())
        texts = "\n".join(self.sent())
        self.assertEqual([texts.count("moved]\n" + k) for k in ("one", "two")], [1, 1])

    def test_finishing_after_a_kill_while_filling_sends_nothing_twice_even_once_delivered(self):
        self.killed_while_filling()
        lead = self.load("lead")
        delivered, lead["status"]["inbox"] = lead["status"]["inbox"], []
        self.save(lead)
        self.move_lead()
        again = [text for text in self.sent() if text in [entry["text"] for entry in delivered]]
        self.assertLessEqual(len(again), 1)
        self.assertTrue(any("two" in text for text in self.sent()))

    def test_an_undo_killed_after_its_delete_still_keeps_what_arrived(self):
        self.move_lead(**self.WAITS)
        self.late_message()
        self.move_lead("default", ok=False, FAKE_FLEET_KILLS_MOVER_AFTER_DELETE="lead", **self.WAITS)
        self.assertIsNone(self.load("lead"))
        self.work_on("work")
        self.move_lead("default", **self.WAITS)
        self.assertEqual(sum("LATE" in text for text in self.sent()), 1)
        self.assertIn("done-there", open(os.path.join(self.slug, "c1.jsonl")).read())

    def test_finishing_leaves_a_session_alone_that_now_has_another_conversation(self):
        self.move_lead(**self.WAITS)
        uid = self.load("lead")["metadata"]["uid"]
        self.write_transcript("work", "c9", [self.message("n1", "user"), self.message("n2")])
        elsewhere = {"FAKE_FLEET_CONVERSATION": "c9", "CLAUDE_ACCOUNTS_MOVE_TIMEOUT": "0.3"}
        self.assertIn("another conversation", self.move_lead(ok=False, **elsewhere))
        self.assertEqual(self.load("lead")["metadata"]["uid"], uid)
        self.assertIn("c9", self.run_helper("check", "lead", "default", extra={"FAKE_FLEET_RESUMES": "1", **elsewhere}))
        self.work_on("work")
        self.assertEqual(rows(self.run_helper("list", extra={"FAKE_FLEET_RESUMES": "1", **elsewhere}), "unfinished"), [])

    def test_finishing_after_a_kill_while_filling_leaves_another_conversation_alone(self):
        self.killed_while_filling()
        uid = self.load("lead")["metadata"]["uid"]
        self.write_transcript("work", "c9", [self.message("n1", "user"), self.message("n2")])
        elsewhere = {"FAKE_FLEET_CONVERSATION": "c9", "CLAUDE_ACCOUNTS_MOVE_TIMEOUT": "0.3"}
        self.assertIn("another conversation", self.move_lead(ok=False, **elsewhere))
        self.assertEqual(self.load("lead")["metadata"]["uid"], uid)

    def test_a_new_task_under_the_name_is_left_alone_and_the_way_out_is_named(self):
        self.move_lead(**self.WAITS)
        other = self.load("lead")
        other["metadata"].update(uid="u-other", labels={})
        self.save(other)
        [before] = self.unfinished()
        for account in ("work", "default"):
            out = self.move_lead(account, ok=False)
            self.assertIn("another Task took the name lead", out)
            self.assertIn(os.path.join("moves", "lead.json"), out)
        self.assertEqual(self.unfinished(), [before])
        self.assertEqual(self.load("lead")["metadata"]["uid"], "u-other")

    def test_a_delete_that_fleet_did_but_called_failed_keeps_the_saved_task(self):
        self.move_lead(ok=False, FAKE_FLEET_DELETE_ANSWERS_WRONG="lead")
        self.assertEqual(len(self.unfinished()), 1)
        self.move_lead()
        self.assertEqual(self.load("lead")["spec"]["brief"], "Lead it.")

    def test_two_equal_messages_both_arrive(self):
        self.lead["status"]["inbox"] = [{"key": k, "from": "cli/x", "text": "continue"} for k in "ab"]
        self.save(self.lead)
        self.move_lead()
        self.assertEqual(sum("continue" in text for text in self.sent()), 2)

    def test_trust_is_reported_before_the_move_and_never_written(self):
        self.assertIn("may not trust", self.run_helper("check", "lead", "work"))
        state = os.path.join(self.dir_of("work"), ".claude.json")
        with open(state, "w") as f:
            json.dump({"oauthAccount": {"emailAddress": MOCK_EMAIL}, "projects": {self.ws: {"hasTrustDialogAccepted": True}}}, f)
        before = open(state).read()
        self.assertNotIn("may not trust", self.run_helper("check", "lead", "work"))
        self.move_lead()
        self.assertEqual(open(state).read(), before)

    def test_the_newer_memory_wins_the_index_is_merged_and_what_it_replaces_is_kept(self):
        slug = "".join(c if c.isalnum() else "-" for c in self.ws)
        ours, theirs = (os.path.join(self.dir_of(a), "projects", slug, "memory") for a in ("default", "work"))
        def put(folder, name, text, at):
            os.makedirs(folder, exist_ok=True)
            with open(os.path.join(folder, name), "w") as f:
                f.write(text)
            os.utime(os.path.join(folder, name), (at, at))
        put(ours, "new.md", "new", 10)
        put(ours, "a.md", "source newer", 20)
        put(theirs, "a.md", "target older", 10)
        put(ours, "b.md", "source older", 10)
        put(theirs, "b.md", "target newer", 20)
        put(ours, "MEMORY.md", "- a\n- new\n", 20)
        put(theirs, "MEMORY.md", "- a\n- b\n", 10)
        out = self.move_lead()
        read = lambda name: open(os.path.join(theirs, name)).read()
        self.assertEqual([read(n) for n in ("new.md", "a.md", "b.md")], ["new", "source newer", "target newer"])
        self.assertEqual(read("MEMORY.md"), "- a\n- new\n- b\n")
        self.assertEqual(open(os.path.join(ours, "b.md")).read(), "source older")
        [backup] = pathlib.Path(self.home, ".local/state/thurbox-claude-accounts/memory-backup").iterdir()
        self.assertEqual((backup / slug / "a.md").read_text(), "target older")
        self.assertIn(str(backup), out)

    def test_a_worktree_or_an_owned_task_moves_beside_and_not_in_place(self):
        self.assertIn("\tsame", self.run_helper("check", "lead", "work"))
        for change in ({"spec": {"workspace": ["git+file:///repo?branch=b#main"]}}, {"metadata": {"ownerReferences": [{"name": "w"}]}}):
            task = json.loads(json.dumps(self.lead))
            for part, fields in change.items():
                task[part].update(fields)
            self.save(task)
            self.assertIn("lead-work\twork\tnew", self.run_helper("check", "lead", "work"))


class FleetLoadsNewProfiles(Sandbox):
    def calls(self):
        path = os.path.join(self.env["FAKE_FLEET"], "calls.log")
        if not os.path.exists(path):
            return ""
        with open(path) as f:
            return f.read()

    def test_add_and_sync_answer_without_a_restart_and_never_ask_fleet_about_its_service(self):
        self.assertEqual(self.run_helper("add", "work").strip(), "ok\tadded\twork")
        with open(os.path.join(self.home, ".config", "fleet", "harnesses", "claude-work.toml"), "a") as f:
            f.write("\n")
        self.assertEqual(self.run_helper("sync").strip(), "ok\tsynced")
        self.assertNotIn("service", self.calls())


if __name__ == "__main__":
    unittest.main()
