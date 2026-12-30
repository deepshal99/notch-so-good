#!/usr/bin/env python3
"""Connects Notch So Good to Claude Code, Codex and Gemini CLI, and disconnects it.

    usage: agent_hooks.py install|remove claude|codex|gemini

Puts the bridge (hook.py) in ~/.notchsogood and adds our entries to the agent's
own hooks file. Rules:

* Only ever touch our own entries. The user's hooks, and anything in the file
  we don't understand, go back exactly as they were.
* Never leave a half-written file: write beside it, then swap it in. A linked
  file (dotfiles) stays a link.
* Nothing to change, nothing written, no backup made.
* Stay Python 3.9-compatible: that's what ships with macOS.
"""

import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
HOME = os.path.expanduser("~")
BRIDGE_DIR = os.path.join(HOME, ".notchsogood")
BRIDGE = os.path.join(BRIDGE_DIR, "hook.py")
MARK = "notchsogood"


class Problem(Exception):
    """Something the user can fix, in words for them."""


# --- The agents' files ---------------------------------------------------

def read_text(path):
    try:
        with open(path, encoding="utf-8-sig") as handle:
            return handle.read()
    except FileNotFoundError:
        return None


def read_json(path):
    text = read_text(path)
    if text is None or not text.strip():
        return {}
    try:
        document = json.loads(text)
    except ValueError:
        raise Problem("%s is not valid JSON. Fix it and run this again." % path)
    if not isinstance(document, dict):
        raise Problem("%s isn't a JSON object. Fix it and run this again." % path)
    return document


def write_text(path, text):
    """Swap the new text in, keeping a backup of the old one (the last three)."""
    old = read_text(path)
    if old == text:
        return False
    real = os.path.realpath(path)          # a link stays a link
    folder = os.path.dirname(real)
    os.makedirs(folder, exist_ok=True)
    mode = 0o600
    if old is not None:
        mode = os.stat(real).st_mode & 0o777
        shutil.copy2(real, "%s.backup.%d" % (path, int(time.time())))
        prune_backups(path)
    handle, temporary = tempfile.mkstemp(prefix=".%s." % os.path.basename(real), dir=folder)
    try:
        with os.fdopen(handle, "w", encoding="utf-8") as out:
            out.write(text)
            out.flush()
            os.fsync(out.fileno())
        os.chmod(temporary, mode)
        os.replace(temporary, real)
    except BaseException:
        if os.path.exists(temporary):
            os.unlink(temporary)
        raise
    return True


def prune_backups(path, keep=3):
    folder, name = os.path.split(path)
    ours = [n for n in os.listdir(folder or ".") if re.fullmatch(re.escape(name) + r"\.backup\.\d+", n)]
    for stale in sorted(ours, key=lambda n: int(n.rsplit(".", 1)[1]))[:-keep]:
        os.unlink(os.path.join(folder, stale))


def write_json(path, document):
    return write_text(path, json.dumps(document, indent=2, ensure_ascii=False) + "\n")


# --- Our entries among the user's ----------------------------------------

def is_ours(hook):
    return isinstance(hook, dict) and MARK in str(hook.get("command", "")).lower()


def without_ours(groups):
    """The groups as they were, minus any of our hooks. A group we emptied goes;
    anything else, however odd, stays."""
    kept = []
    for group in groups:
        inner = group.get("hooks") if isinstance(group, dict) else None
        if not isinstance(inner, list) or not any(is_ours(h) for h in inner):
            kept.append(group)
            continue
        rest = [h for h in inner if not is_ours(h)]
        if rest:
            kept.append(dict(group, hooks=rest))
    return kept


def merge(document, wanted):
    """Replace all our entries with `wanted` ({event: [group]}), wherever they are."""
    hooks = document.get("hooks")
    if hooks is not None and not isinstance(hooks, dict):
        raise Problem("the \"hooks\" entry isn't an object. Fix it and run this again.")
    before = hooks or {}
    after = {}
    for event, groups in before.items():
        if not isinstance(groups, list):
            after[event] = groups          # not ours to repair
            continue
        kept = without_ours(groups) + wanted.get(event, [])
        if kept or not groups:
            after[event] = kept
    for event, groups in wanted.items():
        if event not in before and groups:
            after[event] = list(groups)
    result = dict(document)
    if after:
        result["hooks"] = after
    elif before:
        result.pop("hooks", None)
    return result


def had_ours(document, event, matcher_part="", command_part=""):
    hooks = document.get("hooks")
    groups = hooks.get(event) if isinstance(hooks, dict) else None
    for group in groups if isinstance(groups, list) else []:
        inner = group.get("hooks") if isinstance(group, dict) else None
        for hook in inner if isinstance(inner, list) else []:
            if is_ours(hook) and matcher_part in str(group.get("matcher", "")) and command_part in hook["command"]:
                return True
    return False


# --- The bridge ----------------------------------------------------------

def install_bridge():
    source = read_text(os.path.join(HERE, "hook.py"))
    if source is None:
        raise Problem("hook.py is missing next to this installer.")
    try:
        compile(source, BRIDGE, "exec")
    except SyntaxError as error:
        raise Problem("the hook bridge doesn't compile: %s" % error)
    os.makedirs(BRIDGE_DIR, exist_ok=True)
    if read_text(BRIDGE) != source:
        # Swapped in whole: a hook may be starting up right now.
        handle, temporary = tempfile.mkstemp(prefix=".hook.", dir=BRIDGE_DIR)
        with os.fdopen(handle, "w", encoding="utf-8") as out:
            out.write(source)
        os.chmod(temporary, 0o755)
        os.replace(temporary, BRIDGE)


def guarded(arguments):
    """If the bridge is ever gone (the app deleted by hand), its hooks do
    nothing instead of failing on every event. `exec` keeps the bridge's own
    exit code, which the reply hook answers with. Works in sh, zsh and fish."""
    path = json.dumps(BRIDGE)
    return "test -f %s || exit 0; exec python3 %s %s" % (path, path, arguments)


def version_of(binary, folders, timeout=10):
    env = dict(os.environ, PATH=":".join(folders + [os.environ.get("PATH", "")]))
    try:
        out = subprocess.run([binary, "--version"], capture_output=True, text=True, timeout=timeout, env=env).stdout
    except Exception:
        return None
    match = re.search(r"(\d+)\.(\d+)\.(\d+)", out or "")
    return tuple(int(part) for part in match.groups()) if match else None


TOOL_FOLDERS = [HOME + "/.local/bin", HOME + "/.claude/local", "/opt/homebrew/bin", "/usr/local/bin",
                HOME + "/.volta/bin", HOME + "/.bun/bin", HOME + "/.npm-global/bin"]


# --- Claude Code ---------------------------------------------------------

REPORTING = ["SessionStart", "SessionEnd", "Stop", "Notification", "UserPromptSubmit",
             "PreCompact", "SubagentStart", "SubagentStop", "PostToolUse"]
# Everything newer than the rest, with the Claude Code version that added it.
# Claude Code skips a whole settings file it can't validate, so an event (or a
# hook field) it doesn't know would switch off every hook: each of these is
# only used once the installed Claude Code is known to support it.
CLAUDE_SINCE = {
    "PermissionRequest": (2, 0, 45),
    "StopFailure": (2, 1, 78),
    "PostCompact": (2, 1, 76),
    "PostToolUseFailure": (2, 1, 119),
}
ASYNC_SINCE = (2, 1, 23)            # "async": true on command hooks
REWAKE_SINCE = (2, 1, 287)          # "asyncRewake": true (reply from the notch)
ANSWERS_SINCE = (2, 1, 85)          # PreToolUse can answer AskUserQuestion / ExitPlanMode

# In seconds. Reports hand off a few hundred bytes. Questions and plans outlast
# the app's two minutes; approvals and replies, its hour (hook.py decides how
# long it really waits, by version).
REPORT, ASK, HOUR = 5, 130, 3600


def claude_file():
    return os.path.join(os.environ.get("CLAUDE_CONFIG_DIR") or HOME + "/.claude", "settings.json")


def claude_version():
    """The installed Claude Code's version, or None. The app runs this with a
    bare PATH (no nvm, volta, bun, or node for npm's launcher), so try the usual
    places with a fuller one, then the user's own login shell."""
    path = ":".join(TOOL_FOLDERS + [os.environ.get("PATH", "")])
    seen = set()
    for candidate in [shutil.which("claude", path=path)] + [folder + "/claude" for folder in TOOL_FOLDERS]:
        if not candidate or candidate in seen or not os.access(candidate, os.X_OK):
            continue
        seen.add(candidate)
        found = version_of(candidate, TOOL_FOLDERS)
        if found:
            return found
    try:
        out = subprocess.run([os.environ.get("SHELL") or "/bin/zsh", "-lic", "claude --version"],
                             capture_output=True, text=True, timeout=20, stdin=subprocess.DEVNULL).stdout
        match = re.search(r"(\d+)\.(\d+)\.(\d+)", out or "")
        return tuple(int(part) for part in match.groups()) if match else None
    except Exception:
        return None


def claude_hooks(version, before):
    """Our entries for this Claude Code. With no version (detection failed),
    whatever was there before stays: never take approvals away from someone who
    had them."""
    def supports(since, event=None, matcher="", command=""):
        if version is None:
            return event is not None and had_ours(before, event, matcher, command)
        return version >= since

    background = version is not None and version >= ASYNC_SINCE

    def group(event, timeout, matcher="", **extra):
        return {"matcher": matcher, "hooks": [dict({"type": "command", "command": guarded(event), "timeout": timeout}, **extra)]}

    def report(event):
        # In the background, so it never slows the agent down. SessionEnd stays
        # in front: the session is closing.
        return group(event, REPORT, **({"async": True} if background and event != "SessionEnd" else {}))

    newer = [event for event, since in CLAUDE_SINCE.items() if supports(since, event)]
    wanted = {event: [report(event)] for event in REPORTING + [e for e in newer if e != "PermissionRequest"]}
    # When a turn ends, listen in the background for a reply typed in the notch.
    if supports(REWAKE_SINCE, "Stop", command="Reply"):
        wanted["Stop"].append(group("Reply", HOUR, asyncRewake=True))
    # What it's doing right now; plus questions and plans, where the answer can
    # come from a hook. Apps with their own question tool (Conductor's) are
    # answered by declining the call with the answers, which any version takes.
    answers = supports(ANSWERS_SINCE, "PreToolUse", matcher="AskUserQuestion|")
    wanted["PreToolUse"] = [report("PreToolUse"), group(
        "Interactive", ASK,
        "^(AskUserQuestion|ExitPlanMode|mcp__.*__AskUserQuestion)$" if answers else "^mcp__.*__AskUserQuestion$")]
    # The one place we ever answer for the user: when it's about to ask them.
    if "PermissionRequest" in newer:
        wanted["PermissionRequest"] = [group("PermissionRequest", HOUR)]
    return wanted


def install_claude():
    path = claude_file()
    document = read_json(path)
    install_bridge()
    version = claude_version()
    wanted = claude_hooks(version, document)
    write_json(path, merge(document, wanted))
    print("Claude Code %s: connected (%s)" % (dotted(version), path))
    if "PermissionRequest" not in wanted:
        print("  Update Claude Code to 2.0.45 or later to approve from the notch.")


# --- Codex ---------------------------------------------------------------

CODEX_DIR = os.path.join(HOME, ".codex")
CODEX_BASIC = ["SessionStart", "Stop", "UserPromptSubmit", "PostToolUse", "PreToolUse"]
# Used only when every installed Codex knows them: an event it doesn't recognise
# could stop the whole hooks file from loading.
CODEX_NEWER = {"PermissionRequest": 130, "SessionEnd": 3, "Interrupt": 2}
MACHO = (b"\xcf\xfa\xed\xfe", b"\xca\xfe\xba\xbe", b"\xfe\xed\xfa\xcf")


def codex_binaries():
    """Every native Codex we can find. npm installs a JS launcher whose native
    binary lives under the package's vendor folder."""
    def is_native(path):
        try:
            with open(path, "rb") as handle:
                return handle.read(4) in MACHO
        except OSError:
            return False
    found = set()
    for path in [shutil.which("codex"), HOME + "/.local/bin/codex", "/opt/homebrew/bin/codex", "/usr/local/bin/codex",
                 HOME + "/Library/Application Support/com.conductor.app/bin/codex"]:
        if not path or not os.path.exists(path):
            continue
        real = os.path.realpath(path)
        if is_native(real):
            found.add(real)
            continue
        root = os.path.dirname(os.path.dirname(real))
        for folder, folders, files in os.walk(root):
            if folder.count(os.sep) - root.count(os.sep) >= 5:
                folders[:] = []
            if "codex" in files and is_native(os.path.join(folder, "codex")):
                found.add(os.path.join(folder, "codex"))
    return sorted(found)


def codex_knows(binary, words):
    """Which of these words appear in the binary (read once, in chunks)."""
    left, seen, tail = {w: w.encode() for w in words}, set(), b""
    longest = max(len(w) for w in left.values())
    try:
        with open(binary, "rb") as handle:
            while left:
                chunk = handle.read(1 << 22)
                if not chunk:
                    break
                window = tail + chunk
                for word in [w for w, raw in left.items() if raw in window]:
                    seen.add(word)
                    del left[word]
                tail = window[-longest:]
    except OSError:
        pass
    return seen


def codex_hooks(events):
    # Codex remembers which hooks the user trusted by a hash of each one, and by
    # its place in the file: this command must never change shape, or everyone
    # is asked to trust it again.
    timeouts = dict({event: 5 for event in CODEX_BASIC}, **CODEX_NEWER)
    return {event: [{"matcher": "", "hooks": [{
        "type": "command", "command": "python3 %s %s --agent codex" % (json.dumps(BRIDGE), event), "timeout": timeouts[event]}]}]
        for event in CODEX_BASIC + [e for e in CODEX_NEWER if e in events]}


def codex_hooks_are_on():
    """Newer Codex has hooks on by default, and then its config is left alone."""
    path = shutil.which("codex", path=":".join([os.environ.get("PATH", "")] + TOOL_FOLDERS))
    if not path:
        return False
    try:
        env = dict(os.environ, PATH=":".join(TOOL_FOLDERS + [os.environ.get("PATH", "")]))
        out = subprocess.run([path, "features", "list"], capture_output=True, text=True, timeout=10, env=env,
                             stdin=subprocess.DEVNULL).stdout
    except Exception:
        return False
    return bool(re.search(r"^(hooks|codex_hooks)\s.*\btrue\s*$", out or "", re.M))


def with_hooks_feature(text):
    """The config with `codex_hooks = true` under [features], unless either name
    for it is already set there, one way or the other. None: left alone."""
    lines = text.splitlines(keepends=True)
    table, features_at, setting = "", None, re.compile(r"\s*[\"']?(codex_hooks|hooks)[\"']?\s*=")
    for index, line in enumerate(lines):
        header = re.match(r"\s*\[\s*([^\[\]]+?)\s*\]\s*(#.*)?$", line.rstrip("\r\n"))
        if header or re.match(r"\s*\[\[", line):
            table = header.group(1).strip("\"'") if header else "[[]]"
            if table == "features":
                features_at = index
            continue
        if table == "features" and setting.match(line):
            return None
        if table == "" and re.match(r"\s*features\s*(=|\.\s*[\"']?(codex_hooks|hooks)\b)", line):
            return None                    # an inline table, or set by its full name
    if features_at is not None:
        if not lines[features_at].endswith("\n"):
            lines[features_at] += "\n"
        lines.insert(features_at + 1, "codex_hooks = true\n")
        return "".join(lines)
    gap = "" if not text else ("\n" if text.endswith("\n") else "\n\n")
    return text + gap + "[features]\ncodex_hooks = true\n"


def install_codex():
    if not os.path.isdir(CODEX_DIR) and not shutil.which("codex"):
        print("Codex: not on this Mac")
        return
    path = os.path.join(CODEX_DIR, "hooks.json")
    document = read_json(path)
    install_bridge()
    binaries = codex_binaries()
    known = [codex_knows(binary, CODEX_NEWER) for binary in binaries]
    events = set.intersection(*known) if known else {e for e in CODEX_NEWER if had_ours(document, e)}
    write_json(path, merge(document, codex_hooks(events)))
    if not codex_hooks_are_on():
        config = os.path.join(CODEX_DIR, "config.toml")
        updated = with_hooks_feature(read_text(config) or "")
        if updated is not None:
            write_text(config, updated)
    print("Codex: connected (%s)" % path)


# --- Gemini CLI ----------------------------------------------------------

# Watching only: Gemini can't take an approval from a hook, so its prompts send
# you to the terminal.
GEMINI_EVENTS = ["SessionStart", "SessionEnd", "BeforeAgent", "AfterAgent",
                 "BeforeTool", "AfterTool", "Notification", "PreCompress"]
# Hooks arrived in 0.26; an older one could reject the settings file.
GEMINI_SINCE = (0, 26, 0)
GEMINI_FILE = os.path.join(HOME, ".gemini", "settings.json")


def gemini_hooks():
    # Its timeout is in milliseconds; tool matchers are regexes.
    return {event: [{"matcher": ".*" if event in ("BeforeTool", "AfterTool") else "", "hooks": [{
        "type": "command", "name": "notchsogood-%s" % event.lower(),
        "command": guarded("%s --agent gemini" % event), "timeout": 5000}]}] for event in GEMINI_EVENTS}


def install_gemini():
    binary = shutil.which("gemini", path=":".join([os.environ.get("PATH", "")] + TOOL_FOLDERS))
    if not binary and not os.path.isdir(os.path.dirname(GEMINI_FILE)):
        print("Gemini CLI: not on this Mac")
        return
    document = read_json(GEMINI_FILE)
    version = version_of(binary, TOOL_FOLDERS, timeout=15) if binary else None
    supported = version >= GEMINI_SINCE if version else any(had_ours(document, event) for event in GEMINI_EVENTS)
    if supported:
        install_bridge()
    if supported or has_any(document):
        write_json(GEMINI_FILE, merge(document, gemini_hooks() if supported else {}))
    print("Gemini CLI %s: %s" % (dotted(version), "connected" if supported else "needs 0.26 or later"))


def has_any(document):
    hooks = document.get("hooks")
    return isinstance(hooks, dict) and any(had_ours(document, event) for event in hooks)


# --- Both ways -----------------------------------------------------------

def dotted(version):
    return ".".join(map(str, version)) if version else "(version unknown)"


def remove(agent):
    path = {"claude": claude_file(), "codex": os.path.join(CODEX_DIR, "hooks.json"), "gemini": GEMINI_FILE}[agent]
    if not os.path.exists(path):
        return
    document = read_json(path)
    if has_any(document):
        write_json(path, merge(document, {}))
    print("%s: disconnected (your own hooks were left alone)" % agent.capitalize())


def main():
    installers = {"claude": install_claude, "codex": install_codex, "gemini": install_gemini}
    if len(sys.argv) != 3 or sys.argv[1] not in ("install", "remove") or sys.argv[2] not in installers:
        sys.exit(__doc__.split("\n\n")[1].strip())
    try:
        installers[sys.argv[2]]() if sys.argv[1] == "install" else remove(sys.argv[2])
    except (Problem, OSError) as error:
        sys.exit("Error: %s" % error)


if __name__ == "__main__":
    main()
