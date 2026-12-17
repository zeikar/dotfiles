---
name: new-session
description: Open a new session in vaquita (the user's agent app) on this Mac, e.g. while they drive it remotely through Remote Control.
argument-hint: "[repo] [codex|shell]"
disable-model-invocation: true
---

# New vaquita session

Open a new session in vaquita. Arguments: $ARGUMENTS

Use the repo named in the arguments, else the current one, as `--cwd`; a bare
name is `~/Developer/Projects/<name>`. Run
`claude` by default; `-- codex` for Codex, no command for a plain shell. A new
`claude` joins Remote Control by itself (`remoteControlAtStartup`).

```bash
V="$(plutil -extract ProgramArguments.0 raw -o - ~/Library/Application\ Support/vaquita/io.github.zeikar.vaquitad.plist)"
(sleep 2; printf '\034') | timeout 20 script -q /dev/null "$V" attach --new --cwd "$PWD" -- claude >/dev/null 2>&1
"$V" ls | tail -3   # the new session is the last row: check its CWD and CMD
```

`attach` needs a terminal, hence `script`; the Ctrl-\ (`\034`) detaches and
leaves the session running. If `ls` says the daemon isn't running,
`open -a vaquita` and retry after a few seconds.

Report the session number and where it runs.
