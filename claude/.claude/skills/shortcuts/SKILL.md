---
name: shortcuts
description: "Read, review, tidy and build the user's Apple Shortcuts on macOS: list them with their folders and automations, decode a shortcut's steps, find broken references, move and rename in bulk, or create a new signed shortcut. Use when the user mentions Apple Shortcuts (단축어) or an iPhone personal automation, e.g. \"review my shortcut\", \"단축어 정리해줘\", \"make a shortcut that ...\". Not for keyboard shortcuts."
---

# Apple Shortcuts

`scripts/shortcuts.py` works on the Mac's Shortcuts library, which iCloud syncs with the iPhone. Use it instead of hand-writing SQL, AppleScript or plists.

```bash
S=~/.claude/skills/shortcuts/scripts/shortcuts.py
$S list                           # TSV: folder, name, steps, automations, called by, id
$S show -r "Morning"              # decoded steps, with the shortcuts it calls; `!` lines are broken references
$S show --raw "Morning"           # the actions as JSON, the format `build` takes
$S move Music "Evening Mix"       # creates the folder if needed
$S rename "Old" "New" "Old 2" "New 2"   # run in the background: waits for the user's click
$S build "Evening Mix" actions.json     # or JSON on stdin
open "shortcuts://open-shortcut?name=Evening%20Mix"   # open the editor for the user
```

A name argument can also be an id from `list`. Quote names exactly: trailing spaces and curly apostrophes are common.

## What can't be scripted

- **Adding a shortcut needs the user's click** on Add Shortcut. `build` and `rename` bring that window to the front, because it opens behind the main one. Tell the user it's there. `rename` then runs a one-time helper and checks the result; the user deletes the helper afterwards.
- **Editing an existing shortcut's steps, icon or colour.** The Change Shortcut Icon action only opens the icon editor. Open the shortcut with the URL above, say exactly what to click, then confirm with `show`.
- **Don't rebuild a shortcut to change it.** The copy gets a new id, so automations and the shortcuts that call the old one keep pointing at the old one. Renaming and moving keep the id, so those links survive. A rename does break whatever uses the name: a Siri phrase, a `shortcuts run` script, a `shortcuts://run-shortcut?name=` link.
- **Never write to `Shortcuts.sqlite`.** It syncs through iCloud.
- Clicking through the app with System Events needs Accessibility permission, which lets the terminal control every app. Don't propose it for a few clicks.

## Reading and reviewing

- `show` labels a variable by the step it points to. Trust the step number, not the label: a label can be stale ("End Date" on a step that gets the location).
- `!` on an input the called shortcut never reads is harmless. Check before calling it a bug.
- `list` shows only the automation's type, not its place, app or time, nor whether it is on. Automations in the Home app aren't in this library at all. So "no automation and no caller" may still be a shortcut the user taps or asks Siri for: ask, don't call it unused.
- Look for: personal data sent to an AI action (street address, calendar), a network or AI step whose failure stops everything after it, and a device setting (volume, playback destination) that is changed and left that way.
- Steps can hold addresses, device ids and prompts. Don't copy them into a repo, a commit or a web search.

## Building

Take action ids and parameters from a shortcut that already uses them (`show --raw`). For anything else, look it up in [viticci/shortcuts-playground-plugin](https://github.com/viticci/shortcuts-playground-plugin) (MIT), cloned outside this repo; don't guess:

```bash
C=~/.cache/shortcuts-playground
[ -d $C ] || git clone -q --depth 1 https://github.com/viticci/shortcuts-playground-plugin $C   # git -C $C pull to update
R=$C/claude/skills/shortcuts-playground
python3 -c 'import json,sys; [print(k, "|", t["displayName"], "|", [(p["key"], p.get("typePythonName")) for p in t["parameters"]]) for k,t in json.load(open(sys.argv[1]))["tools"].items() if sys.argv[2].lower() in (k+" "+t["displayName"]).lower()]' \
  $R/data/toolkit-v78-first-party-parameter-keys.json weather    # Apple actions matching a word, with their parameters
```

In `$R`: `FILTERS.md` (Find actions, operator codes), `CONTROL_FLOW.md` (If, Repeat, Menu), `VARIABLES.md` and `PARAMETER_TYPES.md` (how values are written), `ACTIONS.md`, `THIRD_PARTY_ACTIONS.md`. Grep them; they are large. Use them as reference only: the plugin isn't installed, so ignore its own build, sign and output-folder steps. Its examples are XML, while `build` takes the same structure as JSON.

`build` refuses references to steps or variables that don't exist, but it can't tell whether an action id or parameter is right.

- Give a step a `UUID` (uppercase) and refer to its output with
  `{"Value": {"OutputUUID": "<UUID>", "OutputName": "Text", "Type": "ActionOutput"}, "WFSerializationType": "WFTextTokenAttachment"}`.
  Inside text, put U+FFFC where the value goes and list it in `attachmentsByRange` as `"{<position>, 1}"`, counting UTF-16 units, with `WFTextTokenString`. Write that character with `chr(0xFFFC)` from a script.
- An If block is three `is.workflow.actions.conditional` actions sharing a `GroupingIdentifier`, with `WFControlFlowMode` 0 (if), 1 (otherwise), 2 (end). `WFCondition`: 4 is, 3 is at least, 101 has no value. Comparing numbers needs a Number step first, since a formatted date is text.
- `show` and `build` cover the actions only, not the shortcut's input settings. For a share sheet shortcut, have the user turn on Show in Share Sheet in the editor after adding it.
- In a Find filter, the date `Operator` is 1000 in the next, 1001 in the last, 1002 today, with `Unit` 16 for days.
- A wrong code imports without complaint and reads as a different condition. After the user adds it, open the editor and look at it:
  `screencapture -x -o -l "$(osascript -e 'tell application "Shortcuts" to get id of first window whose name is "Evening Mix"')" "$(mktemp -d)/editor.png"`
  (needs Screen Recording permission; delete the picture afterwards, since it can show addresses and prompts).
- A playback destination (HomePod, AirPods) has to be picked by the user on the iPhone. Leave `setplaybackdestination` empty and say so.
- Opening an app or a URL stalls on a locked iPhone, so don't hang it on a time or arrival automation. Put such a step last.
- The signed file can carry the user's Apple account identity. Don't share or commit it.
- The Mac can't show that an iPhone shortcut works. Say what was checked, and ask the user to run it once.
