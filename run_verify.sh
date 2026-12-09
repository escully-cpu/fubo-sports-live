#!/bin/bash
# Autonomous fact-check of index.html. Usage: run_verify.sh [daily|weekly]
#   daily  — re-verify the next 45 days (0-14 days: skip cards verified in the last
#            3 days; 15-45 days: skip cards verified in the last 7 days)
#   weekly — re-verify the next 45 days fully, light-check 46-60 days out
#            (~ / TBD / single-source cards), and add newly announced events.
# Edits index.html in place via headless Claude, then lints. Lint failure or an
# oversized diff reverts the run. The daily 9:05 push (push_to_github.sh)
# publishes whatever survives.
MODE="${1:-weekly}"
DIR="$(cd "$(dirname "$0")" && pwd)"
LOG="$DIR/logs/verify.log"
LOCK="/tmp/fubo_sports_index.lock"
TODAY="$(date +%Y-%m-%d)"

CLAUDE_BIN="$(ls -d "$HOME"/.vscode/extensions/anthropic.claude-code-*/resources/native-binary/claude 2>/dev/null | sort -V | tail -1)"
[ -x "$CLAUDE_BIN" ] || CLAUDE_BIN="$(command -v claude)"
if [ ! -x "$CLAUDE_BIN" ]; then
  echo "[$TODAY] ABORT — claude binary not found" >> "$LOG"
  exit 1
fi

# One writer at a time (same lock as update_local / auto_update / push).
for i in $(seq 1 120); do
  mkdir "$LOCK" 2>/dev/null && break
  sleep 5
done
trap 'rmdir "$LOCK" 2>/dev/null' EXIT

cd "$DIR" || exit 1
cp index.html "$DIR/logs/index.pre_verify.html"

if [ "$MODE" = "daily" ]; then
  SCOPE="Verify every card dated within the next 45 days (today through $(date -v+45d +%Y-%m-%d)). Skip a card only if it has BOTH a data-url and a data-verified within the last 3 days (cards dated 0-14 days out) or within the last 7 days (cards dated 15-45 days out); never skip a card that has a '~' date, no airtime, a 'confirm' note or no data-url. A card whose date range includes today (e.g. Dec 1-25 while it is Dec 9) counts as inside the window. Work in this order: (1) cards with no data-verified stamp at all, nearest-dated first, (2) cards airing in the next 3 days, (3) the rest of the first 14 days, (4) 15-45 days out. Do not look further out than 45 days and do not add new events."
else
  SCOPE="Verify EVERY card dated within the next 45 days (today through $(date -v+45d +%Y-%m-%d)), regardless of when it was last verified. For cards 46-60 days out (through $(date -v+60d +%Y-%m-%d)), verify only those with a '~' date, a TBD/approximate date, no airtime, a 'confirm' note, or no data-verified stamp."
fi
PROMPT="$(sed -e "s|{TODAY}|$TODAY|g" -e "s|{MODE}|$MODE|g" -e "s|{SCOPE}|$SCOPE|g" "$DIR/verify_prompt.md")"

echo "=== [$(date '+%Y-%m-%d %H:%M:%S')] verify ($MODE) start" >> "$LOG"
"$CLAUDE_BIN" -p "$PROMPT" \
  --allowedTools "WebSearch,Read,Edit" \
  --permission-mode acceptEdits \
  --max-turns 400 \
  >> "$LOG" 2>&1

# ── Safety checks: revert the whole run if anything looks wrong ────────────
revert() {
  cp "$DIR/logs/index.pre_verify.html" index.html
  echo "[$(date '+%H:%M:%S')] REVERTED: $1" >> "$LOG"
  exit 1
}
BYTES=$(wc -c < index.html | tr -d ' ')
ITEMS_BEFORE=$(grep -o 'class="item' "$DIR/logs/index.pre_verify.html" | wc -l | tr -d ' ')
ITEMS_AFTER=$(grep -o 'class="item' index.html | wc -l | tr -d ' ')
[ "$BYTES" -lt 20000 ] || ! grep -q "</html>" index.html && revert "index.html looks corrupted"
[ "$ITEMS_AFTER" -lt $((ITEMS_BEFORE - 8)) ] && revert "removed too many cards ($ITEMS_BEFORE -> $ITEMS_AFTER)"
CHANGED=$(diff "$DIR/logs/index.pre_verify.html" index.html | grep -c '^[<>]')
[ "$CHANGED" -gt 400 ] && revert "diff too large ($CHANGED lines)"
# CSS/JS must be untouched: compare everything before the first month block
H1=$(sed -n '1,/<div class="columns-wrapper">/p' "$DIR/logs/index.pre_verify.html" | shasum)
H2=$(sed -n '1,/<div class="columns-wrapper">/p' index.html | shasum)
T1=$(sed -n '/<!-- end columns-wrapper -->/,$p' "$DIR/logs/index.pre_verify.html" | shasum)
T2=$(sed -n '/<!-- end columns-wrapper -->/,$p' index.html | shasum)
[ "$H1" != "$H2" ] || [ "$T1" != "$T2" ] && revert "page header/CSS/JS was modified"
if ! /usr/bin/python3 "$DIR/lint_calendar.py" index.html >> "$LOG" 2>&1; then
  /bin/bash "$DIR/fix_lint.sh"
  # keep the run unless it introduced errors that were not already in the file before it started
  /usr/bin/python3 "$DIR/lint_calendar.py" "$DIR/logs/index.pre_verify.html" 2>&1 | grep '^ERROR' | sort > /tmp/fubo_lint_before.txt
  /usr/bin/python3 "$DIR/lint_calendar.py" index.html 2>&1 | grep '^ERROR' | sort > /tmp/fubo_lint_after.txt
  NEW_ERRS=$(comm -13 /tmp/fubo_lint_before.txt /tmp/fubo_lint_after.txt | wc -l | tr -d ' ')
  [ "$NEW_ERRS" -gt 0 ] && revert "run introduced $NEW_ERRS new lint error(s)"
fi

# ── Urgent pass: every card airing in the next 3 days (or running now) must carry a stamp
# from the last 3 days. The main pass can miss cards (turn limit, ordering); this one cannot:
# it gets the exact card list from verify_queue.py. Its own backup/lint check means a bad
# urgent pass never discards the main pass's work.
URGENT="$(/usr/bin/python3 "$DIR/verify_queue.py" 3)"
if [ -n "$URGENT" ]; then
  cp index.html "$DIR/logs/index.pre_urgent.html"
  echo "[$(date '+%H:%M:%S')] urgent pass: $(echo "$URGENT" | wc -l | tr -d ' ') card(s)" >> "$LOG"
  USCOPE="Verify ONLY these cards, every one of them, and stamp each (data-verified, data-src, data-url) even if nothing changes. If you cannot confirm a card, still stamp it and end its description with ' · confirm'. Do not look at any other card and do not add new events:
$URGENT"
  UPROMPT="$(/usr/bin/python3 - "$DIR/verify_prompt.md" "$TODAY" "$USCOPE" <<'PYEOF'
import sys
t = open(sys.argv[1], encoding="utf-8").read()
print(t.replace("{TODAY}", sys.argv[2]).replace("{MODE}", "urgent").replace("{SCOPE}", sys.argv[3]))
PYEOF
)"
  "$CLAUDE_BIN" -p "$UPROMPT" --allowedTools "WebSearch,Read,Edit" --permission-mode acceptEdits --max-turns 120 >> "$LOG" 2>&1
  UH1=$(sed -n '1,/<div class="columns-wrapper">/p' "$DIR/logs/index.pre_urgent.html" | shasum)
  UH2=$(sed -n '1,/<div class="columns-wrapper">/p' index.html | shasum)
  UT1=$(sed -n '/<!-- end columns-wrapper -->/,$p' "$DIR/logs/index.pre_urgent.html" | shasum)
  UT2=$(sed -n '/<!-- end columns-wrapper -->/,$p' index.html | shasum)
  UB=$(grep -o 'class="item' "$DIR/logs/index.pre_urgent.html" | wc -l | tr -d ' ')
  UA=$(grep -o 'class="item' index.html | wc -l | tr -d ' ')
  if ! /usr/bin/python3 "$DIR/lint_calendar.py" index.html >> "$LOG" 2>&1; then /bin/bash "$DIR/fix_lint.sh"; fi
  if [ "$UH1" != "$UH2" ] || [ "$UT1" != "$UT2" ] || [ "$UA" -lt $((UB - 4)) ] || ! /usr/bin/python3 "$DIR/lint_calendar.py" index.html >> "$LOG" 2>&1; then
    cp "$DIR/logs/index.pre_urgent.html" index.html
    echo "[$(date '+%H:%M:%S')] urgent pass REVERTED (main pass kept)" >> "$LOG"
  fi
fi

echo "=== [$(date '+%Y-%m-%d %H:%M:%S')] verify ($MODE) done: $CHANGED changed lines, $ITEMS_BEFORE -> $ITEMS_AFTER cards" >> "$LOG"
