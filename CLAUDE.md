# CLAUDE.md

Dotfiles repo, GNU Stow managed. Human docs: see README.md.

## Editing notes for agents

- `~/.claude/CLAUDE.md` is a **symlink** into this repo. Edit the real
  target `claude/.claude/CLAUDE.md`, never the `$HOME` path (write fails).
- `codex/.codex/AGENTS.md` holds the **shared** global guidelines (§1–6);
  `claude/.claude/CLAUDE.md` imports it (`@~/.codex/AGENTS.md`) and adds only
  Claude-only §7 "Delegate What Pays". Edit shared rules in AGENTS.md. Keep §7
  out of AGENTS.md: Codex reads it as the explicit request its defaults require
  before spawning sub-agents.
- Cloud sessions get these same two files through `cloud/setup.sh`, which fetches them
  from `main`, drops the "This Machine" section by its title, and appends
  `cloud/rules.md` (cloud-only rules). Keep that title, or update the script.
- Stow-managed: edit files inside the repo, not the linked copies in `$HOME`.
- Skills live in `claude/.claude/skills/<name>/`, agents in
  `claude/.claude/agents/<name>.md`. Stow linked both as *whole-dir* symlinks
  (`~/.claude/skills` and `~/.claude/agents` point at this repo) — intended.
  Consequence: anything Claude Code or a skill installer writes into those dirs
  lands inside this repo as an untracked file; review it, then commit or delete.
  (Shape depends on the target: Stow folds per-subdir instead when the `$HOME`
  dir already exists as a real dir.)
- `.claude-plugin/marketplace.json` publishes skills and agents as plugins (README
  lists them). Adding, renaming or removing one: update its entry there and the
  README table. In SKILL.md, reference bundled files as `${CLAUDE_SKILL_DIR}/...`,
  never `~/.claude/skills/...`, which doesn't exist for plugin installs.
- Claude Code itself also writes into this repo (`/model`, `claude plugin` run
  from `~`, claude.ai skill sync). Read `docs/claude-code.md` before running
  `claude plugin` from `~` or committing a diff Claude Code made.
- Don't track machine-local/secret files (`~/.zshrc.local`, auth tokens).
- Keep §7's review and UI-mockup bullets default-on; the user tightened them
  after under-review in real sessions and reverted an earlier softening. Propose
  weakening only with observed over-spawning, not from docs alone.
- When asked to commit, commit on `main` and push; no feature branch or PR unless
  asked (overrides the default branch-first rule). Everything stowed is live from
  the working tree, so a checked-out branch is the live config for every session.
