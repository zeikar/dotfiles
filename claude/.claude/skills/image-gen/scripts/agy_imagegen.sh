#!/usr/bin/env bash
# agy_imagegen.sh — generate ONE image with Antigravity CLI's (agy) image-generator subagent.
#
# Usage:
#   agy_imagegen.sh -o <out.png> [-i <ref>]... "<prompt>"
#   agy_imagegen.sh -o <out.png> [-i <ref>]... -f <prompt.txt>   # '-f -' = stdin
#
#   -o  output path; its directory is created if missing
#   -i  reference image handed to the generator (repeatable)
#   -f  read the prompt from a file instead of the argument
#
# Same interface as codex_imagegen.sh. Prints the output path on success. The
# agy reply goes to a temp log whose path is printed on stderr.

set -u -o pipefail
: "${TMPDIR:=/tmp}"

die() { echo "[error] $*" >&2; exit 1; }
usage() { sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }

out="" prompt_file="" refs=()
while getopts "o:i:f:h" opt; do
  case $opt in
    o) out=$OPTARG ;;
    i) [ -f "$OPTARG" ] || die "reference image not found: $OPTARG"
       refs+=("$OPTARG") ;;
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

command -v agy >/dev/null 2>&1 || die "agy not found in PATH"

mkdir -p "$(dirname "$out")" || die "cannot create output dir for $out"
log=$(mktemp "${TMPDIR%/}/agy-imagegen.XXXXXX") || die "mktemp failed"
echo "[log] $log" >&2

# agy runs in an empty temp dir holding only copies of the references. That
# sets its workspace but does not confine it: --dangerously-skip-permissions
# approves every tool call, file reads and shell commands outside the dir
# included, and --sandbox only restricts the terminal. Headless mode can't
# prompt for the image subagent's permission, so auto-approve is required.
# Keep prompts and references to ones you trust: text inside a screenshot of
# someone else's page reaches a model that can run commands.
work=$(mktemp -d "${TMPDIR%/}/agy-imagegen-cwd.XXXXXX") || die "mktemp failed"
trap 'rm -rf "$work"' EXIT

ref_note="" i=0
for r in ${refs[@]+"${refs[@]}"}; do
  i=$((i + 1))
  base=${r##*/}
  case $base in *.*) name="ref-$i.${base##*.}" ;; *) name="ref-$i" ;; esac
  cp "$r" "$work/$name" || die "copy failed: $r"
  ref_note="$ref_note $name"
done
[ -z "$ref_note" ] || ref_note="
Reference images in the current directory:$ref_note. Look at them first and pass them to the subagent as references; use them as the description says, and generate a new image rather than editing them."

# The generator writes every picture to agy's brain dir for the conversation,
# so the wrapper collects it from there (the id comes from the JSON reply), like
# codex_imagegen.sh does from generated_images/. The agent is told not to save
# or convert anything, which also keeps it from running shell commands.
#
# One call, no edits: a second call draws a different picture, and an edit
# call has happened when only the top-level agent was told. The rule is
# therefore spelled out for the subagent too, and the FIRST picture is kept.
#
# </dev/null and timeout --foreground for the same reasons as in codex_imagegen.sh. No
# --print-timeout: agy's own would fire first and hide the 124 below.
# --disable-slash-commands: prompt text is never expanded as a command or skill.
(cd "$work" && exec timeout --foreground 600 agy -p \
  "Invoke the image-generator subagent exactly once to create the image described below, and include this rule in its brief word for word: call the image generation tool exactly once; do not edit, retry or make variations of the result, even if it is imperfect.$ref_note
Do not save, copy or convert any files and do not run shell commands: the generated image is collected automatically. Reply with only: DONE

Description:
$prompt" \
  --output-format json --disable-slash-commands --sandbox --dangerously-skip-permissions \
  </dev/null >"$log" 2>&1)
rc=$?

conv=$(sed -n 's/.*"conversation_id":"\([^"]*\)".*/\1/p' "$log" | head -1)
brain="$HOME/.gemini/antigravity-cli/brain/$conv"
img="" n=0
if [ -n "$conv" ] && [ -d "$brain" ]; then
  # Oldest first: see the "one call" note above.
  img=$(ls -tr "$brain"/*.jpg "$brain"/*.jpeg "$brain"/*.png "$brain"/*.webp 2>/dev/null | head -1)
  n=$(ls "$brain"/*.jpg "$brain"/*.jpeg "$brain"/*.png "$brain"/*.webp 2>/dev/null | wc -l | tr -d ' ')
fi

if [ -z "$img" ] || [ ! -s "$img" ]; then
  [ $rc -ne 124 ] || die "agy timed out after 600s — see $log"
  grep -q "not eligible" "$log" && die "agy account not verified — run 'agy' once interactively and sign in"
  quota=$(grep -o 'image generation quota exceeded[^`"]*' "$log" | head -1)
  [ -z "$quota" ] || die "agy image quota used up — $quota"
  # A server-side failure (HTTP 500 has come in streaks) says so in the reply.
  err=$(grep -o 'transport error ([A-Za-z]*, HTTP [0-9]*)' "$log" | head -1)
  [ -z "$err" ] || die "agy image call failed: $err — retry later; see $log"
  die "no image generated (agy rc=$rc) — see $log"
fi

[ "$n" -le 1 ] || echo "[note] agy generated $n images; kept the first" >&2
# The generator's file is a JPEG; convert so a .png output really is PNG.
case $out in
  *.png|*.PNG) sips -s format png "$img" --out "$out" >/dev/null 2>&1 || die "convert failed: $img -> $out" ;;
  *) cp "$img" "$out" || die "copy failed: $img -> $out" ;;
esac
echo "$out"
