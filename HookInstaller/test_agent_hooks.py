#!/usr/bin/env python3
"""Tests for the hook installers, in a throwaway home folder.

Run: python3 HookInstaller/test_agent_hooks.py
"""

import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import agent_hooks  # noqa: E402

MINE = {"matcher": "Bash", "hooks": [{"type": "command", "command": "~/bin/mine.sh"}]}


class Home(unittest.TestCase):
    def setUp(self):
        self.home = os.path.realpath(tempfile.mkdtemp(prefix="nsg-home-"))
        self.addCleanup(shutil.rmtree, self.home)
        self.bin = os.path.join(self.home, ".local", "bin")
        os.makedirs(self.bin)
        self.env = {"HOME": self.home, "PATH": self.bin + ":/usr/bin:/bin", "SHELL": "/usr/bin/false", "LANG": "C"}

    def tool(self, name, version, features=""):
        path = os.path.join(self.bin, name)
        with open(path, "w") as handle:
            handle.write('#!/bin/sh\nif [ "$1" = features ]; then printf "%s"; else echo "%s"; fi\n' % (features, version))
        os.chmod(path, 0o755)

    def path(self, *parts):
        return os.path.join(self.home, *parts)

    def write(self, text, *parts):
        path = self.path(*parts)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8") as handle:
            handle.write(text if isinstance(text, str) else json.dumps(text))
        return path

    def text(self, *parts):
        with open(self.path(*parts), encoding="utf-8") as handle:
            return handle.read()

    def hooks(self, *parts):
        return json.loads(self.text(*parts)).get("hooks", {})

    def run_it(self, action, agent, ok=True, **env):
        done = subprocess.run([sys.executable, "-B", os.path.join(HERE, "agent_hooks.py"), action, agent],
                              capture_output=True, text=True, env=dict(self.env, **env), timeout=60)
        self.assertEqual(done.returncode == 0, ok, done.stdout + done.stderr)
        return done.stdout + done.stderr

    def commands(self, hooks, event):
        return [h["command"] for g in hooks.get(event, []) for h in g["hooks"]]


class Claude(Home):
    def test_fresh_install_on_a_current_version(self):
        self.tool("claude", "2.1.354 (Claude Code)")
        self.run_it("install", "claude")
        hooks = self.hooks(".claude", "settings.json")
        approval = hooks["PermissionRequest"][0]["hooks"][0]
        self.assertEqual(approval["timeout"], 3600)          # outlasts hook.py's hour
        self.assertNotIn("async", approval)
        self.assertEqual(hooks["PreToolUse"][1]["hooks"][0]["timeout"], 130)
        self.assertTrue(hooks["Stop"][0]["hooks"][0]["async"])
        self.assertNotIn("async", hooks["SessionEnd"][0]["hooks"][0])
        self.assertTrue(hooks["Stop"][1]["hooks"][0]["asyncRewake"])
        self.assertTrue(os.access(self.path(".notchsogood", "hook.py"), os.X_OK))

    def test_an_old_version_gets_only_what_it_knows(self):
        self.tool("claude", "2.0.10 (Claude Code)")
        self.assertIn("Update Claude Code", self.run_it("install", "claude"))
        hooks = self.hooks(".claude", "settings.json")
        self.assertNotIn("PermissionRequest", hooks)
        self.assertNotIn("StopFailure", hooks)
        self.assertNotIn("async", hooks["Stop"][0]["hooks"][0])
        self.assertEqual(len(hooks["Stop"]), 1)

    def test_an_unknown_version_keeps_what_was_there(self):
        self.tool("claude", "2.1.354")
        self.run_it("install", "claude")
        os.unlink(self.path(".local", "bin", "claude"))
        before = self.hooks(".claude", "settings.json")
        self.run_it("install", "claude")
        after = self.hooks(".claude", "settings.json")
        self.assertEqual(set(before), set(after))
        self.assertEqual(len(after["Stop"]), 2)
        self.assertIn("ExitPlanMode", after["PreToolUse"][1]["matcher"])

    def test_other_settings_and_hooks_are_untouched(self):
        self.tool("claude", "2.1.354")
        odd = {"matcher": "x", "note": "no hooks key"}
        mixed = {"matcher": "", "hooks": [{"type": "command", "command": "a"},
                                          {"type": "command", "command": 'python3 "/x/.notchsogood/hook.py" Stop'}]}
        original = {"model": "opus", "note": "café 🦀", "hooks": {
            "Stop": [MINE, mixed, odd, "??"], "Custom": [MINE], "Weird": "text", "PostModelSwitch": []}}
        self.write(json.dumps(original), ".claude", "settings.json")
        self.run_it("install", "claude")
        now = json.loads(self.text(".claude", "settings.json"))
        self.assertIn("café 🦀", self.text(".claude", "settings.json"))
        self.assertEqual(now["model"], "opus")
        self.assertEqual(now["hooks"]["Stop"][:4], [MINE, {"matcher": "", "hooks": [{"type": "command", "command": "a"}]}, odd, "??"])
        self.assertEqual((now["hooks"]["Custom"], now["hooks"]["Weird"], now["hooks"]["PostModelSwitch"]), ([MINE], "text", []))

    def test_twice_changes_nothing_and_makes_no_backup(self):
        self.tool("claude", "2.1.354")
        self.write({"hooks": {"Stop": [MINE]}}, ".claude", "settings.json")
        self.run_it("install", "claude")
        first, files = self.text(".claude", "settings.json"), sorted(os.listdir(self.path(".claude")))
        self.run_it("install", "claude")
        self.assertEqual(first, self.text(".claude", "settings.json"))
        self.assertEqual(files, sorted(os.listdir(self.path(".claude"))))
        self.assertEqual(len([f for f in files if ".backup." in f]), 1)

    def test_remove_gives_back_the_original(self):
        self.tool("claude", "2.1.354")
        original = {"model": "opus", "hooks": {"Stop": [MINE], "Weird": "text"}}
        self.write(original, ".claude", "settings.json")
        self.run_it("install", "claude")
        self.run_it("remove", "claude")
        self.assertEqual(json.loads(self.text(".claude", "settings.json")), original)

    def test_a_linked_file_stays_a_link_and_keeps_its_mode(self):
        self.tool("claude", "2.1.354")
        real = self.write({}, "dotfiles", "claude.json")
        os.chmod(real, 0o640)
        os.makedirs(self.path(".claude"))
        os.symlink(real, self.path(".claude", "settings.json"))
        self.run_it("install", "claude")
        self.assertTrue(os.path.islink(self.path(".claude", "settings.json")))
        self.assertIn("PermissionRequest", self.hooks("dotfiles", "claude.json"))
        self.assertEqual(stat.S_IMODE(os.stat(real).st_mode), 0o640)

    def test_broken_json_is_left_alone(self):
        self.tool("claude", "2.1.354")
        for broken in ('{"a": 1,', '[1]', '{"hooks": [1]}'):
            self.write(broken, ".claude", "settings.json")
            self.assertIn("Error:", self.run_it("install", "claude", ok=False))
            self.assertEqual(self.text(".claude", "settings.json"), broken)

    def test_config_dir_is_honoured(self):
        self.tool("claude", "2.1.354")
        self.run_it("install", "claude", CLAUDE_CONFIG_DIR=self.path("elsewhere"))
        self.assertIn("Stop", self.hooks("elsewhere", "settings.json"))
        self.assertFalse(os.path.exists(self.path(".claude")))

    def test_hooks_do_nothing_once_the_bridge_is_gone(self):
        self.tool("claude", "2.1.354")
        self.run_it("install", "claude")
        command = self.commands(self.hooks(".claude", "settings.json"), "Stop")[0]
        with open(self.path(".notchsogood", "hook.py"), "w") as handle:
            handle.write("import sys; sys.exit(2)")
        for shell in ("/bin/sh", "/bin/bash", "/bin/zsh"):   # its exit code comes through
            self.assertEqual(subprocess.run([shell, "-c", command], env=self.env).returncode, 2)
        os.unlink(self.path(".notchsogood", "hook.py"))
        for shell in ("/bin/sh", "/bin/bash", "/bin/zsh"):
            done = subprocess.run([shell, "-c", command], env=self.env, capture_output=True)
            self.assertEqual((done.returncode, done.stdout, done.stderr), (0, b"", b""))


class Codex(Home):
    def native(self, *events):
        path = os.path.join(self.bin, "codex")
        with open(path, "wb") as handle:
            handle.write(b"\xcf\xfa\xed\xfe" + b"\0".join(e.encode() for e in events))
        os.chmod(path, 0o755)

    def test_the_command_never_changes_shape(self):
        # Codex trusts each hook by its hash: changing this asks every user to trust it again.
        self.native("PermissionRequest", "SessionEnd", "Interrupt")
        self.run_it("install", "codex")
        hooks = self.hooks(".codex", "hooks.json")
        bridge = self.path(".notchsogood", "hook.py")
        self.assertEqual(hooks["PermissionRequest"], [{"matcher": "", "hooks": [{
            "type": "command", "command": 'python3 "%s" PermissionRequest --agent codex' % bridge, "timeout": 130}]}])
        self.assertEqual({e: g[0]["hooks"][0]["timeout"] for e, g in hooks.items()},
                         {"SessionStart": 5, "Stop": 5, "UserPromptSubmit": 5, "PostToolUse": 5, "PreToolUse": 5,
                          "PermissionRequest": 130, "SessionEnd": 3, "Interrupt": 2})

    def test_events_it_does_not_know_are_left_out(self):
        self.native("SessionEnd")
        self.run_it("install", "codex")
        hooks = self.hooks(".codex", "hooks.json")
        self.assertIn("SessionEnd", hooks)
        self.assertNotIn("PermissionRequest", hooks)

    def test_nothing_is_created_without_codex(self):
        self.run_it("install", "codex")
        self.assertFalse(os.path.exists(self.path(".codex")))

    def test_config_is_left_alone_when_hooks_are_already_on(self):
        self.tool("codex", "codex-cli 0.177.4", features="hooks   stable   true\\n")
        self.write("# mine\n", ".codex", "config.toml")
        self.run_it("install", "codex")
        self.assertEqual(self.text(".codex", "config.toml"), "# mine\n")

    def test_the_feature_line_goes_in_the_right_place(self):
        on = agent_hooks.with_hooks_feature
        self.assertEqual(on(""), "[features]\ncodex_hooks = true\n")
        self.assertEqual(on('model = "x"'), 'model = "x"\n\n[features]\ncodex_hooks = true\n')
        self.assertEqual(on("[features]\nweb = true\n[a]\nb = 1\n"), "[features]\ncodex_hooks = true\nweb = true\n[a]\nb = 1\n")
        self.assertEqual(on("[features]"), "[features]\ncodex_hooks = true\n")
        # A path that only mentions the word isn't the setting.
        tricky = '[projects."/x/codex_hooks"]\ntrust_level = "trusted"\nhooks = 1\n'
        self.assertEqual(on(tricky), tricky + "\n[features]\ncodex_hooks = true\n")
        for set_already in ("[features]\ncodex_hooks = true\n", "[features]\nhooks = false # mine\n",
                            "features.codex_hooks = false\n", "features = { hooks = true }\n", "[features] # x\nhooks=true"):
            self.assertIsNone(on(set_already), set_already)


class Gemini(Home):
    def test_install_and_remove(self):
        self.tool("gemini", "0.30.1")
        self.write({"theme": "x"}, ".gemini", "settings.json")
        self.run_it("install", "gemini")
        self.assertIn("BeforeTool", self.hooks(".gemini", "settings.json"))
        self.run_it("remove", "gemini")
        self.assertEqual(json.loads(self.text(".gemini", "settings.json")), {"theme": "x"})

    def test_an_old_one_is_left_alone(self):
        self.tool("gemini", "0.20.0")
        self.write('{ "theme":"x" }', ".gemini", "settings.json")
        self.run_it("install", "gemini")
        self.assertEqual(self.text(".gemini", "settings.json"), '{ "theme":"x" }')


class Uninstall(Home):
    """uninstall.sh stands alone (people run it straight from the web)."""

    def uninstall(self, **env):
        # Stand-ins for everything that would reach outside the throwaway home.
        for name in ("pgrep", "killall", "defaults", "launchctl"):
            path = os.path.join(self.bin, name)
            with open(path, "w") as handle:
                handle.write("#!/bin/sh\nexit 1\n")
            os.chmod(path, 0o755)
        done = subprocess.run(["/bin/bash", os.path.join(HERE, "..", "uninstall.sh")], capture_output=True, text=True,
                              env=dict(self.env, NSG_APPS=self.path("Applications"), NSG_SOCKETS=self.path("tmp"), **env), timeout=60)
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        return done.stdout

    def test_everything_of_ours_goes_and_nothing_else(self):
        self.tool("claude", "2.1.354")
        self.tool("gemini", "0.30.1")
        original = {"note": "café", "hooks": {"Stop": [MINE, "??"], "Weird": "text"}}
        self.write(json.dumps(original), "elsewhere", "settings.json")
        os.makedirs(self.path(".codex"))
        os.makedirs(self.path("Applications", "NotchSoGood.app"))
        for agent in ("claude", "codex", "gemini"):
            self.run_it("install", agent, CLAUDE_CONFIG_DIR=self.path("elsewhere"))
        self.uninstall(CLAUDE_CONFIG_DIR=self.path("elsewhere"))
        self.assertEqual(json.loads(self.text("elsewhere", "settings.json")), original)
        self.assertNotIn("notchsogood", self.text(".codex", "hooks.json"))
        self.assertFalse(os.path.exists(self.path(".notchsogood")))
        self.assertFalse(os.path.exists(self.path("Applications", "NotchSoGood.app")))

    def test_the_bridge_stays_while_a_hook_still_points_at_it(self):
        self.write('{"hooks": {"Stop": [ broken .notchsogood/hook.py', ".claude", "settings.json")
        self.write("", ".notchsogood", "hook.py")
        self.assertIn("by hand", self.uninstall())
        self.assertTrue(os.path.exists(self.path(".notchsogood", "hook.py")))


if __name__ == "__main__":
    unittest.main(verbosity=1)
