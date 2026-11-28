#!/bin/sh
# Serial re-run of both arms on both corpora. Never runs two benchmarks at once.
# usage: run_all.sh <pass-label> [rust-binary] [swift-binary]
cd "$(dirname "$0")/.." || exit 1
PASS="$1"
RUST="${2:-rust/target/release/quillbench}"
SWIFT="${3:-swift/.build/release/qbench}"
OUT="verify/$PASS"
mkdir -p "$OUT"
LOG="$OUT/env.log"
: > "$LOG"
one() { # arm binary corpus
  while pgrep -x qbench >/dev/null || pgrep -x quillbench >/dev/null || pgrep -f reference.py >/dev/null; do sleep 2; done
  { echo "== $1 $3 start $(date +%H:%M:%S)"; uptime; ps -Arco pcpu,comm | head -6; } >> "$LOG"
  /usr/bin/time -l "$2" "data/$3.bin" data/queries.txt "$3" > "$OUT/$1_$3.jsonl" 2> "$OUT/$1_$3.time"
  echo "exit=$?" >> "$LOG"
  grep -E 'real|instructions retired|maximum resident' "$OUT/$1_$3.time" >> "$LOG"
}
for corpus in real synth500k; do
  [ "$SWIFT" != "-" ] && one swift "$SWIFT" "$corpus"
  [ "$RUST" != "-" ] && one rust "$RUST" "$corpus"
done
echo "== done $(date +%H:%M:%S)" >> "$LOG"
