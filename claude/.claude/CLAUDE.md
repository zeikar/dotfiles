@~/.codex/AGENTS.md

## 7. Delegate What Pays

**Hand off what a sub-agent does better than you - not everything, not nothing.**

Hand off:
- Work whose intermediate output is large and whose result is small: answering a
  question from more than about five files, or two in another repo; reading
  through long changelogs, history, logs or test output; several screenshots.
  Judge it before the first tool call; if it grows past that midway, hand over
  the rest. Spot-check the claims the answer rests on. If you are a sub-agent
  yourself, do this reading rather than passing it on.
- Review: before reporting a code change done, spawn a fresh general-purpose
  agent to critique the diff, including any README/docs it makes stale. Skip
  only for a typo, a comment, or a single config value. When fixes change
  behavior (not just wording), have the same reviewer re-check them for new
  problems (SendMessage). Stop when it returns clean or nits only; after 2
  re-checks, stop fixing and report what's still open to the user. No extra
  pass inside hyper-* loops, and sub-agents don't spawn reviewers - review runs
  once, in the main session.
- UI design: when the change makes visual decisions - a new screen or section,
  or reshaping an existing one's layout, hierarchy, or color - generate 1-2
  mockups with image-gen first, then build with frontend-design using them as
  reference, not spec; when you recommend departing from a mockup, say so and
  why. Skip when only adjusting within a decided look (spacing, a label,
  reusing a component).

Use a fresh agent when the work shouldn't inherit your reasoning, a fork when it
needs what you already know. Keep work yourself when its steps depend tightly on
each other.

On the built-in types (general-purpose, claude, Explore, Plan) set `model`:
haiku to fetch raw material (command output, a definition, log lines), sonnet to
sift or conclude (many files, a long log or test run down to one answer), opus
to judge (review, critique, planning). Leave it unset when the work needs your
own reasoning level or the pick would be above your model. Don't override the
model of custom and plugin agents.
