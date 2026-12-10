#!/usr/bin/env bash
# imagegen_batch.sh
#
# Approach inspired by https://github.com/revfactory/skills (codex-image);
# independently reimplemented.
#
# Generate N images by running codex_imagegen.sh (or agy_imagegen.sh) up to
# MAX_PARALLEL at a time, in sequential batches once that many are in flight.
#
# Usage:
#   imagegen_batch.sh [-i <ref>]... <work_dir> "<prompt>::<out.png>" [...]
#
#   -i  reference image attached to EVERY job (repeatable) — the A/B mockup
#       case, where each variant starts from the same current-screen screenshot
#
# Outputs land in <work_dir>/. CODEX_IMAGE_MODEL is passed through.
# IMAGE_ENGINE=agy draws with agy_imagegen.sh (Gemini) instead of codex.

set -u -o pipefail

case "${IMAGE_ENGINE:-codex}" in
  codex) readonly MAX_PARALLEL=5 ;;
  # One at a time: agy's image quota is a handful a week, so a parallel batch
  # could spend it all before the first result is seen.
  agy) readonly MAX_PARALLEL=1 ;;
  *) echo "[error] IMAGE_ENGINE must be codex or agy, not: $IMAGE_ENGINE" >&2; exit 2 ;;
esac
readonly GEN="$(cd "$(dirname "$0")" && pwd)/${IMAGE_ENGINE:-codex}_imagegen.sh"

die() { echo "[error] $*" >&2; exit 1; }
usage() { sed -n '10,17p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }

refs=()
while getopts "i:h" opt; do
  case $opt in
    i) [ -f "$OPTARG" ] || die "reference image not found: $OPTARG"
       refs+=(-i "$OPTARG") ;;
    *) usage ;;
  esac
done
shift $((OPTIND - 1))

[ $# -ge 2 ] || usage
work_dir=$1; shift
[ -d "$work_dir" ] || die "work_dir not found: $work_dir"
work_dir=$(cd "$work_dir" && pwd)

# Parse "<prompt>::<output>" items, rejecting malformed or duplicate outputs.
prompts=() outputs=()
for item in "$@"; do
  case "$item" in
    *"::"*) ;;
    *) die "item missing '::' separator: $item" ;;
  esac
  prompt=${item%%::*}
  output=${item#*::}
  [ -n "$prompt" ] && [ -n "$output" ] || die "empty prompt or output: $item"
  for seen in ${outputs[@]+"${outputs[@]}"}; do
    [ "$seen" = "$output" ] && die "duplicate output filename: $output"
  done
  prompts+=("$prompt")
  outputs+=("$output")
done

total=${#prompts[@]}
echo "[info] work_dir: $work_dir — $total jobs, up to $MAX_PARALLEL at once"

run_one() {
  local idx=$1 prompt=$2 output=$3 msg
  if msg=$("$GEN" -o "$work_dir/$output" ${refs[@]+"${refs[@]}"} -- "$prompt" 2>&1); then
    echo "  [ok]   #$idx  $output $(echo "$msg" | sed -n 's/^\[note\] //p')"
  else
    echo "  [fail] #$idx  $output — $(echo "$msg" | tail -1)"
    return 1
  fi
}

start=$(date +%s) failed=0 i=0
while [ $i -lt $total ]; do
  end=$(( i + MAX_PARALLEL )); [ $end -gt $total ] && end=$total
  pids=()
  for (( j = i; j < end; j++ )); do
    run_one "$(( j + 1 ))" "${prompts[$j]}" "${outputs[$j]}" &
    pids+=($!)
  done
  for pid in "${pids[@]}"; do wait "$pid" || failed=$(( failed + 1 )); done
  i=$end
done

echo "[done] $(( $(date +%s) - start ))s, $failed of $total failed — outputs in $work_dir"
[ $failed -eq 0 ]
