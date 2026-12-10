# Auditing Claude Code auto-memory

Auto-memory (`~/.claude/projects/<project>/memory/`) stays on one machine, and its
index loads into every session. AGENTS.md §6 says what may stay there. This is the
procedure for moving everything else out of a project's memory. It was settled on
the iki pilot (2026-12).

## Verdict per memory file

Split a file whose parts go to different places.

- **Delete**: shipped or finished work (cite the commit or doc), anything the repo
  already records (cite file:line), stale claims, and declined ideas.
- **Repo instructions**: durable agent-facing rules. Keep the instruction file
  (CLAUDE.md / AGENTS.md; check whether one is a symlink to the other) to rules
  needed in most sessions, since it loads every time. Everything else goes to an
  on-demand doc (design doc, CONTRIBUTING, a skill file), and the instruction file
  or skill must point to it. Report how many words the instruction file gains.
- **Repo docs**: human-facing facts → README / docs.
- **Open backlog**: one memory file, `<project>-open-backlog.md`, for the user to
  triage in that repo. Not a ROADMAP, not issues.
- **Keep**: private notes (people, employers, accounts, analytics, strategy,
  competitors, billing) and machine-local facts, merged into as few files as
  possible (one `<project>-local-scratch.md` for machine-local facts).
- **Global**: only a genuinely cross-project rule that's missing from dotfiles.
  The user keeps the global files compact and has declined most such proposals,
  so propose one only rarely, and ask first.
- **Ask**: anything that needs the user's call.

## Checks

- `gh repo view --json visibility,owner`: if the repo is public, nothing private
  goes into it. If the user doesn't own it, ask before editing.
- Verify each claim against the code and the git log. Memory goes stale as the
  repo moves on, so re-check files modified after the audit before you apply it.

## Steps

1. Classify the files read-only and write a plan: memory actions, exact repo
   text with insertion points, and ask items.
2. Get the user's decisions, then apply the repo edits. Review, commit, and watch
   CI.
3. Delete the memory files only after the repo commit lands, then rewrite
   `MEMORY.md`.

The audit is token-heavy (the iki pilot took about 300k tokens for 42 files), so
run it one project at a time, when that project's memory gets in the way.
