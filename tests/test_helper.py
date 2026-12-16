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


class Move(Sandbox):
    def setUp(self):
        super().setUp()
        self.ws = os.path.join(self.root, "ws")
        os.makedirs(self.ws)
        self.slug = os.path.join(self.dir_of("default"), "projects", "-ws")
        os.makedirs(os.path.join(self.slug, "c1", "subagents"))
        with open(os.path.join(self.slug, "c1.jsonl"), "w") as f:
            f.write('{"type":"user"}\n')
        self.run_helper("add", "work")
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
        self.assertEqual(moved["spec"]["env"], {"CLAUDE_ACCOUNTS_RESUME": "c1"})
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
        self.assertEqual(spec["env"], {"A": "1", "CLAUDE_ACCOUNTS_RESUME": "c1"})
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
