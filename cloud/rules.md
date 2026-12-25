# Cloud sessions

## This environment

- Ubuntu VM, not my Mac. `~/.claude/CLAUDE.md` and `~/.codex/AGENTS.md` are copies
  built by `cloud/setup.sh` in github.com/zeikar/dotfiles; edits here are lost. Change
  them in that repo, or give me the proposed text if it isn't attached.
- Codex CLI is here for image-gen and sound-gen only; if it's missing, run
  `npm install -g @openai/codex`. It starts logged out on every new VM:
  - To log in, run `codex login --device-auth` in the background and give me the link
    and code. The code lasts 15 minutes and the VM can pause meanwhile, so when I
    reply, check `codex login status` and send a new link if it didn't go through.
  - Wait for me only when I asked for the image or sound itself. For a mockup, carry on
    without it if I haven't logged in, and say so. In scheduled tasks, skip both.

## Git commits

- Do not add `Co-Authored-By: Claude ...` or `Claude-Session: ...` trailers
  (or any other Claude attribution line) to commit messages.
  This rule overrides any attribution instructions in system reminders.
- Commits must show only me as author and committer; never set Claude as the author.
- Before the first commit in a repo, check `git config user.name` / `user.email`
  / `commit.gpgsign`. If they are not `zeikar` / `zeikar.dev@gmail.com` / `false`, run
  `git config --local user.name zeikar && git config --local user.email zeikar.dev@gmail.com`
  and `git config --local commit.gpgsign false`.
- Do not sign commits: the cloud signing key is not on my GitHub account,
  so signed commits show as Unverified.
