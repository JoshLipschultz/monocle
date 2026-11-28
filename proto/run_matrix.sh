#!/bin/sh
# Builds the prototype, runs the self-test for all 2 x 3 focus/list combinations
# one after another, writes results/selftest-<focus>-<list>.json and
# results/SUMMARY.md, then renders every theme to snapshots/.
#
# The reports of the run before are kept in results/previous/ and SUMMARY.md
# ends with a run-to-run table against them, so running this twice shows how
# much the numbers move on their own.
#
# Heads-up: this takes about 15 minutes. The panel flashes on screen several
# hundred times per cell and holds the keyboard while it is up: keys pressed
# meanwhile are dropped (and counted in the report), they do not reach the app
# you are in. Leave the Mac alone while it runs if you want clean numbers.
#
# The display has to stay awake and unlocked: a cell that finds the screen
# locked, or sees it lock part-way, is void and is run again (after a pause)
# until it gets through or MAX_TRIES is used up. With a short display-sleep
# timer, keep the display awake yourself for the duration; this script does not
# override that setting.
#
#   THEME="System Dark" ./run_matrix.sh        # run the matrix under another theme
#   CELLS="b-table b-layers" ./run_matrix.sh   # (re)run only these cells; the others
#                                              # and results/previous/ stay as they are
set -eu
cd "$(dirname "$0")"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/MonoclePrototype"
THEME="${THEME:-Claude Dark}"
ALL_CELLS="a-table a-swiftui a-layers b-table b-swiftui b-layers"
MAX_TRIES="${MAX_TRIES:-40}"

if pgrep -x MonoclePrototype >/dev/null; then
    echo "MonoclePrototype is already running; quit it first (status item > Quit)." >&2
    exit 1
fi

mkdir -p results snapshots
if [ -z "${CELLS:-}" ]; then
    CELLS="$ALL_CELLS"
    if ls results/selftest-*.json >/dev/null 2>&1; then
        rm -rf results/previous
        mkdir -p results/previous
        mv results/selftest-*.json results/previous/
        [ -f results/SUMMARY.md ] && mv results/SUMMARY.md results/previous/
    fi
fi

failed=0
for cell in $CELLS; do
    focus="${cell%%-*}"
    list="${cell#*-}"
    out="results/selftest-$focus-$list.json"
    echo "== focus $focus, list $list"
    tries=0
    while :; do
        rc=0
        rm -f "$out"
        "$BIN" --selftest "$out" --focus "$focus" --list "$list" --theme "$THEME" || rc=$?
        void=0
        if [ "$rc" -eq 5 ]; then
            void=1
        elif [ -f "$out" ] && grep -Eq '"(screen_locked|display_asleep)" : true' "$out"; then
            void=1
        fi
        if [ "$void" -eq 0 ]; then
            if [ "$rc" -ne 0 ]; then
                echo "self-test failed for focus $focus, list $list (exit $rc)" >&2
                failed=1
            fi
            break
        fi
        rm -f "$out"
        tries=$((tries + 1))
        if [ "$tries" -ge "$MAX_TRIES" ]; then
            echo "focus $focus, list $list: the screen was locked or the display asleep on every try; giving up" >&2
            failed=1
            break
        fi
        echo "void: the screen was locked or the display asleep; trying again in 15 s (try $tries of $MAX_TRIES)" >&2
        sleep 15
    done
    sleep 1
done

if ls results/previous/selftest-*.json >/dev/null 2>&1; then
    "$BIN" --summarize results --previous results/previous >/dev/null || failed=1
else
    "$BIN" --summarize results >/dev/null || failed=1
fi
echo "== snapshots"
rm -f snapshots/*.png snapshots/states/*.png
for list in table swiftui layers; do
    "$BIN" --snapshot snapshots --list "$list" || failed=1
done

if pgrep -x MonoclePrototype >/dev/null; then
    echo "warning: MonoclePrototype is still running" >&2
    failed=1
fi
echo
cat results/SUMMARY.md
exit $failed
