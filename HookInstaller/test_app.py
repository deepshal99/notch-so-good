#!/usr/bin/env python3
"""The app and its hooks together: real hook.py, real server, real windows.

Runs the debug build in its state check mode (see Debug/StateCheck.swift): on a
private socket, in a throwaway home, with see-through windows. An installed copy
keeps running and never notices.

    usage: python3 HookInstaller/test_app.py [--app PATH] [TestName ...]
"""

import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
HOOK = os.path.join(HERE, "hook.py")
APP = os.path.join(HERE, "..", ".build", "out", "Products", "Debug", "NotchSoGood")
if not os.path.exists(APP):
    APP = os.path.join(HERE, "..", ".build", "debug", "NotchSoGood")
if "--app" in sys.argv:
    at = sys.argv.index("--app")
    APP = sys.argv[at + 1]
    del sys.argv[at:at + 2]


class App:
    """One run of the app, asked and answered a line at a time."""

    def __init__(self, *flags):
        self.home = os.path.realpath(tempfile.mkdtemp(prefix="nsg-app-"))
        self.socket = os.path.join("/tmp", "nsg-test-%d-%d.sock" % (os.getpid(), id(self) % 10000))
        self.env = {k: v for k, v in os.environ.items() if not k.startswith("CLAUDE") and k != "ANTHROPIC_MODEL"}
        self.env.update(NOTCHSOGOOD_SOCKET=self.socket)
        self.process = subprocess.Popen([APP, "--statecheck", *flags], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                        stderr=subprocess.DEVNULL, text=True, env=dict(self.env, CFFIXED_USER_HOME=self.home))
        self.lock = threading.Lock()
        self.until(lambda s: s["listening"], "the app to listen", 15)

    def ask(self, do, **more):
        with self.lock:
            self.process.stdin.write(json.dumps(dict(more, do=do)) + "\n")
            self.process.stdin.flush()
            while True:
                line = self.process.stdout.readline()
                if not line:
                    raise AssertionError("the app quit")
                if line.startswith("{"):
                    return json.loads(line)

    def state(self):
        return self.ask("state")

    def until(self, check, what, timeout=4.0):
        """Wait for it to be so: a slow Mac is only slower."""
        end = time.time() + timeout
        while True:
            state = self.state()
            if check(state):
                return state
            if time.time() > end:
                raise AssertionError("never saw %s. Last: %s" % (what, json.dumps(state, indent=1)))
            time.sleep(0.05)

    def close(self):
        self.process.kill()
        self.process.wait()
        self.process.stdin.close()
        self.process.stdout.close()
        shutil.rmtree(self.home, ignore_errors=True)
        if os.path.exists(self.socket):
            os.unlink(self.socket)


class Case(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.app = App()
        cls.app.ask("set", quietWhenWatching=False)

    @classmethod
    def tearDownClass(cls):
        cls.app.close()

    def setUp(self):
        self.running = []

    def tearDown(self):
        for process in self.running:
            process.kill()
            process.wait()
            process.stdout.close()
        for session in [s["id"] for s in self.app.state()["sessions"]]:
            self.hook("SessionEnd", session)
        self.app.ask("dismiss")
        self.app.until(lambda s: not s["sessions"] and "card" not in s, "everything put away")

    # What Claude Code (or another agent) would run.
    def start(self, event, session, agent=None, **payload):
        args = [sys.executable, "-B", HOOK, event] + (["--agent", agent] if agent else [])
        env = dict(self.app.env, CLAUDE_CODE_EXECPATH="/x/claude/versions/2.1.354", CLAUDE_CODE_ENTRYPOINT="cli", CLAUDE_PID=str(os.getpid()))
        process = subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE if event == "Reply" else subprocess.DEVNULL,
                                   text=True, env=env)
        process.stdin.write(json.dumps(dict({"session_id": session, "cwd": "/tmp/" + session, "permission_mode": "default",
                                             "hook_event_name": event}, **payload)))
        process.stdin.close()
        process.stdin = None
        return process

    def hook(self, event, session, agent=None, **payload):
        process = self.start(event, session, agent, **payload)
        out = process.communicate(timeout=10)[0]
        return json.loads(out) if out.strip() else None

    def ask_for(self, session, command=None, tool="Bash", tool_input=None, agent=None, event="PermissionRequest", **payload):
        """The agent asks, and waits."""
        process = self.start(event, session, agent, tool_name=tool, tool_input=tool_input or {"command": command}, **payload)
        self.running.append(process)
        return process

    def send(self, event):
        """Straight to the app, for what the hook wouldn't say."""
        import socket
        client = socket.socket(socket.AF_UNIX)
        client.connect(self.app.socket)
        client.sendall(json.dumps(event).encode())
        client.close()

    @staticmethod
    def tool_key(command):
        sys.path.insert(0, HERE)
        import hook
        return hook.tool_key("Bash", {"command": command})

    def answer(self, process, timeout=6):
        out = process.communicate(timeout=timeout)[0]
        self.running.remove(process)
        return json.loads(out)["hookSpecificOutput"] if out.strip() else None

    def card(self, check=lambda c: True, what="a card", timeout=4.0):
        card = self.app.until(lambda s: "card" in s and check(s["card"]), what, timeout)["card"]
        time.sleep(0.55)            # a card takes no answer in its first half second
        return card

    def status(self, session, wanted, **more):
        def right(state):
            for s in state["sessions"]:
                if s["id"] == session:
                    return s["status"] == wanted and all(s[k] == v for k, v in more.items())
            return False
        return self.app.until(right, "%s %s %s" % (session, wanted, more))


class Approvals(Case):
    def test_allow_and_the_receipt(self):
        asked = self.ask_for("a1", "npm test")
        card = self.card()
        self.assertEqual(card["title"], "Claude wants to run")
        self.assertEqual(card["detail"], "npm test")
        self.status("a1", "needsPermission", waiting=True)
        self.app.ask("allow")
        self.assertEqual(self.answer(asked)["decision"]["behavior"], "allow")
        self.app.until(lambda s: s["receipt"] == "Allowed npm test" and s["gesture"] == "nod", "the receipt, and a nod")
        self.status("a1", "running", waiting=False)
        self.app.until(lambda s: s["receipt"] == "", "the receipt to go", 7)

    def test_deny_with_a_note_reaches_the_agent(self):
        asked = self.ask_for("a2", "npm publish")
        self.card()
        self.app.ask("respond", **{"with": "note", "text": "Use the staging registry"})
        decision = self.answer(asked)["decision"]
        self.assertEqual(decision["behavior"], "deny")
        self.assertIn("Use the staging registry", decision["message"])
        self.app.until(lambda s: s["gesture"] == "shake", "a shake of the head")

    def test_hard_to_undo_asks_twice(self):
        asked = self.ask_for("a3", "git push --force origin main", permission_suggestions=[
            {"type": "addRules", "rules": [{"toolName": "Bash", "ruleContent": "git push:*"}], "behavior": "allow", "destination": "localSettings"}])
        card = self.card()
        self.assertEqual((card["caution"], card["always"], card["offersSession"]), ("Hard to undo", "", False))
        self.app.ask("allow")
        self.assertTrue(self.app.state()["card"]["confirming"])
        self.assertIsNone(asked.poll())
        self.app.ask("allow")
        self.assertEqual(self.answer(asked)["decision"]["behavior"], "allow")

    def test_always_allow_sends_the_agents_own_rule(self):
        rule = {"type": "addRules", "rules": [{"toolName": "Bash", "ruleContent": "npm test:*"}], "behavior": "allow", "destination": "localSettings"}
        asked = self.ask_for("a4", "npm test", permission_suggestions=[rule])
        self.assertEqual(self.card()["always"], "Bash(npm test:*)")
        self.app.ask("respond", **{"with": "always"})
        self.assertEqual(self.answer(asked)["decision"]["updatedPermissions"], [rule])

    def test_another_tool_finishing_leaves_the_card_up(self):
        asked = self.ask_for("a5", "npm publish")
        self.card()
        self.hook("PostToolUse", "a5", tool_name="Read", tool_input={"file_path": "/x"}, tool_use_id="other")
        time.sleep(0.4)
        state = self.app.state()
        self.assertEqual(state["card"]["detail"], "npm publish")
        self.assertEqual(state["sessions"][0]["status"], "needsPermission")
        self.app.ask("deny")
        self.assertEqual(self.answer(asked)["decision"]["behavior"], "deny")

    def test_answered_in_the_terminal_the_card_goes(self):
        asked = self.ask_for("a6", "npm run build")
        self.card()
        self.hook("PostToolUse", "a6", tool_name="Bash", tool_input={"command": "npm run build"})
        self.app.until(lambda s: "card" not in s, "the card to go")
        self.assertIsNone(self.answer(asked))
        self.status("a6", "running")

    def test_the_agent_giving_up_takes_the_card_with_it(self):
        asked = self.ask_for("a7", "npm run dev")
        self.card()
        asked.kill()
        asked.wait()
        self.app.until(lambda s: "card" not in s, "the card to go")

    def test_two_cards_each_get_their_own_answer(self):
        first = self.ask_for("a8", "echo one")
        self.card(lambda c: c["detail"] == "echo one")
        second = self.ask_for("b8", "echo two")
        self.app.until(lambda s: len(s["queued"]) == 1, "the second in line")
        self.app.ask("allow")
        self.card(lambda c: c["detail"] == "echo two", "the second card")
        self.app.ask("deny")
        self.assertEqual(self.answer(first)["decision"]["behavior"], "allow")
        self.assertEqual(self.answer(second)["decision"]["behavior"], "deny")

    def test_a_double_press_never_answers_the_next_card(self):
        first, second = self.ask_for("a9", "echo one"), None
        self.card()
        second = self.ask_for("b9", "echo two")
        self.app.until(lambda s: len(s["queued"]) == 1, "the second in line")
        self.app.ask("allow")
        self.app.ask("allow")
        self.assertEqual(self.answer(first)["decision"]["behavior"], "allow")
        self.app.until(lambda s: s.get("card", {}).get("detail") == "echo two", "the second card")
        self.app.ask("allow")
        self.assertIsNone(second.poll())

    def test_a_click_that_comes_too_late_says_nothing_and_the_next_card_shows(self):
        first = self.ask_for("a13", "echo one")
        self.card()
        second = self.ask_for("b13", "echo two")
        self.app.until(lambda s: len(s["queued"]) == 1, "the second in line")
        self.app.ask("late")
        self.assertEqual(self.app.state()["receipt"], "")
        self.card(lambda c: c["detail"] == "echo two", "the second card")
        self.assertIsNone(self.answer(first))
        self.app.ask("allow")
        self.assertEqual(self.answer(second)["decision"]["behavior"], "allow")

    def test_an_older_result_leaves_a_newer_card_alone(self):
        before = time.time()
        time.sleep(0.05)
        asked = self.ask_for("a14", "npm test")
        self.card()
        key = self.tool_key("npm test")
        self.send({"event": "PostToolUse", "session_id": "a14", "cwd": "/tmp/a14", "tool_name": "Bash", "tool_key": key, "at": before})
        time.sleep(0.4)
        self.assertEqual(self.app.state()["card"]["detail"], "npm test")
        self.send({"event": "PostToolUse", "session_id": "a14", "cwd": "/tmp/a14", "tool_name": "Bash", "tool_key": key, "at": time.time()})
        self.app.until(lambda s: "card" not in s, "the card to go")
        self.answer(asked)

    def test_the_whole_command_shows_and_a_cut_one_says_so(self):
        long = "echo " + "x" * 15000
        self.ask_for("a10", long)
        self.assertEqual(len(self.card()["detail"]), len(long))
        self.ask_for("b10", "echo " + "y" * 30000)
        self.app.ask("deny")
        self.assertEqual(self.card(lambda c: "yyy" in c["detail"])["caution"], "Cut short")

    def test_cards_switched_off_leave_it_to_the_agent(self):
        self.app.ask("set", showOnPermission=False)
        try:
            self.assertIsNone(self.answer(self.ask_for("a11", "npm test")))
            self.assertNotIn("card", self.app.state())
        finally:
            self.app.ask("set", showOnPermission=True)

    def test_an_agent_that_asks_anyway_gets_a_card(self):
        # Even with permissions skipped, a few things (deleting a whole folder)
        # still ask. If the agent is asking, so do we.
        self.ask_for("a12", "rm -rf ~/x", permission_mode="bypassPermissions")
        self.assertEqual(self.card()["caution"], "Hard to undo")


class Titles(Case):
    def test_what_each_request_is_called(self):
        for tool, given, title in [
            ("Edit", {"file_path": "/x/store.ts", "old_string": "a", "new_string": "b"}, "Claude wants to edit store.ts"),
            ("Write", {"file_path": "/x/new.ts", "content": "hi"}, "Claude wants to create new.ts"),
            ("Write", {"file_path": HOOK, "content": "hi"}, "Claude wants to replace hook.py"),
            ("WebFetch", {"url": "https://example.com/a", "prompt": "p"}, "Claude wants to fetch example.com"),
            ("mcp__github__create_issue", {"title": "t"}, "Claude wants to use GitHub"),
        ]:
            with self.subTest(tool):
                asked = self.ask_for("t1", tool=tool, tool_input=given)
                self.card(lambda c: c["title"] == title, title)
                self.app.ask("deny")
                self.answer(asked)

    def test_codex(self):
        asked = self.ask_for("t2", "ls", agent="codex")
        self.assertEqual(self.card()["title"], "Codex wants to run")
        self.app.ask("allow")
        self.assertEqual(self.answer(asked)["decision"]["behavior"], "allow")


class PlansAndQuestions(Case):
    def plan(self, session):
        return self.ask_for(session, tool="ExitPlanMode", tool_input={"plan": "# Back off\n\n1. Do it"}, event="Interactive")

    def test_a_plan_can_go_back_with_changes(self):
        asked = self.plan("p1")
        self.assertEqual(self.card()["title"], "Plan ready")
        self.app.ask("respond", **{"with": "revise", "text": "Keep the old flag"})
        out = self.answer(asked)
        self.assertEqual(out["permissionDecision"], "deny")
        self.assertIn("Keep the old flag", out["permissionDecisionReason"])

    def test_auto_accept_covers_edits_in_the_project_only(self):
        asked = self.plan("p2")
        self.card()
        self.app.ask("respond", **{"with": "auto-accept"})
        self.answer(asked)
        self.app.until(lambda s: "card" not in s, "the plan card to go")
        inside = {"file_path": "/tmp/p2/a.ts", "old_string": "a", "new_string": "b"}
        self.assertEqual(self.answer(self.ask_for("p2", tool="Edit", tool_input=inside))["decision"]["behavior"], "allow")
        for path in ("/etc/hosts", "/tmp/p2/../x", "/tmp/p2/.git/hooks/pre-commit"):
            with self.subTest(path):
                self.ask_for("p2", tool="Edit", tool_input={"file_path": path, "old_string": "a", "new_string": "b"})
                self.card(lambda c: path.split("/")[-1] in c["title"], "a card for " + path)
                self.app.ask("deny")
        self.ask_for("p2", "rm x")
        self.card(lambda c: c["detail"] == "rm x", "a card for the command")

    def test_a_question(self):
        asked = self.ask_for("p3", tool="AskUserQuestion", event="Interactive", tool_input={"questions": [
            {"question": "Which cache?", "header": "Cache", "multiSelect": False, "options": [{"label": "Redis", "description": ""}, {"label": "LRU", "description": ""}]}]})
        self.assertEqual(self.card()["title"], "Cache")
        self.app.ask("respond", **{"with": "answer", "answers": {"Which cache?": "LRU"}})
        self.assertEqual(self.answer(asked)["updatedInput"]["answers"], {"Which cache?": "LRU"})


class Finishing(Case):
    def test_done_stays_done_when_claude_goes_idle(self):
        self.hook("UserPromptSubmit", "f1", prompt="Fix the reconnect")
        self.hook("Stop", "f1", last_assistant_message="All done.")
        self.card(lambda c: c["type"] == "complete", "the finished card")
        self.status("f1", "completed", unread=True)
        self.hook("Notification", "f1", notification_type="idle_prompt", message="Claude is waiting for your input")
        time.sleep(0.4)
        self.status("f1", "completed", waiting=False)

    def test_a_reply_wakes_the_session(self):
        self.hook("UserPromptSubmit", "f2", prompt="Fix it")
        self.hook("Stop", "f2", last_assistant_message="Done. Remove the old flag too?")
        listening = self.start("Reply", "f2")
        self.running.append(listening)
        self.card(lambda c: c["type"] == "complete", "the finished card")
        self.app.ask("reply", session="f2", text="Yes please")
        out, err = listening.communicate(timeout=6)
        self.running.remove(listening)
        self.assertEqual(listening.returncode, 2)
        self.assertIn("Yes please", err)
        self.status("f2", "running")

    def test_finished_turns_wait_behind_an_approval(self):
        asked = self.ask_for("f3", "deploy")
        self.card()
        self.hook("Stop", "g3", last_assistant_message="Other one finished")
        time.sleep(0.4)
        self.assertEqual(self.app.state()["card"]["detail"], "deploy")
        self.app.ask("allow")
        self.answer(asked)
        self.card(lambda c: c["message"] == "Other one finished", "the held card")
        self.status("g3", "completed", unread=True)

    def test_a_finished_card_waits_for_the_next_approval_in_line(self):
        first = self.ask_for("f6", "echo one")
        self.card()
        second = self.ask_for("g6", "echo two")
        self.app.until(lambda s: len(s["queued"]) == 1, "the second in line")
        self.hook("Stop", "f6", last_assistant_message="Went another way")
        self.card(lambda c: c["detail"] == "echo two", "the second card")
        self.answer(first)
        self.app.ask("allow")
        self.answer(second)
        self.card(lambda c: c["message"] == "Went another way", "the finished card it held")

    def test_quiet_holds_finished_cards_and_nothing_else(self):
        self.app.ask("set", quiet=True)
        try:
            self.hook("Stop", "f4", last_assistant_message="Done")
            self.status("f4", "completed", unread=True)
            time.sleep(0.3)
            self.assertNotIn("card", self.app.state())
            self.ask_for("f4", "npm test")
            self.card(lambda c: c["detail"] == "npm test", "the approval")
        finally:
            self.app.ask("set", quiet=False)

    def test_gemini_asks_in_its_own_terminal(self):
        self.hook("SessionStart", "f5", agent="gemini")
        self.hook("Notification", "f5", agent="gemini", notification_type="ToolPermission", message="Gemini needs your OK")
        self.status("f5", "needsPermission", inTerminal=True)


class RunningOut(Case):
    """Nobody answers: what happens next, with the waits cut short."""

    @classmethod
    def setUpClass(cls):
        super().setUpClass()
        cls.app.ask("set", nudge=2.0)

    def send_with_a_short_wait(self, session):
        import socket
        client = socket.socket(socket.AF_UNIX)
        client.connect(self.app.socket)
        client.sendall(json.dumps({"event": "PermissionRequest", "session_id": session, "cwd": "/tmp/" + session, "source_app": "claude",
                                   "permission_mode": "default", "tool_name": "Bash", "tool_input": "npm test", "wait": 1.5}).encode())
        client.shutdown(socket.SHUT_WR)
        self.addCleanup(client.close)

    def test_it_says_where_the_question_went_then_nudges_once(self):
        self.send_with_a_short_wait("r1")
        self.card()
        self.app.until(lambda s: "card" not in s, "the card to run out")
        self.status("r1", "needsPermission", inTerminal=True, waiting=True, line="Asking in its own window")
        card = self.card(lambda c: c["title"] == "Still waiting on you", "the nudge", 5)
        self.assertIn("in its own window", card["message"])
        # Answered there: it's working again.
        self.hook("PostToolUse", "r1", tool_name="Bash", tool_input={"command": "npm test"})
        self.status("r1", "running", inTerminal=False, waiting=False)


class Spaces(Case):
    def test_every_card_is_on_the_space_in_front(self):
        for number in range(3):
            asked = self.ask_for("s%d" % number, "echo %d" % number)
            self.card(lambda c: c["detail"] == "echo %d" % number)
            time.sleep(0.2)
            windows = self.app.state()["windows"]
            self.assertTrue(windows and all(w["onThisSpace"] for w in windows), windows)
            self.app.ask("allow")
            self.answer(asked)
            self.app.until(lambda s: "card" not in s and s["pill"], "the pill back")
            self.assertTrue(all(w["onThisSpace"] for w in self.app.state()["windows"]))


class Settings(Case):
    def test_the_window_is_as_tall_as_its_tab(self):
        self.app.ask("settings")
        heights = {}
        start = None
        for tab in ("general", "alerts", "character", "about", "general", "alerts"):
            self.app.ask("settings", tab=tab)
            time.sleep(0.9)
            now = self.app.state()["settings"]
            start = start or now
            self.assertEqual(now["width"], 460)
            self.assertGreater(now["height"], 300, tab)
            self.assertAlmostEqual(now["height"], heights.setdefault(tab, now["height"]), delta=1, msg=tab)
            self.assertGreaterEqual(now["bottom"], 0)
            if now["bottom"] > 100:
                self.assertAlmostEqual(now["top"], start["top"], delta=1, msg="the top edge moved on " + tab)
        self.assertGreater(len(set(round(h) for h in heights.values())), 2, heights)
        # Turned faster than it can follow: it ends on the right one.
        for tab in ("character", "about", "general", "alerts", "general"):
            self.app.ask("settings", tab=tab)
        time.sleep(1.8)
        self.assertAlmostEqual(self.app.state()["settings"]["height"], heights["general"], delta=1)
        print(heights, end=" ")
        self.app.ask("settings", close=True)
        self.assertNotIn("settings", self.app.state())


if __name__ == "__main__":
    unittest.main(verbosity=2)
