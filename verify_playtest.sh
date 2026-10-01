#!/usr/bin/env bash
# The playtest harness must produce frames an agent can look at, and telemetry
# that can be parsed. Both have been broken silently before, so both are checked.
#
#   ./verify_playtest.sh          checks the last run's output in shots/pt
#   ./verify_playtest.sh <dir>    checks some other run's output dir
#
# Exits non-zero on the first failure. Cheap on purpose: this has to run every
# time someone edits playtest.gd, playtest.tscn or playtest.sh.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RUN="${1:-$ROOT/shots/pt}"   # where playtest.sh puts its output
fails=0

check() {   # check <what> <condition-exit-code> <why>
  if [[ "$2" -eq 0 ]]; then
    printf '  ok    %s\n' "$1"
  else
    printf '  FAIL  %s -- %s\n' "$1" "$3"
    fails=$((fails + 1))
  fi
}

echo "verifying playtest harness in $RUN"

# --- the harness exists and is wired to the real game, not a stand-in ---------
for f in Tools/playtest.gd Tools/playtest.tscn playtest.sh; do
  [[ -f "$ROOT/$f" ]] || { echo "  FAIL  missing $f"; fails=$((fails + 1)); }
done
grep -q 'Game/main.tscn' "$ROOT/Tools/playtest.gd"
check "playtest boots the real Game/main.tscn" $? "it must drive the game, not a test scene"
grep -q '_auto_start_race' "$ROOT/Tools/playtest.gd"
check "playtest starts a race" $? "no race, no car to drive"
grep -q 'frame_post_draw' "$ROOT/Tools/playtest.gd"
check "playtest waits for frame_post_draw before grabbing" $? \
  "get_image() returns the LAST RENDERED frame; without this a capture is stale"
grep -q 'RenderingServer' "$ROOT/Tools/playtest.gd"
check "playtest captures from a RenderingServer-bound viewport" $? "no capture path"

# --- the freshness guard: a render that no-ops must not look like success ----
# Must be the FAR side (the $SSH form), not the --local branch's rm. Matching
# either one lets the remote guard be deleted with this check still green.
grep -q 'SSH "rm -f ~/\$REMOTE_DIR/shots/playtest_\*\.png' "$ROOT/playtest.sh"
check "playtest.sh deletes old frames on the FAR side before rendering" $? \
  "a no-op render exits 0 and leaves the previous PNG; that is how one broken frame gets measured four times"
grep -q 'no frames were produced' "$ROOT/playtest.sh"
check "playtest.sh fails loudly when no fresh frame came back" $? \
  "silence here is read as success"

# --- output, if a run has been fetched ---------------------------------------
t="$RUN/playtest_telemetry.tsv"
if [[ -f "$t" ]]; then
  python3 - "$t" <<'PY'
import sys, csv
rows = list(csv.reader(open(sys.argv[1]), delimiter="\t"))
hdr, data = rows[0], [r for r in rows[1:] if r]
bad = [i for i, r in enumerate(data) if len(r) != len(hdr)]
print(f"  {'ok   ' if not bad else 'FAIL '}telemetry columns match the header"
      f" ({len(hdr)} cols, {len(data)} rows)")
if bad:
    print(f"        rows {bad[:3]} have the wrong field count; first offender: {data[bad[0]]}")
    sys.exit(1)
# every numeric column must actually parse as a number, from every row
num = [i for i, c in enumerate(hdr) if c != "phase"]
for i in num:
    for r in data:
        try:
            float(r[i])
        except Exception as e:
            print(f"  FAIL  telemetry column {hdr[i]!r} row {r[0]!r} is not numeric: {e}")
            sys.exit(1)
print(f"  ok    telemetry columns {[hdr[i] for i in num]} are bare numbers in all {len(data)} rows")
sys.exit(0)
PY
  check "telemetry.tsv is parseable as TSV" $? "labels inside fields, or x/z fused, break every consumer"
else
  echo "  skip  no $t (pass shots/pt to check a real run)"
fi

n=$(ls "$RUN"/playtest_*.png 2>/dev/null | wc -l)
[[ "$n" -gt 0 ]]
check "$n playtest frames present" $? "run ./playtest.sh first"
if [[ "$n" -gt 0 ]]; then
  # Frames that are all one colour, or a duplicate of each other, are the two ways
  # a "capture" produces no evidence while the harness reports success.
  python3 - "$RUN" <<'PY'
import glob, hashlib, os, sys
files = sorted(glob.glob(os.path.join(sys.argv[1], "playtest_*.png")))
digests = {}
for f in files:
    digests.setdefault(hashlib.md5(open(f, "rb").read()).hexdigest(), []).append(os.path.basename(f))
dupes = {k: v for k, v in digests.items() if len(v) > 1}
print(f"  {'ok   ' if len(files) == len(digests) else 'FAIL '}{len(digests)} distinct frames of {len(files)}"
      f" (a duplicate set means the camera or the capture is not moving)")
if dupes:
    for v in list(dupes.values())[:1]:
        print(f"        identical: {', '.join(v[:4])}")
    sys.exit(1)
sys.exit(0)
PY
  check "frames are distinct from each other" $? "identical PNGs = the view never changed"
fi

echo ""
if [[ "$fails" -gt 0 ]]; then
  echo "VERIFY FAILED: $fails check(s)"
  exit 1
fi
echo "VERIFY OK: the playtest harness drives the real game and produces lookable frames"