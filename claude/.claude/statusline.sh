#!/usr/bin/env bash
# Claude Code status line — multi-line rich layout.
#   Line 1: model·effort · context bar+% used/window · dir · git branch/status · worktree · PR · cost · duration
#   Line 2: Claude rate limits (5h/7d + reset)
#   Line 3: Codex rate limits (5h/7d + reset) · reset credits — once fetched
# Lines 2-3 share fixed-width columns so they read as one table.
# Data arrives as JSON on stdin; see https://code.claude.com/docs/en/statusline
# Managed via Stow in dotfiles; symlinked to ~/.claude/statusline.sh.

input=$(cat)

# --- Extract every field in one jq pass ---
# Join with the unit-separator control char (0x1f). A non-whitespace IFS
# preserves empty fields (a whitespace IFS like tab collapses adjacent ones).
IFS=$'\037' read -r \
  MODEL MODELID EFFORT DIR WORKTREE SESSION PCT CTXTOK CTXWIN \
  R5 R5RESET R7 R7RESET COST DURMS PRNUM PRSTATE \
  < <(printf '%s' "$input" | jq -r '
    [ (.model.display_name // "?"),
      (.model.id // ""),
      (.effort.level // ""),
      (.workspace.current_dir // "."),
      (.workspace.git_worktree // ""),
      (.session_id // "nosession"),
      (.context_window.used_percentage // 0 | floor),
      (.context_window.total_input_tokens // 0 | floor),
      (.context_window.context_window_size // 0 | floor),
      (.rate_limits.five_hour.used_percentage  // ""),
      (.rate_limits.five_hour.resets_at        // ""),
      (.rate_limits.seven_day.used_percentage  // ""),
      (.rate_limits.seven_day.resets_at        // ""),
      (.cost.total_cost_usd // 0),
      (.cost.total_duration_ms // 0),
      (.pr.number // ""),
      (.pr.review_state // "")
    ] | map(tostring) | join("")')

# --- Colors ---
R=$'\033[0m'; DIM=$'\033[2m'; B=$'\033[1m'
GREEN=$'\033[32m'; YELLOW=$'\033[33m'; RED=$'\033[31m'
CYAN=$'\033[36m'; BLUE=$'\033[34m'; MAGENTA=$'\033[35m'

# Drop trailing optional segments (cost/duration/PR-state) on narrow terminals.
COLS=${COLUMNS:-120}
WIDE=1; [ "$COLS" -lt 80 ] && WIDE=0

CTX_BAR_W=10   # context bar
RL_BAR_W=8     # rate-limit bars, narrower to keep the two-row table light

# Build a usage bar of the given width from a percentage.
make_bar() { # $1=pct $2=width
  local pct=$1 w=$2 fill rest t b=""
  fill=$((pct * w / 100)); [ "$fill" -gt "$w" ] && fill=$w; [ "$fill" -lt 0 ] && fill=0
  rest=$((w - fill))
  [ "$fill" -gt 0 ] && printf -v t "%${fill}s" && b="${t// /█}"
  [ "$rest" -gt 0 ] && printf -v t "%${rest}s" && b+="${t// /░}"
  printf '%s' "$b"
}

# Each bar keeps its own hue for at-a-glance distinction, but flips to red
# once it crosses its critical threshold.
bar_color() { # $1=pct $2=base_color $3=crit_at
  [ "$1" -ge "$3" ] && { printf '%s' "$RED"; return; }
  printf '%s' "$2"
}

# Compact duration from seconds: 3d2h / 2h5m / 5m / 40s.
fmt_dur() {
  local s=$1 d h m
  [ "$s" -le 0 ] && { printf 'now'; return; }
  d=$((s/86400)); h=$(((s%86400)/3600)); m=$(((s%3600)/60))
  if   [ "$d" -gt 0 ]; then printf '%dd%dh' "$d" "$h"
  elif [ "$h" -gt 0 ]; then printf '%dh%dm' "$h" "$m"
  elif [ "$m" -gt 0 ]; then printf '%dm' "$m"
  else printf '%ds' "$s"; fi
}

# Token count as 950 / 94k / 1M / 1.5M.
fmt_tok() {
  local t
  if   [ "$1" -lt 1000 ];   then printf '%d' "$1"
  elif [ "$1" -lt 999500 ]; then printf '%dk' $((($1 + 500) / 1000))
  else
    t=$((($1 + 50000) / 100000))   # tenths of a million
    if [ $((t % 10)) -eq 0 ]; then printf '%dM' $((t / 10))
    else printf '%d.%dM' $((t / 10)) $((t % 10)); fi
  fi
}

# "500k" / "1M" / "400000" -> tokens; empty for "auto", anything unparsable,
# or below the 100000 minimum Claude Code accepts.
to_tok() {
  printf '%s' "$1" | awk '
    { gsub(/^[ \t]+|[ \t]+$/, ""); n = "" }
    /^[0-9]+(\.[0-9]+)?[kK]$/ { n = $0 * 1000 }
    /^[0-9]+(\.[0-9]+)?[mM]$/ { n = $0 * 1000000 }
    /^[0-9]+$/                { n = $0 + 0 }
    n != "" && n >= 100000    { printf "%d", n }'
}

# used_percentage counts against the auto-compact window, which stdin doesn't
# carry (context_window_size is the model's full window). Approximate Claude
# Code's resolution: env var, then ~/.claude/settings.json per model, then
# global; "auto" is 400K on models whose window is larger. Capped at the model's
# window. Project, local and managed settings aren't read, so a window set there
# shows the wrong denominator (the % stays right).
ctx_window() {
  local w
  w=$(to_tok "$CLAUDE_CODE_AUTO_COMPACT_WINDOW")
  [ -z "$w" ] && w=$(to_tok "$(jq -r --arg m "$MODELID" \
      '.modelSettings[$m].autoCompactWindow // .autoCompactWindow // "auto"' \
      "$HOME/.claude/settings.json" 2>/dev/null)")
  if [ -z "$w" ]; then
    w=$CTXWIN; [ "$w" -gt 400000 ] && w=400000
  fi
  [ "$CTXWIN" -gt 0 ] && [ "$w" -gt "$CTXWIN" ] && w=$CTXWIN
  printf '%s' "$w"
}

# Seconds since a file was last modified; very large if it doesn't exist.
file_age() {
  local m
  m=$(stat -f %m "$1" 2>/dev/null || stat -c %Y "$1" 2>/dev/null || echo 0)
  printf '%s' $(( $(date +%s) - m ))
}

# ============================ LINE 1: identity ============================
line1="${CYAN}${B}${MODEL}${R}"
[ -n "$EFFORT" ] && line1+="${DIM}·${EFFORT}${R}"

# context (cyan; critical at 90%) sits with the model: it is session state,
# not a rate limit
PCT=${PCT%%.*}; [ -z "$PCT" ] && PCT=0
line1+="  ${DIM}ctx${R} $(bar_color "$PCT" "$CYAN" 90)$(make_bar "$PCT" "$CTX_BAR_W")${R} ${PCT}%"
# used/window; skipped until the first API response reports a window size
[ "${CTXWIN:-0}" -gt 0 ] && line1+=" ${DIM}$(fmt_tok "${CTXTOK:-0}")/$(fmt_tok "$(ctx_window)")${R}"

line1+="  📁 ${DIR##*/}"

# --- git (cached per-session to survive frequent refreshes) ---
CACHE="${TMPDIR:-/tmp}/cc-statusline-git-${SESSION}"
if [ "$(file_age "$CACHE")" -gt 3 ]; then
  if git -C "$DIR" rev-parse --git-dir >/dev/null 2>&1; then
    b=$(git -C "$DIR" branch --show-current 2>/dev/null)
    # Detached HEAD (rebase, bisect) has no branch name; show the short SHA.
    [ -z "$b" ] && b=$(git -C "$DIR" rev-parse --short HEAD 2>/dev/null)
    s=$(git -C "$DIR" diff --cached  --numstat 2>/dev/null | grep -c .)
    m=$(git -C "$DIR" diff          --numstat 2>/dev/null | grep -c .)
    u=$(git -C "$DIR" ls-files --others --exclude-standard 2>/dev/null | grep -c .)
    # 0x1f-separated, like the jq pass at the top: a tab IFS would shift the
    # counts left into BRANCH whenever the branch field is empty.
    printf '%s\037%s\037%s\037%s\n' "$b" "$s" "$m" "$u" > "$CACHE"
  else
    printf '\037\037\037\n' > "$CACHE"
  fi
fi
IFS=$'\037' read -r BRANCH STAGED MODIFIED UNTRACKED < "$CACHE"

if [ -n "$BRANCH" ]; then
  line1+="  🌿 ${BRANCH}"
  gs=""
  [ "${STAGED:-0}"    -gt 0 ] && gs+=" ${GREEN}+${STAGED}${R}"
  [ "${MODIFIED:-0}"  -gt 0 ] && gs+=" ${YELLOW}~${MODIFIED}${R}"
  [ "${UNTRACKED:-0}" -gt 0 ] && gs+=" ${DIM}?${UNTRACKED}${R}"
  line1+="$gs"
fi
[ -n "$WORKTREE" ] && line1+="  ${MAGENTA}🌳 ${WORKTREE}${R}"

if [ -n "$PRNUM" ]; then
  line1+="  ${BLUE}🔀 #${PRNUM}${R}"
  if [ "$WIDE" = 1 ] && [ -n "$PRSTATE" ]; then
    case "$PRSTATE" in
      approved)          line1+=" ${GREEN}${PRSTATE}${R}";;
      changes_requested) line1+=" ${RED}${PRSTATE}${R}";;
      *)                 line1+=" ${DIM}${PRSTATE}${R}";;
    esac
  fi
fi

# cost / duration live at the tail of line 1 (wide terminals only)
if [ "$WIDE" = 1 ]; then
  line1+="  💰 ${YELLOW}$(printf '$%.2f' "${COST:-0}")${R} ${DIM}· $(fmt_dur $((DURMS/1000)))${R}"
fi

# ================= LINES 2-3: rate-limit table (Claude, Codex) =================
# One row per provider; 5h cells (magenta) and 7d cells (blue) are fixed width
# so both rows line up in columns. A cell turns red at 80%.
now=$(date +%s)
GAP="   "    # 3 spaces between cells

# "5h ████░░░░  40% ⟳3d1h " — always the same width; blank if the window is
# unknown, so the 7d column stays put. fmt_dur never exceeds 6 chars here.
rate_cell() { # $1=label $2=pct|inf $3=reset_epoch $4=color
  local p
  if [ -z "$2" ]; then printf '%*s' $((RL_BAR_W + 16)) ''; return; fi
  # No limit: an empty bar, ∞ for the percent, and ⟳— for a reset that
  # never comes. Padded by hand: ∞ and — are multibyte, and printf widths
  # count bytes.
  if [ "$2" = inf ]; then
    printf '%s %s%s%s    %s∞%s %s⟳—     %s' "${DIM}$1${R}" "$4" "$(make_bar 0 "$RL_BAR_W")" "$R" "$4" "$R" "$DIM" "$R"
    return
  fi
  p=$(printf '%.0f' "$2")
  printf '%s %s%s%s %3d%%' "${DIM}$1${R}" "$(bar_color "$p" "$4" 80)" "$(make_bar "$p" "$RL_BAR_W")" "$R" "$p"
  if [ -n "$3" ]; then printf ' %s⟳%-6s%s' "$DIM" "$(fmt_dur $(($3 - now)))" "$R"
  else printf '%8s' ''; fi
}

rate_row() { # $1=provider $2=5h_pct $3=5h_reset $4=7d_pct $5=7d_reset
  printf '%s%-6s%s  %s%s%s' "$DIM" "$1" "$R" \
    "$(rate_cell 5h "$2" "$3" "$MAGENTA")" "$GAP" "$(rate_cell 7d "$4" "$5" "$BLUE")"
}

# Claude's limits arrive on stdin — Pro/Max/Ultra only. Verified Ultra
# accounts have no 5h limit, so stdin carries seven_day without five_hour.
# Pro/Max drop five_hour too once its window lapses mid-session, and the
# account profile can't tell Ultra apart (it reads claude_max). So show ∞
# only when no session on this machine has seen a 5h window for a day.
C5_SEEN="${TMPDIR:-/tmp}/cc-statusline-claude-5h-seen"
if [ -n "$R5" ]; then
  touch "$C5_SEEN"
elif [ -n "$R7" ] && [ "$(file_age "$C5_SEEN")" -gt 86400 ]; then
  R5=inf
fi
line2=""
[ -n "$R5$R7" ] && line2=$(rate_row claude "$R5" "$R5RESET" "$R7" "$R7RESET")

# --- Codex row ---
# Read live from `codex app-server` (account/rateLimits/read, the same call
# Orca makes). It costs ~1s over the network, so it runs in the background at
# most every 2 minutes and this line renders from the cached result.
CX_CACHE="${TMPDIR:-/tmp}/cc-statusline-codex"
CX_TTL=120

# Prints "5h% 5h_reset 7d% 7d_reset reset_credits", or nothing. Fields are
# 0x1f-separated for the same reason as the jq pass at the top: a window can
# be absent, and a tab IFS would shift the 7d numbers into the 5h slots.
# Windows are matched by length, not slot: Pro has no 5h limit, so its 7d
# window arrives as `primary` with `secondary` null. The length is optional
# in the schema; without it, fall back to the slot (primary 5h, secondary
# 7d). A 5h slot missing while another window is present means no 5h limit,
# so it prints "inf".
codex_fetch() {
  local out; out=$(mktemp) || return
  # app-server exits on stdin EOF, so hold stdin open until the reply lands.
  # macOS has no `timeout`. `codex` is a Node wrapper that forwards TERM (not
  # ALRM) to the native server, so perl sends TERM once the alarm fires.
  # shellcheck disable=SC2094 # polling the reply file is the point
  { printf '%s\n' \
      '{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"clientInfo":{"name":"statusline","version":"0"}}}' \
      '{"jsonrpc":"2.0","method":"initialized"}' \
      '{"jsonrpc":"2.0","id":1,"method":"account/rateLimits/read"}'
    for _ in $(seq 40); do grep -q '"id":1,' "$out" && break; sleep 0.5; done
  } | perl -e 'defined($p = fork) or die; exec @ARGV unless $p;
               $SIG{ALRM} = sub { kill TERM => $p }; alarm 25; waitpid $p, 0' \
      codex -c approval_policy=never -s read-only -a never app-server >"$out" 2>/dev/null
  jq -r 'select(.id == 1 and .result != null) | .result
    | (.rateLimitsByLimitId.codex // .rateLimits) as $l
    | ([ ($l.primary   | select(. != null) | .windowDurationMins //= 300),
         ($l.secondary | select(. != null) | .windowDurationMins //= 10080) ]) as $w
    | select($w | length > 0)
    | ($w | map(select(.windowDurationMins < 1440)) | first) as $s
    | ($w | map(select(.windowDurationMins >= 1440)) | first) as $g
    | [ (if $s then ($s.usedPercent // "") else "inf" end), ($s.resetsAt // ""),
        ($g.usedPercent // ""), ($g.resetsAt // ""),
        (.rateLimitResetCredits.availableCount // 0) ]
    | map(tostring) | join("")' "$out" 2>/dev/null
  rm -f "$out"
}

if [ "$(file_age "$CX_CACHE")" -ge "$CX_TTL" ] && command -v codex >/dev/null; then
  CX_LOCK="$CX_CACHE.lock"
  [ "$(file_age "$CX_LOCK")" -gt 60 ] && rmdir "$CX_LOCK" 2>/dev/null
  if mkdir "$CX_LOCK" 2>/dev/null; then
    # On failure keep the last result but touch it, so an offline machine
    # retries every CX_TTL rather than on every refresh.
    # The temp name is unique because a lock broken as stale (e.g. across
    # sleep) can leave two fetches racing to the same rename.
    ( row=$(codex_fetch)
      if [ -n "$row" ] && tmp=$(mktemp "$CX_CACHE.XXXXXX"); then
        printf '%s\037%s\n' "$(date +%s)" "$row" > "$tmp" && mv "$tmp" "$CX_CACHE"
      else
        touch "$CX_CACHE"
      fi
      rmdir "$CX_LOCK" ) </dev/null >/dev/null 2>&1 &
  fi
fi

line3=""
if [ -s "$CX_CACHE" ]; then
  IFS=$'\037' read -r CXAT CX5 CX5RESET CX7 CX7RESET CXCREDITS < "$CX_CACHE"
  line3=$(rate_row codex "$CX5" "$CX5RESET" "$CX7" "$CX7RESET")
  # Free resets, always shown: they expire, so hiding them until a window
  # nears its limit lets one lapse unnoticed.
  [ "${CXCREDITS:-0}" -gt 0 ] && line3+="${GAP}${YELLOW}↺${CXCREDITS}${R}"
  # Fetches keep failing (offline, signed out): say how old these numbers are.
  [ $((now - CXAT)) -gt 600 ] && line3+="  ${DIM}$(fmt_dur $((now - CXAT))) ago${R}"
fi

printf '%b\n' "$line1"
if [ -n "$line2" ]; then printf '%b\n' "$line2"; fi
if [ -n "$line3" ]; then printf '%b\n' "$line3"; fi
