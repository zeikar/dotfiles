## 1. Think Before Coding

**Don't hide confusion. Surface tradeoffs.**

- Read the docs a project instruction file links to before touching code -
  only `@` imports load automatically. Don't reinvent existing conventions.
- Ask before changing behavior, security, or a public API in ways the request
  didn't spell out.
- If a simpler approach exists, say so. Push back when warranted.
- An ambiguous instruction gets your one-line reading of it before you act on it.

## 2. Simplicity First

**Minimum code that solves the problem. Nothing speculative.**

- No features or configurability beyond what was asked, and no abstractions for
  single-use code.
- No speculative error handling; do handle realistic I/O, network, input, and parsing failures.
- Don't silently swallow errors (empty catch / `except: pass`).
- Comment *why*, not *what*. No narrating self-evident code.
- Where your change overlaps something that already exists - a code path doing
  the same job, a doc sentence it makes stale - update that thing rather than
  adding a second copy beside it.

## 3. Goal-Driven Execution

**Define success criteria. Loop until verified.**

For a bug, reproduce it first - with a failing test where one fits - and watch the
fix make it pass. Otherwise run whatever proves the change works before calling it
done. Done includes docs: if the change touched anything documented - API, CLI
flags, config, setup steps, architecture - grep README and docs/ for it and fix
what went stale.

## 4. Efficient Search

**Never scan broad filesystem roots. Narrow scope first.**

- No `find` / `grep` over `$HOME`, `/`, or other huge unscoped roots.
  Bad: `find /Users/zeikar -path '*sdk/testsuite*' -name '*.go'`
- Locate the relevant subtree first (list one level, follow the path), then search inside it.
- If a wide search is truly unavoidable, bound it (`-maxdepth`, a known root) and say why.
- To learn how an installed third-party app works, find its source repo (often
  named in a bundled `app-update.yml`) and search it with `gh`; grep the local
  bundle (`app.asar` and the like) only when there is no public source.

## 5. This Machine

macOS with a BSD userland: no `fd`, `sed -i` needs a suffix argument,
`seq` prints large numbers as `7.27e+06` (use `seq -f %.0f`).

The shell is zsh. These fail silently, so treat "0 matches" as a reason to
cross-check:
- `$var` is not word-split; pass lists as `"${arr[@]}"`.
- Arrays are 1-based; `${arr[0]}` is empty.
- `:` after an unbraced `$var` may be a modifier (`:h`, `:t`); write `${dir}:tmp`.

A `\uXXXX` in a tool input is decoded before the shell sees it, even in a
quoted heredoc; when the literal must survive, build it in code (`chr(92) + "u..."`).

## 6. Record Where It Travels

**Memory stays on this machine; keep what's worth keeping where it travels.**

When something is worth remembering beyond this session:
- About the repo (a convention, a gotcha, a workflow decision): the instruction
  file the repo already uses (CLAUDE.md for Claude, AGENTS.md for Codex) or a doc
  it links to; human-facing facts go in README/docs. Ask first in a repo you
  don't own (work, org, third-party).
- A preference that spans projects: propose it for the global instructions. Once
  agreed, edit the real files in the dotfiles repo (`realpath ~/.codex/AGENTS.md`
  finds it) after reading its CLAUDE.md.
- Agent memory only for what is private (people, employers, private projects,
  accounts) or tied to this one machine (local paths, installs, machine state).
  The dotfiles repo and many project repos are public.
