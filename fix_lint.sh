#!/bin/bash
# Self-heal pass: when lint_calendar.py reports ERRORs, have headless Claude repair them
# (remove scraped junk cards, fix weekday/time, move a card to the right month).
# Caller must already hold /tmp/fubo_sports_index.lock. Silent: logs/verify.log only.
# Exit 0 = lint clean afterwards; exit 1 = still failing (file restored to the pre-fix copy).
DIR="$(cd "$(dirname "$0")" && pwd)"
LOG="$DIR/logs/verify.log"
cd "$DIR" || exit 1
CLAUDE_BIN="$(ls -d "$HOME"/.vscode/extensions/anthropic.claude-code-*/resources/native-binary/claude 2>/dev/null | sort -V | tail -1)"
[ -x "$CLAUDE_BIN" ] || CLAUDE_BIN="$(command -v claude)"
[ -x "$CLAUDE_BIN" ] || { echo "[fix_lint] claude binary not found" >> "$LOG"; exit 1; }

ERRS="$(/usr/bin/python3 lint_calendar.py index.html 2>&1 | grep '^ERROR')"
[ -z "$ERRS" ] && exit 0
cp index.html logs/index.pre_fixlint.html
echo "=== [$(date '+%Y-%m-%d %H:%M:%S')] fix_lint start" >> "$LOG"
echo "$ERRS" >> "$LOG"

PROMPT="index.html in this folder (the FuboTV sports & entertainment calendar) fails its lint with these errors:

$ERRS

Fix each one with the smallest correct edit: delete scraped junk or duplicate cards (titles that are headline fragments), correct a weekday/airtime on a one-off date (use data-time=\"H:MM PM ET\", never \"Every <weekday>\" on a single date), or move a card to the month block matching its date. Use WebSearch only if you must confirm a date; otherwise prefer removing the bad card. Keep every <div> balanced and do not touch CSS, JS, the legend, header or notes. Use only Read, Edit and WebSearch. Reply with one line per fix."
"$CLAUDE_BIN" -p "$PROMPT" --allowedTools "WebSearch,Read,Edit" --permission-mode acceptEdits --max-turns 60 >> "$LOG" 2>&1

H1=$(sed -n '1,/<div class="columns-wrapper">/p' logs/index.pre_fixlint.html | shasum)
H2=$(sed -n '1,/<div class="columns-wrapper">/p' index.html | shasum)
T1=$(sed -n '/<!-- end columns-wrapper -->/,$p' logs/index.pre_fixlint.html | shasum)
T2=$(sed -n '/<!-- end columns-wrapper -->/,$p' index.html | shasum)
B=$(grep -o 'class="item' logs/index.pre_fixlint.html | wc -l | tr -d ' ')
A=$(grep -o 'class="item' index.html | wc -l | tr -d ' ')
if [ "$H1" != "$H2" ] || [ "$T1" != "$T2" ] || [ "$A" -lt $((B - 5)) ] || ! /usr/bin/python3 lint_calendar.py index.html >> "$LOG" 2>&1; then
  cp logs/index.pre_fixlint.html index.html
  echo "[fix_lint] FAILED, restored previous file" >> "$LOG"
  exit 1
fi
echo "[fix_lint] OK: lint clean ($B -> $A cards)" >> "$LOG"
exit 0
