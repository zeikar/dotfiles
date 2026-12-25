#!/usr/bin/env bash
# codex_imagegen.sh — generate ONE image with Codex CLI's image_generation tool.
#
# Usage:
#   codex_imagegen.sh -o <out.png> [-i <ref>]... "<prompt>"
#   codex_imagegen.sh -o <out.png> [-i <ref>]... -f <prompt.txt>   # '-f -' = stdin
#
#   -o  output path; its directory is created if missing
#   -i  reference image attached to the prompt (repeatable)
#   -f  read the prompt from a file instead of the argument
#   CODEX_IMAGE_MODEL  model slug (default gpt-6-luna)
#
# Prints the output path on success. The codex transcript goes to a temp log
# whose path is printed on stderr.

set -u -o pipefail
: "${TMPDIR:=/tmp}"

# Account-gated: a slug the plan does not carry returns a 400, not a fallback.
model="${CODEX_IMAGE_MODEL:-gpt-6-luna}"

die() { echo "[error] $*" >&2; exit 1; }
usage() { sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }

out="" prompt_file="" refs=()
while getopts "o:i:f:h" opt; do
  case $opt in
    o) out=$OPTARG ;;
    i) [ -f "$OPTARG" ] || die "reference image not found: $OPTARG"
       refs+=(-i "$OPTARG") ;;
    f) prompt_file=$OPTARG ;;
    *) usage ;;
  esac
done
shift $((OPTIND - 1))

[ -n "$out" ] || usage
[ ! -d "$out" ] && [ "${out%/}" = "$out" ] || die "-o must be a file path, not a directory: $out"
if [ -n "$prompt_file" ]; then
  [ $# -eq 0 ] || die "give the prompt as an argument or with -f, not both"
  if [ "$prompt_file" = - ]; then prompt=$(cat)
  else [ -f "$prompt_file" ] || die "prompt file not found: $prompt_file"; prompt=$(cat "$prompt_file")
  fi
else
  [ $# -eq 1 ] || usage
  prompt=$1
fi
[ -n "$prompt" ] || die "empty prompt"

command -v codex >/dev/null 2>&1 || die "codex CLI not found in PATH"
codex login status >/dev/null 2>&1 || die "codex not logged in — run: codex login"

mkdir -p "$(dirname "$out")" || die "cannot create output dir for $out"
log=$(mktemp "${TMPDIR%/}/codex-imagegen.XXXXXX") || die "mktemp failed"
echo "[log] $log" >&2

ref_note=""
[ ${#refs[@]} -gt 0 ] && ref_note=" The attached images are references: use them as the description says, and generate a new image rather than editing them."

# codex is NOT asked to save the file: it writes every generation to
# ~/.codex/generated_images/<session id>/ anyway, and copying from there
# ourselves avoids its own cp step (which has mistyped that path on real runs).
#
# --cd into an empty temp dir + project_doc_max_bytes=0: otherwise codex
# injects the enclosing repo's AGENTS.md/README — measured 19k tokens on one
# image. model_reasoning_effort=medium: pinned so a global config that raised
# effort doesn't carry into image jobs. </dev/null: with stdin open and not a
# tty (any backgrounded call), codex waits on "Reading additional input from
# stdin..." forever. timeout 600: a stuck session otherwise holds the caller
# (and a batch slot) indefinitely. --foreground: without it timeout moves codex
# into its own process group, so stopping the caller would leave codex running.
# Long form because GNU timeout before coreutils 9.6 (Ubuntu 24.04) has no -f.
#
# "Exactly once ... do not call it again to return the picture": a model that
# calls the tool a second time to "hand over" its picture draws a different one
# from a throwaway prompt, so the instruction forbids it and the FIRST file is
# kept below.
work=$(mktemp -d "${TMPDIR%/}/codex-imagegen-cwd.XXXXXX") || die "mktemp failed"
trap 'rm -rf "$work"' EXIT
timeout --foreground 600 codex exec \
  --sandbox read-only \
  --skip-git-repo-check \
  -c project_doc_max_bytes=0 \
  -c model_reasoning_effort=medium \
  -m "$model" \
  ${refs[@]+"${refs[@]}"} \
  --cd "$work" \
  -- \
  "Use the image generation tool exactly once to create the image described below.$ref_note Do not retry or make variations, even if the result is imperfect. Do not run shell commands, save files, or call the image tool again to show or return the picture: the result of your one call is collected automatically. Reply with only: DONE

Description:
$prompt" \
  </dev/null >"$log" 2>&1
rc=$?

sid=$(sed -n 's/^session id: //p' "$log" | head -1)
img="" n=0
if [ -n "$sid" ]; then
  # Oldest first: see the "exactly once" note above.
  img=$(ls -tr "$HOME/.codex/generated_images/$sid"/* 2>/dev/null | head -1)
  n=$(ls "$HOME/.codex/generated_images/$sid" 2>/dev/null | wc -l | tr -d ' ')
fi

if [ -z "$img" ] || [ ! -s "$img" ]; then
  [ $rc -ne 124 ] || die "codex timed out after 600s — see $log"
  # Only after no image: the log echoes the prompt, which may itself mention
  # a usage limit (a quota banner in a mockup).
  limit=$(grep -m1 "You've hit your usage limit" "$log")
  [ -z "$limit" ] || die "codex usage limit hit — $limit"
  [ -n "$sid" ] || die "codex exited $rc without starting a session — see $log"
  die "no image generated (codex rc=$rc) — see $log"
fi

[ "$n" -le 1 ] || echo "[note] codex generated $n images; kept the first" >&2
cp "$img" "$out" || die "copy failed: $img -> $out"
echo "$out"
