#!/usr/bin/env bash
# Drive the real game and bring back frames an agent can look at.
#
#   ./playtest.sh                 sync + drive + capture + blank-check + verdict
#   ./playtest.sh --see           the above, then ask a vision model about the frames
#   ./playtest.sh --see "what is wrong with this frame?"   with your own question
#   ./playtest.sh --local         run here instead of on the renderbox (~10 min, llvmpipe)
#
# Why this exists: the unit suite passed 1115 assertions while the cars drove
# backwards with dead wheels, because a test asserts on numbers and never renders
# a frame. A green suite is not evidence. A frame you looked at is.
#
# Steps, all of them, every run:
#   1. tar the working tree to a private dir on the renderbox (its own GPU)
#   2. rm the old frames THERE, so a crashed render cannot be reported as success
#   3. run Tools/playtest.tscn: boots Game/main.tscn, starts the race, scripts
#      throttle/steer/handbrake over 5 phases, saves a PNG every 0.5 s
#   4. fail loudly if no fresh frame came back
#   5. scp frames + telemetry into shots/pt/
#   6. check_shot.py each frame so a black or one-colour frame is named, not filed
#   7. print the verdict block and where the frames are
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SSH_KEY="${RENDERBOX_KEY:-$HOME/.ssh/id_ed25519_renderbox}"
REMOTE_DIR="${REMOTE_DIR:-game-verify}"
SSH="ssh -o StrictHostKeyChecking=no -o ConnectTimeout=15 -i $SSH_KEY -p 2225 dev@apiserver"
SCP="scp -o StrictHostKeyChecking=no -i $SSH_KEY -P 2225"
OUT="$ROOT/shots/pt"
MIN_NONBLACK="${MIN_NONBLACK:-1.0}"

SEE=0
QUESTION=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --see)      SEE=1; shift ;;
    --local)    REMOTE_DIR=""; shift ;;
    -q|--question) QUESTION="$2"; shift 2 ;;
    -h|--help)  sed -n '2,20p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *)          QUESTION="$1"; shift ;;
  esac
done

run_remote() {   # $@ = remote shell words; prints its stdout
  $SSH "cd ~/$REMOTE_DIR && $*"
}

if [[ -z "$REMOTE_DIR" ]]; then
  echo "[playtest] LOCAL run. Software rasterisation, ~10 min. Ctrl-C loses it."
  LOCAL_GODOT="${GODOT:-/home/coder/tools/godot}"
  export DISPLAY="${DISPLAY:-:99}" XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp/xdg}"
  mkdir -p "$XDG_RUNTIME_DIR" "$OUT"
  rm -f "$ROOT"/shots/playtest_*.png "$ROOT/shots/playtest_telemetry.tsv"
  timeout 2400 "$LOCAL_GODOT" --path "$ROOT" --rendering-driver vulkan --audio-driver Dummy \
    --fixed-fps 60 res://Tools/playtest.tscn 2>&1 \
    | grep -viE "unreferenced|at: unref|alsa|fontconfig" | tee /tmp/playtest-local.log
  cp -f "$ROOT"/shots/playtest_*.png "$OUT/" 2>/dev/null || true
  [[ -f "$ROOT/shots/playtest_telemetry.tsv" ]] && cp -f "$ROOT/shots/playtest_telemetry.tsv" "$OUT/"
else
  echo "[playtest] syncing -> apiserver:~$REMOTE_DIR"
  # tar over ssh: rsync is not installed on the box. shots/ and *.png are excluded
  # because they are output, and .godot because the box runs its own import.
  ( cd "$ROOT" && tar -cf - --exclude=.git --exclude=.godot --exclude=shots \
      --exclude='*.png' --exclude='*.import' . \
    | $SSH "mkdir -p ~/$REMOTE_DIR && tar -xf - -C ~/$REMOTE_DIR" )
  $SSH "cd ~/$REMOTE_DIR && LD_LIBRARY_PATH=\$HOME/libs/usr/lib/x86_64-linux-gnu \$HOME/godot \
      --headless --editor --quit --path . >/dev/null 2>&1" || true
  # Must not know whether the class cache rebuilt; the suite's own failure mode
  # when it did not is a room full of phantom "Could not find type X" errors.
  # RoadGraph is a class_name the playtest scene resolves at parse time, so if it
  # is not in the cache the import did not register anything and every run will
  # fail to load. playtest.gd itself has no class_name, so it cannot be the probe.
  if ! $SSH "grep -q 'RoadGraph' ~/$REMOTE_DIR/.godot/global_script_class_cache.cfg"; then
    echo "[playtest] import did not register class_name; re-running once"
    $SSH "cd ~/$REMOTE_DIR && LD_LIBRARY_PATH=\$HOME/libs/usr/lib/x86_64-linux-gnu \$HOME/godot \
        --headless --editor --quit --path . >/dev/null 2>&1" || true
  fi

  echo "[playtest] driving on the renderbox GPU (RTX 3060), ~40 s"
  # Delete the frames on the FAR side first. A render that silently no-ops exits 0
  # and leaves the previous run's PNG in place, which is how one broken preset
  # gets measured four times and reported as four identical results.
  $SSH "rm -f ~/$REMOTE_DIR/shots/playtest_*.png ~/$REMOTE_DIR/shots/playtest_telemetry.tsv"
  $SSH "cd ~/$REMOTE_DIR && LD_LIBRARY_PATH=\$HOME/libs/usr/lib/x86_64-linux-gnu \$HOME/godot \
      --path . --rendering-driver vulkan --audio-driver Dummy --fixed-fps 60 \
      res://Tools/playtest.tscn 2>&1 \
      | grep -viE 'unreferenced|at: unref|alsa|fontconfig' " > /tmp/playtest.log
  cat /tmp/playtest.log

  echo "[playtest] fetching frames"
  rm -rf "$OUT"; mkdir -p "$OUT"
  $SCP "dev@apiserver:$REMOTE_DIR/shots/playtest_*.png" "$OUT/" 2>/dev/null || true
  $SCP "dev@apiserver:$REMOTE_DIR/shots/playtest_telemetry.tsv" "$OUT/" 2>/dev/null || true
fi

FRAMES=("$OUT"/playtest_*.png)
if [[ ! -e "${FRAMES[0]}" ]]; then
  echo ""
  echo "PLAYTEST FATAL: no frames were produced. The log above is why - do not"
  echo "read a stale PNG as this run's result."
  exit 1
fi

echo ""
echo "[playtest] blank-check on ${#FRAMES[@]} frames"
blank=0
for f in "${FRAMES[@]}"; do
  out=$(python3 /home/coder/tools/check_shot.py "$f" "$MIN_NONBLACK" 2>/dev/null | tail -1) || blank=$((blank + 1))
  printf '  %-28s %s\n' "$(basename "$f")" "$out"
done
if [[ "$blank" -gt 0 ]]; then
  echo "  ($blank frame(s) look blank or near-black - see the RESULT lines above)"
fi

echo ""
grep -A40 "PLAYTEST VERDICT" /tmp/playtest.log 2>/dev/null \
  || grep -A40 "PLAYTEST VERDICT" /tmp/playtest-local.log 2>/dev/null \
  || echo "(no verdict block in the log - the run died before reporting)"
echo ""
echo "frames -> $OUT/playtest_*.png   telemetry -> $OUT/playtest_telemetry.tsv"
echo "look at them:  ./Tools/see.py $OUT/playtest_launch_10.png"
echo "then read one: ./playtest.sh --see \"$QUESTION\"" 2>/dev/null || true

if [[ "$SEE" -eq 1 ]]; then
  # A handful of frames from each phase. All 27 in one request is a lot of
  # tokens for one answer, and the answer is about the run, not each frame.
  picks=()
  for phase in grid launch corner drift power; do
    for f in "$OUT"/playtest_${phase}_*.png; do
      [[ -e "$f" ]] && picks+=("$f")
    done
  done
  step=$(( ${#picks[@]} / 6 + 1 ))
  sample=()
  for ((i = 0; i < ${#picks[@]}; i += step)); do sample+=("${picks[i]}"); done
  echo ""
  echo "[playtest] asking a vision model about ${#sample[@]} frames"
  "$ROOT/Tools/see.py" "${sample[@]}" "${QUESTION:-In order: what does the player see at the start, mid-launch, in the corner, during the handbrake drift, and at the end? What is visibly broken - car facing, wheel motion, road surface, lighting, buildings, palms? Be terse and specific.}"
fi