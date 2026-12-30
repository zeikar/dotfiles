# macOS Dotfiles + Claude Code Config

macOS dotfiles managed with GNU Stow. Most of it is my **Claude Code** setup —
`CLAUDE.md`, `settings.json`, custom skills, and subagents — plus the usual
zsh, Brewfile, and macOS defaults.

## What is tracked

- `claude/` for Claude Code global configuration (`CLAUDE.md`, `settings.json`, `statusline.sh`, `session-title.sh`, `skills/`, `agents/`)
- `codex/` for Codex CLI configuration (`AGENTS.md` — the shared global guidelines, which Claude's `CLAUDE.md` imports)
- `cloud/` for Claude Code cloud sessions (`setup.sh`, `rules.md`); not stowed
- `zsh/` for shell configuration
- `git/` for the global git config (`.gitconfig`)
- `vscode/` keeps the last VS Code settings for reference; VS Code is uninstalled and
  `install.sh` doesn't stow it
- `Brewfile` for package reproducibility
- `macos-defaults.sh` for common macOS preferences, including default apps by
  file extension (`default-apps.swift`)

Machine-specific secrets stay outside the repo:

- `~/.zshrc.local`

## Use the skills without the dotfiles

The repo is also a Claude Code plugin marketplace, so you can install single skills
or agents without stowing anything:

```text
/plugin marketplace add zeikar/dotfiles
/plugin install shortcuts@zeikar-dotfiles
```

| Plugin | What it is | Needs |
|---|---|---|
| `shortcuts` | Read, tidy and build Apple Shortcuts | macOS |
| `image-gen` | Images through Codex CLI or Gemini (`agy`), batch and parallel | `codex` logged in, or `agy` |
| `sound-gen` | Sound effects, ambience and instrumental music through Codex CLI | `codex` logged in on a paid ChatGPT plan, `jq`; `ffmpeg` for anything but WAV |
| `visual-review` | Playwright-driven critique of rendered UI | Playwright MCP |
| `ui-critics` | `aesthetic-critic` and `usability-critic` subagents, for after `visual-review` | Playwright MCP (`usability-critic`) |
| `chrome` | Drive your logged-in Chrome through AppleScript, with a script for YouTube uploads | macOS, Chrome's *Allow JavaScript from Apple Events*; for YouTube, ffmpeg and Studio in Korean |
| `korean-polish` | Korean that reads as written by a person; rules tuned to my own corrections | — |

`new-session` stays out: it only opens sessions in my own agent app.

## Prerequisites

Required:

```bash
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
brew install stow
```

Optional but recommended:

```bash
brew bundle --file Brewfile

sh -c "$(curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh)"
```

The shell config is defensive now, so missing optional tools will not break shell startup.

## Install

```bash
./install.sh
source ~/.zshrc
```

What `install.sh` does:

- stows tracked packages into `$HOME`
- detects recursive conflicts before linking
- backs up replaced files to `~/.dotfiles-backups/<timestamp>/`
- creates `~/.zshrc.local` when missing

## Restore packages

Install packages from the tracked Homebrew bundle:

```bash
brew bundle --file Brewfile
```

## Apply macOS preferences

Review the script first, then run it manually if you want those defaults:

```bash
chmod +x macos-defaults.sh
./macos-defaults.sh
```

The last step sets default apps. macOS asks you to confirm each file type that
changes, up to fourteen on a fresh Mac; the step stops if a dialog goes unanswered for
60 seconds. Apps missing from the Mac, such as GarageBand before it is installed
from the App Store, are skipped with a warning.

## Claude Code cloud sessions

Cloud sessions start on a fresh VM without anything from `~`. Paste this into the
environment's **Setup script** at [claude.ai/code](https://claude.ai/code):

```bash
#!/bin/bash
set -o pipefail
curl -fsSL --retry 3 https://raw.githubusercontent.com/zeikar/dotfiles/main/cloud/setup.sh | bash
```

`cloud/setup.sh` sets the git identity and installs the global guidelines,
`cloud/rules.md` and Codex CLI. The default **Limited** network access covers its
downloads; the environment caches the result for about two days, so a pushed
change shows up in new sessions after that, or right away if you edit the setup script.
Plugins come from [claude.ai/customize/plugins](https://claude.ai/customize/plugins), not this script.

To use `image-gen` and `sound-gen` there:

- Add this repo as a marketplace on that page and enable them.
- Set the environment's network access to **Full**, or stay on **Limited** and allow
  `auth.openai.com`, `chatgpt.com` and `*.oaiusercontent.com` (sound downloads).
- Turn on device code login in ChatGPT's security settings. Claude then hands you a
  link and a code when it first needs one; each new VM needs its own login.

## Local-only files

Example `~/.zshrc.local`:

```bash
export GITHUB_TOKEN="your_token_here"
export OPENAI_API_KEY="your_key_here"
```

## Structure

```text
dotfiles/
├── .claude-plugin/
│   └── marketplace.json  # publishes the skills and agents as installable plugins
├── Brewfile
├── CLAUDE.md          # editing notes for coding agents working on this repo
├── LICENSE
├── claude/
│   └── .claude/
│       ├── CLAUDE.md            # imports ~/.codex/AGENTS.md + Claude-only delegation section
│       ├── settings.json
│       ├── statusline.sh        # custom 3-line status line (context + Claude/Codex rate-limit table)
│       ├── session-title.sh     # hook: names sessions "[<repo>] <auto-generated title>"
│       ├── agents/
│       │   ├── aesthetic-critic.md   # taste/craft critique of already-captured UI screenshots
│       │   └── usability-critic.md   # task-scenario usability critique (drives the browser itself)
│       └── skills/
│           ├── chrome/               # drives the user's logged-in Chrome via AppleScript (scripts/chrome.sh, scripts/youtube.py)
│           ├── image-gen/            # image generation via codex or agy (Gemini), single/batch/parallel
│           ├── korean-polish/        # writes and polishes Korean the user posts so it reads human (rules.md; projects add their own)
│           ├── new-session/          # /new-session only: opens a new vaquita session (e.g. while on Remote Control)
│           ├── shortcuts/            # reads, tidies and builds Apple Shortcuts (scripts/shortcuts.py)
│           ├── sound-gen/            # sound effects, ambience and instrumental music via codex's Sound plugin
│           └── visual-review/        # Playwright MCP rendering critique (reads per-repo visual-review-app companion)
├── cloud/             # Claude Code cloud sessions (not stowed)
│   ├── rules.md       # cloud-only rules, appended to the global CLAUDE.md
│   └── setup.sh       # environment setup script, fetched from main
├── codex/
│   └── .codex/
│       └── AGENTS.md  # shared global guidelines (Codex reads it directly, Claude imports it)
├── default-apps.swift # default app per file extension, run by macos-defaults.sh
├── docs/
│   ├── assets/        # social-preview.jpg, rendered from src/hero.html by src/render.sh
│   ├── claude-code.md # what Claude Code writes into this repo, and what to do with it
│   └── memory-audit.md # how to move a project's auto-memory into its repo (verdicts, checks)
├── git/
│   └── .gitconfig
├── install.sh
├── macos-defaults.sh
├── vscode/            # archived VS Code settings (not stowed)
│   ├── keybindings.json
│   └── settings.json
├── zsh/
│   ├── .zshrc
│   └── .zshrc.local.example
└── README.md
```
