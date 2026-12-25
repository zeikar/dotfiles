#!/usr/bin/env bash
# codex_soundgen.sh — generate ONE audio clip with Codex's Sound plugin
# (sound effect, ambience or instrumental music).
#
# Usage:
#   codex_soundgen.sh -o <out.wav> -d <seconds> [-t <section>]... [-s <seed>] "<prompt>"
#   codex_soundgen.sh -o <out.wav> -d <seconds> [-t <section>]... [-s <seed>] -f <prompt.txt>
#                                                          # '-f -' = stdin
#   codex_soundgen.sh -o <out.wav> -r <task id>    # fetch a finished clip again
#
#   -o  output path; its directory is created if missing. .wav is the
#       original; .mp3, .m4a, .opus and .flac are converted with ffmpeg
#   -d  clip length in seconds, 0.1 steps, up to 180
#   -t  timed section "<start>-<end>=<what happens>", in seconds (repeatable, in
#       order, no overlaps): "15-50=drums and bass join the piano"
#   -s  integer seed; reuse it when revising a prompt to stay near the last take
#   -f  read the prompt from a file instead of the argument
#   -r  save the clip of an earlier run instead of generating one
#   CODEX_SOUND_MODEL  model slug (default gpt-6-luna)
#
# Prints the output path on success. The codex event log goes to a temp file
# whose path is printed on stderr.

set -u -o pipefail
: "${TMPDIR:=/tmp}"

# Account-gated: a slug the plan does not carry returns a 400, not a fallback.
model="${CODEX_SOUND_MODEL:-gpt-6-luna}"

die() { echo "[error] $*" >&2; exit 1; }
usage() { sed -n '2,23p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }

command -v jq >/dev/null 2>&1 || die "jq not found in PATH"

out="" seconds="" seed="" prompt_file="" task="" sections="[]"
while getopts "o:d:t:s:f:r:h" opt; do
  case $opt in
    o) out=$OPTARG ;;
    d) seconds=$OPTARG ;;
    t) [[ $OPTARG =~ ^([0-9]+(\.[0-9]+)?)-([0-9]+(\.[0-9]+)?)=(.+)$ ]] \
         || die "-t must look like 0-15=solo piano: $OPTARG"
       sections=$(jq -c --arg a "${BASH_REMATCH[1]}" --arg b "${BASH_REMATCH[3]}" --arg d "${BASH_REMATCH[5]}" \
         '. + [{start: ($a | tonumber), end: ($b | tonumber), description: $d}]' <<<"$sections") \
         || die "bad section: $OPTARG" ;;
    s) seed=$OPTARG ;;
    f) prompt_file=$OPTARG ;;
    r) task=$OPTARG ;;
    *) usage ;;
  esac
done
shift $((OPTIND - 1))

[ -n "$out" ] || usage
[ ! -d "$out" ] && [ "${out%/}" = "$out" ] || die "-o must be a file path, not a directory: $out"
# Checked before generating: a name ffmpeg can't write would waste the clip.
case "${out##*/}" in
  ?*.wav) ;;
  ?*.mp3|?*.m4a|?*.opus|?*.flac) command -v ffmpeg >/dev/null 2>&1 || die "ffmpeg is needed for anything but .wav" ;;
  # Homebrew's ffmpeg has no libvorbis and silently writes FLAC into .ogg.
  *) die "-o must end in .wav, .mp3, .m4a, .opus or .flac: $out" ;;
esac

if [ -n "$task" ]; then
  [[ $task =~ ^audiogen_[0-9a-f]+$ ]] || die "not a Sound task id: $task"
  [ $# -eq 0 ] && [ -z "$seconds$seed$prompt_file" ] && [ "$sections" = "[]" ] || die "-r takes only -o"
else
  [ -n "$seconds" ] || usage
  [[ $seconds =~ ^[0-9]{1,3}(\.[0-9])?$ ]] && jq -en "$seconds > 0 and $seconds <= 180" >/dev/null \
    || die "-d must be 0.1 to 180 seconds in 0.1 steps: $seconds"
  jq -e --argjson n "$seconds" 'all(.[]; .start < .end and .end <= $n)
    and ([.[:-1], .[1:]] | transpose | all(.[]; .[0].end <= .[1].start))' <<<"$sections" >/dev/null \
    || die "-t sections must be in order, not overlap, and end within -d $seconds"
  [[ $seed =~ ^[0-9]{0,15}$ ]] || die "-s must be a non-negative integer (up to 15 digits): $seed"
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
fi

command -v codex >/dev/null 2>&1 || die "codex CLI not found in PATH"
codex login status >/dev/null 2>&1 || die "codex not logged in — run: codex login"

mkdir -p "$(dirname "$out")" && [ -w "$(dirname "$out")" ] || die "cannot write to the output dir of $out"
log=$(mktemp "${TMPDIR%/}/codex-soundgen.XXXXXX") || die "mktemp failed"
echo "[log] $log" >&2
work=$(mktemp -d "${TMPDIR%/}/codex-soundgen-cwd.XXXXXX") || die "mktemp failed"
trap 'rm -rf "$work"' EXIT

if [ -n "$task" ]; then
  request="Call the Sound plugin's get_audio_result tool (connector_openai_audiogen) with task_id \"$task\". Never generate anything."
else
  # Exact arguments rather than a description: left to itself the model rewrites
  # the prompt, and a revised take then differs for reasons the caller can't see.
  args=$(jq -n --arg d "$prompt" --argjson s "$seconds" --arg seed "$seed" --argjson t "$sections" \
    '{seconds: $s, caption: {description: $d}} + (if $t == [] then {} else {sections: $t} end)
     + (if $seed == "" then {} else {seed: ($seed | tonumber)} end)') \
    || die "could not build the request"
  request="Call the Sound plugin's generate_audio tool (connector_openai_audiogen) exactly once with exactly these arguments, unchanged:

$args"
fi

# codex is NOT asked to save the file: `codex exec` has no download tool for
# Sound results. The signed URL is in the --json event, so it is fetched below.
# The other flags are explained in the image-gen skill's codex_imagegen.sh.
timeout --foreground 1000 codex exec --json \
  --sandbox read-only \
  --skip-git-repo-check \
  -c project_doc_max_bytes=0 \
  -c model_reasoning_effort=medium \
  -m "$model" \
  --cd "$work" \
  -- \
  "$request

If the result is pending, poll get_audio_result with its task ID until it finishes. Do not make another take, even if the result is imperfect, errors or is blocked. Do not save, download, convert or review the file: the result is collected automatically. On success reply with only: DONE. Otherwise reply with one line saying what went wrong." \
  </dev/null >"$log" 2>&1
rc=$?

# The log mixes JSON events with plain stderr lines, hence `fromjson?`.
events() { jq -rR "fromjson? | $1" "$log" 2>/dev/null; }

# Every completed Sound call, in order.
results='select(.type == "item.completed") | .item
  | select(.type == "mcp_tool_call" and (.tool | test("generate_audio$|get_audio_result$")))'

finished="$results"' | select(any(.result.content[]?; .mimeType == "audio/wav"))'
task_ids=' | .result.content[]? | select(.type == "text") | .text | scan("audiogen_[0-9a-f]+")'

[ -n "$task" ] || task=$(events "$finished$task_ids" | head -1)
[ -n "$task" ] || task=$(events "$results$task_ids" | head -1)
# Appended to failures where the clip may exist, so it is fetched, not remade.
again="${task:+ — the clip may still exist, fetch it with: $0 -o <out> -r $task}"

link=$(events "$results"' | .result.content[]? | select(.type == "resource_link" and .mimeType == "audio/wav")
  | [.size, ._meta["openai/downloadUrl"]] | @tsv' | head -1)

if [ -z "$link" ]; then
  # The plugin's own verdict first: codex's wording of it varies, and a caller
  # that misses a block may rephrase and retry.
  events "$results"' | .result.structured_content.error.code? // empty' | grep '^moderation_blocked$' >/dev/null \
    && die "blocked by the Sound plugin's moderation; do not rephrase or retry — see $log"
  [ $rc -ne 124 ] || die "codex timed out after 1000s — see $log$again"
  why=$(events '(if .type == "turn.failed" then .error.message
    elif .type == "item.completed" and .item.type == "agent_message" and .item.phase != "commentary" then .item.text
    else empty end) | gsub("\\s+"; " ")' | tail -1)
  # A clip the plugin itself failed is gone; one left pending may still finish.
  [ -z "$(events "$results"' | .result.structured_content.error? // empty | "x"')" ] || again=""
  die "no audio generated (codex rc=$rc): ${why:-no reply} — see $log$again"
fi
# Remarks such as "This recording has a long quiet ending".
events "$finished"' | .result.content[]? | select(.type == "text") | .text | split("\n")[]
  | select(test("\\S") and (test("^(Task|Request) ID:") | not)) | "[note] " + .' | sort -u >&2
takes=$(events "$finished"' | .result.content[]? | select(.mimeType == "audio/wav") | .uri' | sort -u | wc -l | tr -d ' ')
[ "$takes" -le 1 ] || echo "[note] codex generated $takes clips; kept the first" >&2

size=${link%%$'\t'*} url=${link#*$'\t'}
[[ $url =~ ^https://[a-z0-9]+\.oaiusercontent\.com/ ]] || die "unexpected download URL — see $log"

# The URL is a bearer credential: passed on stdin to stay out of `ps`.
wav="$work/clip.wav"
printf 'url = "%s"\n' "$url" | curl -fsS --retry 3 --max-time 120 -o "$wav" -K - || die "download failed$again"
[ "$(wc -c <"$wav" | tr -d ' ')" = "$size" ] || die "incomplete download$again"

case "$out" in
  *.wav) cp "$wav" "$out" ;;
  *.mp3) ffmpeg -v error -y -i "$wav" -c:a libmp3lame -q:a 2 "$out" </dev/null ;;
  *) ffmpeg -v error -y -i "$wav" "$out" </dev/null ;;
esac || die "could not write $out$again"
echo "$out"
