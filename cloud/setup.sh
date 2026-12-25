#!/bin/bash
# Setup script for Claude Code cloud environments, fetched from main (see README).
# Fetches everything before writing, so a failure exits non-zero without leaving
# half-built instructions.
set -euo pipefail

BASE=https://raw.githubusercontent.com/zeikar/dotfiles/main
fetch() { curl -fsSL --retry 3 "$BASE/$1"; }

git config --global user.name zeikar
git config --global user.email zeikar.dev@gmail.com
git config --global commit.gpgsign false
git config --global tag.gpgsign false

# "This Machine" describes the Mac; rules.md has the cloud counterpart.
agents=$(fetch codex/.codex/AGENTS.md | sed '/^## .*This Machine/,/^## /{/This Machine/d;/^## /!d;}')
claude=$(fetch claude/.claude/CLAUDE.md)
rules=$(fetch cloud/rules.md)

mkdir -p ~/.claude ~/.codex
printf '%s\n' "$agents" > ~/.codex/AGENTS.md
printf '%s\n\n%s\n' "$claude" "$rules" > ~/.claude/CLAUDE.md

# Only image-gen and sound-gen need Codex, so a failed install shouldn't block the session.
npm install -g @openai/codex </dev/null || echo "codex install failed; image-gen and sound-gen won't work" >&2
