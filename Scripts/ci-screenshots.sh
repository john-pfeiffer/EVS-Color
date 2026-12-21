#!/bin/bash
# CI only: launches the packaged app on generated sample media and saves screenshots,
# so the interface can be reviewed from a build without a Mac at hand.
#
#   Scripts/ci-screenshots.sh [output folder]
#
# It overwrites the app's saved session and grades, so do not run it on a Mac where
# you use the app.
set -uo pipefail
APP="build/EVS Color.app"
OUT="${1:-build/screenshots}"
SAMPLES="${RUNNER_TEMP:-/tmp}/evs-samples"
SUPPORT="$HOME/Library/Application Support/EVS Color"
MASK_ID="11111111-2222-3333-4444-555555555555"
mkdir -p "$OUT" "$SUPPORT/LUTs"

swift build -c release --product evs-sample || exit 1
"$(swift build -c release --show-bin-path)/evs-sample" "$SAMPLES" || exit 1

# A small creative LUT for the LUT library: warm highlights, cool shadows.
python3 - "$SUPPORT/LUTs/Warm Cool.cube" <<'PY'
import sys
n = 17
with open(sys.argv[1], "w") as f:
    f.write('TITLE "Warm Cool"\nLUT_3D_SIZE %d\n' % n)
    for b in range(n):
        for g in range(n):
            for r in range(n):
                R, G, B = r / (n - 1), g / (n - 1), b / (n - 1)
                luma = 0.2126 * R + 0.7152 * G + 0.0722 * B
                t = luma - 0.5
                f.write("%.6f %.6f %.6f\n" % (
                    min(max(R + 0.10 * t, 0), 1), min(max(G + 0.01 * t, 0), 1), min(max(B - 0.12 * t, 0), 1)))
PY

# seed <movie|photo> <grades JSON, with MOVIE and PHOTO standing for the sample paths>
seed() {
  python3 - "$SUPPORT" "$SAMPLES" "$1" "$2" <<'PY'
import json, os, sys
support, samples, selected, grades = sys.argv[1:5]
movie = os.path.join(samples, "sample-flog.mov")
photo = os.path.join(samples, "sample-photo.png")
data = json.loads(grades)
session = {"files": [movie, photo], "selected": movie if selected == "movie" else photo}
if "selectedMask" in data:
    session["selectedMask"] = data.pop("selectedMask")
grades = {{"MOVIE": movie, "PHOTO": photo}[key]: value for key, value in data.items()}
json.dump(session, open(os.path.join(support, "session.json"), "w"))
json.dump(grades, open(os.path.join(support, "grades.json"), "w"))
PY
}

# shoot <name> [seconds to wait] [AppleScript to run before the screenshot]
shoot() {
  open "$APP"
  sleep "${2:-7}"
  if [ -n "${3:-}" ]; then
    osascript -e "$3" || echo "note: could not send input for $1"
    sleep 2
  fi
  screencapture -x "$OUT/$1.png" || echo "note: screencapture failed for $1"
  pkill -x EVSColor
  sleep 2
}

seed movie '{}'
shoot 1-video-as-shot

seed movie '{"MOVIE": {"input": {"profile": 1}, "basic": {"contrast": 10, "saturation": 8},
  "glow": {"amount": 45, "threshold": 70, "radius": 60}, "vignette": {"amount": 30}}}'
shoot 2-video-flog-graded

seed movie '{"MOVIE": {"input": {"profile": 1}, "look": {"lut": "Warm Cool", "intensity": 100}}}'
shoot 3-video-playing 7 'tell application "System Events" to key code 49'

seed photo '{"PHOTO": {"basic": {"exposure": -0.3, "temperature": 15},
  "wheels": {"shadows": {"x": -0.2, "y": -0.25}, "highlights": {"x": 0.3, "y": 0.2}},
  "blurVignette": {"amount": 70},
  "masks": [{"id": "'"$MASK_ID"'", "name": "Radial 1", "shape": "radial", "centerX": 0.72, "centerY": 0.2,
             "radiusX": 0.25, "radiusY": 0.2, "rotation": 15, "feather": 60, "exposure": -1.0, "saturation": 30},
            {"name": "Gradient 1", "shape": "linear", "centerY": 0.7, "radiusX": 0.25, "rotation": 180, "exposure": 0.6}]},
  "selectedMask": "'"$MASK_ID"'"}'
shoot 4-photo-masks

ls -la "$OUT"
