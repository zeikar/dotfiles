#!/usr/bin/env python3
"""Read, tidy and build the user's Apple Shortcuts (macOS, stdlib only)."""
import argparse
import json
import os
import plistlib
import re
import sqlite3
import subprocess
import sys
import tempfile
import time
import uuid

PLACEHOLDER = chr(0xFFFC)  # stands for a variable inside text
BINARY = "<binary>"
DB = os.path.expanduser("~/Library/Shortcuts/Shortcuts.sqlite")


def die(msg):
    sys.exit("shortcuts.py: " + msg)


def sh(*cmd, stdin=None):
    try:
        r = subprocess.run(cmd, input=stdin, capture_output=True, encoding="utf-8", timeout=120)
    except subprocess.TimeoutExpired:
        die("%s did not finish in 120s; a macOS permission prompt may be waiting" % cmd[0])
    if r.returncode:
        die("%s failed: %s" % (cmd[0], (r.stderr or r.stdout).strip()))
    return r.stdout.rstrip("\n")


def osa(script, *argv):
    return sh("osascript", "-", *argv, stdin=script)


def folders():
    """{folder id: name}. List a folder by id: given an unknown name, the CLI lists the whole library."""
    found = (re.match(r"(.*) \(([^()]+)\)$", x)
             for x in sh("shortcuts", "list", "--folders", "--show-identifiers").splitlines())
    return {m.group(2): m.group(1) for m in found if m}


def folder_contents(folder_id):
    out = sh("shortcuts", "list", "--folder-name", folder_id, "--show-identifiers")
    return [line.rsplit("(", 1)[1].rstrip(")") for line in out.splitlines()]


# --- library (the database is only ever opened read-only) ---

class Library:
    def __init__(self):
        try:
            db = sqlite3.connect("file:%s?mode=ro" % DB, uri=True)
            self.rows = db.execute(
                "select s.ZWORKFLOWID, s.ZNAME, a.ZDATA from ZSHORTCUT s"
                " left join ZSHORTCUTACTIONS a on a.ZSHORTCUT = s.Z_PK"
                # An edit on another device can leave an iCloud conflict copy, which the app hides.
                " where s.ZTOMBSTONED = 0 and s.ZCONFLICTOF is null"
                " and ifnull(s.ZHIDDENFROMLIBRARYANDSYNC, 0) = 0"
                " order by s.ZNAME").fetchall()
            triggers = db.execute(
                "select s.ZWORKFLOWID, t.ZDATA from ZUNIFIEDTRIGGER t"
                " join ZSHORTCUT s on s.Z_PK = t.ZSHORTCUT").fetchall()
            db.close()
        except sqlite3.Error as e:
            die("cannot read %s: %s (the terminal may need Full Disk Access, or a macOS"
                " update changed the schema)" % (DB, e))
        self.names = {i: n for i, n, _ in self.rows}
        self.actions = {i: plistlib.loads(d) if d else [] for i, _, d in self.rows}
        self.triggers = {}
        for i, data in triggers:
            kind = plistlib.loads(data).get("WFTriggerIdentifier", "?") if data else "?"
            self.triggers.setdefault(i, []).append(re.sub(r"^WF|Trigger$", "", kind))
        self.callers = {}
        for i, acts in self.actions.items():
            for a in acts:
                target = self.call_target(a.get("WFWorkflowActionParameters", {}), i)
                if target and target != i and i not in self.callers.setdefault(target, []):
                    self.callers[target].append(i)

    def by_name(self, name):
        return [i for i, n in self.names.items() if n == name]

    def find(self, key):
        ids = [key] if key in self.names else self.by_name(key)
        if not ids:
            near = [repr(n) for n in self.names.values() if n.strip().lower() == key.strip().lower()]
            die("no shortcut named %r%s" % (key, "; did you mean " + ", ".join(near) if near else ""))
        if len(ids) > 1:
            die("%d shortcuts are named %r; pass an id: %s" % (len(ids), key, ", ".join(ids)))
        return ids[0]

    def call_target(self, params, own_id):
        """Id of the shortcut a Run Shortcut action calls, '' if it is gone, None if not a call."""
        ref = params.get("WFWorkflow")
        if isinstance(ref, dict):
            if ref.get("isSelf"):
                return own_id
            if "workflowIdentifier" in ref:
                return ref["workflowIdentifier"] if ref["workflowIdentifier"] in self.names else ""
            return None  # picked at run time
        name = params.get("WFWorkflowName")
        if isinstance(name, str):
            return (self.by_name(name) or [""])[0]
        return None


# --- decoding ---

class Decoder:
    def __init__(self, actions, lib=None, own_id=None):
        self.lib, self.own_id, self.problems = lib, own_id, []
        self.steps, self.variables = {}, set()
        for n, a in enumerate(actions, 1):
            p = a.get("WFWorkflowActionParameters", {})
            if "UUID" in p:
                self.steps[p["UUID"]] = n
            if a["WFWorkflowActionIdentifier"].endswith(("setvariable", "appendvariable")):
                self.variables.add(p.get("WFVariableName"))
        self.step = 0

    def ref(self, v):
        props = [g.get("PropertyName") or g.get("DictionaryKey") for g in v.get("Aggrandizements", [])]
        prop = "".join("." + str(p) for p in props if p)
        prop += "".join(" as " + g["CoercionItemClass"] for g in v.get("Aggrandizements", []) if "CoercionItemClass" in g)
        if "OutputUUID" in v:
            n, label = self.steps.get(v["OutputUUID"]), v.get("OutputName", "output")
            if n is None:
                self.problems.append("step %d uses %r from a step that no longer exists" % (self.step, label))
            elif n >= self.step:
                self.problems.append("step %d uses %r from step %d, which hasn't run yet" % (self.step, label, n))
            return "{{%s: %s%s}}" % ("MISSING" if n is None else "step %d" % n, label, prop)
        if "VariableName" in v:
            name = v["VariableName"]
            if name not in self.variables and not name.startswith("Repeat "):
                self.problems.append("step %d uses variable %r, which is never set" % (self.step, name))
            return "{{var %s%s}}" % (name, prop)
        return "{{%s%s}}" % (v.get("Type", "?"), prop)

    def text(self, v):
        # Attachment ranges count UTF-16 units, so an emoji shifts plain str indexes.
        raw, out, last = v["string"].encode("utf-16-le"), "", 0
        spans = sorted(((int(re.match(r"\{(\d+)", k).group(1)), x) for k, x in v["attachmentsByRange"].items()),
                       key=lambda s: s[0])
        for pos, x in spans:
            if raw[pos * 2:pos * 2 + 2] != PLACEHOLDER.encode("utf-16-le"):
                self.problems.append("step %d has no U+FFFC at text position %d" % (self.step, pos))
            out += raw[last * 2:pos * 2].decode("utf-16-le", "replace") + self.ref(x)
            last = pos + 1
        return out + raw[last * 2:].decode("utf-16-le", "replace")

    def value(self, v):
        if isinstance(v, dict):
            if "attachmentsByRange" in v:
                return self.text(v)
            if "OutputUUID" in v or "VariableName" in v:
                return self.ref(v)
            if "Value" in v and set(v) <= {"Value", "WFSerializationType"}:
                return self.value(v["Value"])
            if v.get("Type") == "Variable" and "Variable" in v:
                return self.value(v["Variable"])
            hidden = {"UUID", "GroupingIdentifier", "AppIntentDescriptor"}
            return {k: self.value(x) for k, x in v.items() if k not in hidden}
        if isinstance(v, list):
            return [self.value(x) for x in v]
        if isinstance(v, bytes):
            return "<%d bytes>" % len(v)
        return v

    def lines(self, actions):
        depth = 0
        for self.step, a in enumerate(actions, 1):
            p = dict(a.get("WFWorkflowActionParameters", {}))
            mode = p.pop("WFControlFlowMode", None)  # 0 opens a block, 1 is else/case, 2 closes it
            if mode in (1, 2):
                depth = max(0, depth - 1)
            name = a["WFWorkflowActionIdentifier"].replace("is.workflow.actions.", "")
            if mode is not None:
                name += (" begin", " else", " end")[mode]
            target = self.lib.call_target(p, self.own_id) if self.lib else None
            if target is not None:
                p.pop("WFWorkflow", None)
                old = p.pop("WFWorkflowName", None)
                p["calls"] = self.lib.names.get(target, "MISSING")
                if not target:
                    self.problems.append("step %d calls %r, which is not in the library" % (self.step, old))
            body = self.value(p)
            yield "%3d %s%s%s" % (self.step, "  " * depth, name,
                                  " " + json.dumps(body, ensure_ascii=False, default=str) if body else "")
            if mode in (0, 1):
                depth += 1
        if depth:
            self.problems.append("%d If, Repeat or Menu block(s) are never closed" % depth)


def check(actions):
    d = Decoder(actions)
    for _ in d.lines(actions):
        pass
    return d.problems


# --- import ---

def window_ids():
    out = osa('tell application "Shortcuts" to get id of windows')
    return set(re.findall(r"\d+", out))


def window_do(wid, verb, *names):
    return osa('on run a\ntell application "Shortcuts"\n' + verb.replace("WIN", "window id (item 1 of a as integer)")
               + "\nend tell\nend run", wid, *names)


def import_actions(name, actions):
    """Sign the actions as a shortcut file and put its Add Shortcut window in front.

    Returns the signed file and the window's id."""
    tmp = tempfile.mkdtemp(prefix="shortcuts-")
    raw, signed = os.path.join(tmp, "unsigned.shortcut"), os.path.join(tmp, name + ".shortcut")
    with open(raw, "wb") as f:
        plistlib.dump({
            "WFWorkflowActions": actions,
            "WFWorkflowClientVersion": "2607.0.2",
            "WFWorkflowMinimumClientVersion": 900,
            "WFWorkflowMinimumClientVersionString": "900",
            "WFWorkflowIcon": {"WFWorkflowIconStartColor": 463140863, "WFWorkflowIconGlyphNumber": 59511},
            "WFWorkflowImportQuestions": [], "WFWorkflowTypes": [],
            "WFWorkflowInputContentItemClasses": [], "WFWorkflowOutputContentItemClasses": [],
        }, f, fmt=plistlib.FMT_BINARY)
    # The default mode, people-who-know-me; `anyone` would make a file that installs for everybody.
    sh("shortcuts", "sign", "--input", raw, "--output", signed)
    os.remove(raw)
    before = window_ids()
    sh("open", signed)
    end = time.time() + 20
    while time.time() < end:
        time.sleep(0.5)
        # The main window opens too when the app was closed; the import window has no title.
        new = [w for w in window_ids() - before
               if window_do(w, "get name of WIN") in ("", "missing value")]
        if new:
            # It opens behind the main window, where the user never sees it.
            window_do(new[0], "activate\nset index of WIN to 1")
            return signed, new[0]
    die("the Add Shortcut window did not appear; open it by hand: " + signed)


# --- commands ---

def cmd_list(_):
    lib = Library()
    folder = {s: name for f, name in folders().items() for s in folder_contents(f)}
    print("folder\tname\tsteps\tautomations\tcalled by\tid")
    for i in sorted(lib.names, key=lambda i: (folder.get(i, ""), lib.names[i])):
        print("\t".join([folder.get(i, "-"), lib.names[i], str(len(lib.actions[i])),
                         ", ".join(lib.triggers.get(i, [])) or "-",
                         ", ".join(lib.names[c] for c in lib.callers.get(i, [])) or "-", i]))


def cmd_show(args):
    lib = Library()
    queue, seen = [lib.find(n) for n in args.name], []
    if args.raw:
        binary = []
        print(json.dumps([a for i in queue for a in lib.actions[i]], ensure_ascii=False, indent=1,
                         default=lambda v: binary.append(v) or BINARY))
        if binary:
            print("shortcuts.py: %d binary values left out; build can't reproduce them" % len(binary), file=sys.stderr)
        return
    while queue:
        i = queue.pop(0)
        if i in seen:
            continue
        seen.append(i)
        acts = lib.actions[i]
        print("== %s  (automations: %s; called by: %s)" % (
            lib.names[i], ", ".join(lib.triggers.get(i, [])) or "none",
            ", ".join(lib.names[c] for c in lib.callers.get(i, [])) or "none"))
        d = Decoder(acts, lib, i)
        for line in d.lines(acts):
            print(line)
        for p in d.problems:
            print("  ! " + p)
        print()
        if args.recursive:
            queue += [t for t in (lib.call_target(a.get("WFWorkflowActionParameters", {}), i) for a in acts) if t]


def cmd_move(args):
    lib = Library()
    ids = [lib.find(n) for n in args.name]
    osa('''on run argv
  set f to item 1 of argv
  tell application "Shortcuts"
    if not (exists folder f) then make new folder with properties {name:f}
    repeat with i from 2 to count of argv
      set folder of shortcut id (item i of argv) to folder f
    end repeat
  end tell
end run''', args.folder, *ids)
    # AppleScript matches folder names without regard to case.
    inside = [s for f, name in folders().items() if name.lower() == args.folder.lower() for s in folder_contents(f)]
    missed = [lib.names[i] for i in ids if i not in inside]
    if missed:
        die("not moved: " + ", ".join(missed))
    print("moved %d to %s" % (len(ids), args.folder))


def cmd_build(args):
    try:
        with (sys.stdin if args.file == "-" else open(args.file, encoding="utf-8")) as f:
            text = f.read()
        actions = json.loads(text)
    except OSError as e:
        die(str(e))
    except ValueError as e:
        die("not valid JSON: %s" % e)
    if not isinstance(actions, list) or not all(isinstance(a, dict) and "WFWorkflowActionIdentifier" in a for a in actions):
        die("expected a JSON array of actions, as `show --raw` prints")
    if json.dumps(BINARY) in text:
        die("the JSON has a %s placeholder from `show --raw`; that action can't be rebuilt" % BINARY)
    problems = check(actions)
    if problems:
        die("not built:\n  " + "\n  ".join(problems))
    if "/" in args.name:
        die("the name becomes a file name, so it can't contain /")
    if Library().by_name(args.name):
        die("a shortcut named %r already exists" % args.name)
    print("signed: " + import_actions(args.name, actions)[0])
    print("The user has to click Add Shortcut in the window now in front.")


def cmd_rename(args):
    if len(args.names) % 2:
        die("rename takes pairs: OLD NEW [OLD NEW ...]")
    lib = Library()
    pairs = [(lib.find(o), n) for o, n in zip(args.names[::2], args.names[1::2])]
    news = [n for _, n in pairs]
    if len(set(news)) < len(news) or len({i for i, _ in pairs}) < len(pairs):
        die("the same shortcut or new name appears twice")
    for n in news:
        if not n.strip() or lib.by_name(n):
            die("new name %r is empty or already taken" % n)
    actions = [{
        "WFWorkflowActionIdentifier": "com.apple.shortcuts.RenameShortcutAction",
        "WFWorkflowActionParameters": {
            "UUID": str(uuid.uuid4()).upper(), "name": new,
            "shortcut": {"identifier": i, "title": {"key": lib.names[i]}, "subtitle": {"key": ""}},
            "AppIntentDescriptor": {"TeamIdentifier": "0000000000", "BundleIdentifier": "com.apple.shortcuts",
                                    "Name": "Shortcuts", "AppIntentIdentifier": "RenameShortcutAction"},
        }} for i, new in pairs]
    # Without this the last renamed shortcut is the output, and macOS asks to allow outputting it.
    actions.append({"WFWorkflowActionIdentifier": "is.workflow.actions.nothing", "WFWorkflowActionParameters": {}})
    helper = "Rename Helper " + time.strftime("%H%M%S")  # unique, so a leftover helper never runs instead
    signed, window = import_actions(helper, actions)
    print("Waiting for the user to click Add Shortcut (%ds)..." % args.wait, flush=True)
    end = time.time() + args.wait
    while not Library().by_name(helper):
        if time.time() > end:
            if window in window_ids():
                window_do(window, "close WIN")
            die("%r was not added in time; nothing was renamed" % helper)
        time.sleep(1)
    os.remove(signed)
    before = window_ids()
    run = subprocess.Popen(["shortcuts", "run", helper], stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, encoding="utf-8")
    end = time.time() + 60
    while True:
        now = Library().names
        left = [(lib.names[i], n) for i, n in pairs if now.get(i) != n]
        if not left or time.time() > end or run.poll() not in (None, 0):
            break
        time.sleep(1)
    err = ""
    if run.poll() is None:
        run.terminate()
    else:
        err = run.stderr.read().strip()
    for i, n in pairs:
        if now.get(i) == n:
            print("%s -> %s" % (lib.names[i], n))
    print("The user can delete %r from the library." % helper, flush=True)
    # Each rename opens that shortcut's editor. Leave alone any window the user opened or already closed.
    for w in window_ids() - before:
        window_do(w, "try\nif (items 2 thru -1 of a) contains (get name of WIN) then close WIN\nend try", *news)
    if left:
        die("not confirmed: %s%s; check `list`, a permission prompt may still be open"
            % (", ".join(o for o, _ in left), " (%s)" % err if err else ""))


def main():
    ap = argparse.ArgumentParser(prog="shortcuts.py", description=__doc__)
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("list", help="every shortcut: folder, steps, automations, callers, id").set_defaults(f=cmd_list)
    p = sub.add_parser("show", help="decode steps and flag broken references")
    p.add_argument("-r", "--recursive", action="store_true", help="also show the shortcuts it calls")
    p.add_argument("--raw", action="store_true", help="the actions as JSON, the format build takes")
    p.add_argument("name", nargs="+")
    p.set_defaults(f=cmd_show)
    p = sub.add_parser("move", help="move shortcuts to a folder, creating it if needed")
    p.add_argument("folder")
    p.add_argument("name", nargs="+")
    p.set_defaults(f=cmd_move)
    p = sub.add_parser("rename", help="rename in bulk; the user clicks Add Shortcut once")
    p.add_argument("--wait", type=int, default=300, help="seconds to wait for that click (default 300)")
    p.add_argument("names", nargs="+", metavar="OLD NEW")
    p.set_defaults(f=cmd_rename)
    p = sub.add_parser("build", help="sign a new shortcut and open its Add Shortcut window")
    p.add_argument("name")
    p.add_argument("file", nargs="?", default="-", help="JSON array of actions (default: stdin)")
    p.set_defaults(f=cmd_build)
    args = ap.parse_args()
    sys.stdout.reconfigure(encoding="utf-8")
    args.f(args)


if __name__ == "__main__":
    main()
