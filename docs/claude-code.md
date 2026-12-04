# What Claude Code writes into this repo

`~/.claude/settings.json` and `~/.claude/skills` are stow links into this repo, so
some Claude Code actions show up here as diffs. What to do with each:

## `"model"` in settings.json

`/model` writes the chosen model into `claude/.claude/settings.json`. The model is
pinned to `opus`, the default on every machine using these dotfiles. A diff on that
key means `/model` picked something else: commit it only to change the default
everywhere, otherwise restore the line.

## Plugin commands run from `~`

For a session in `~`, the *project* settings file is `~/.claude/settings.json`, the
same repo file as user settings. So `claude plugin install/uninstall -s project` run
from `~` edits its `enabledPlugins`: uninstalling a project-scope copy drops the line
and disables the user-scope copy with it. Install and uninstall at user scope; if a
project-scope command already ran, restore `enabledPlugins` from git.

## claude.ai skill sync: `skills/synced/`, `skills/.trash/`

`settings.json` sets `"syncClaudeAiSkills": false`, so every machine using these
dotfiles opts out: at the next start Claude Code moves already-synced skills to
`~/.claude/skills/.trash/` and stops loading them. Both dirs are gitignored: an
account-specific cache, and `docx`/`pdf`/`pptx`/`xlsx` in it are proprietary-licensed.

If sync is turned back on (Claude Code 2.1.277+, signed in with a claude.ai account):

- It downloads the account's skills into `~/.claude/skills/synced/<org>_<account>/`,
  re-syncs about every 10 minutes, and moves removed skills to `.trash/`.
- `docx`, `pdf`, `pptx` and `xlsx` always sync; the rest follow the skill toggles in
  claude.ai settings.
- Don't delete files in `synced/` by hand; the next sync brings them back.
