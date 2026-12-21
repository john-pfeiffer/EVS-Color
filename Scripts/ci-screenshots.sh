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
swift build -c release --product evs-pointer || exit 1
BIN="$(swift build -c release --show-bin-path)"
"$BIN/evs-sample" "$SAMPLES" || exit 1
POINTER="$BIN/evs-pointer"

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

# The CI display is small: hide the Dock and fit the window to the screen.
defaults write com.apple.dock autohide -bool true && killall Dock
SCREEN="$(osascript -e 'tell application "Finder" to get bounds of window of desktop' | tr -d ' ')"
SCREEN_W="$(echo "$SCREEN" | cut -d, -f3)"
SCREEN_H="$(echo "$SCREEN" | cut -d, -f4)"
echo "screen: ${SCREEN_W:-?} x ${SCREEN_H:-?}"
FIT="tell application \"System Events\" to tell (first process whose name is \"EVSColor\")
  set position of window 1 to {0, 26}
  set size of window 1 to {${SCREEN_W:-1024}, $(( ${SCREEN_H:-768} - 26 ))}
end tell"

KEY_SPACE='tell application "System Events" to key code 49'
KEY_EXPORT='tell application "System Events" to keystroke "e" using command down'
KEY_RETURN='tell application "System Events" to key code 36'

launch() {
  open "$APP" --args "$@"
  sleep 6
  osascript -e "$FIT" || echo "note: could not resize the window"
  sleep 1
}

press() {
  osascript -e "$1" || echo "note: could not send input"
  sleep "${2:-2}"
}

capture() {
  screencapture -x "$OUT/$1.png" || echo "note: screencapture failed for $1"
}

quit_app() {
  pkill -x EVSColor
  sleep 2
}

# Real mouse input. Positions are window points from the window's top-left corner.
WIN_X=0
WIN_Y=26
pointer() {
  local command="$1"
  shift
  local args=()
  while [ "$#" -ge 2 ]; do
    args+=("$(( $1 + WIN_X ))" "$(( $2 + WIN_Y ))")
    shift 2
  done
  "$POINTER" "$command" "${args[@]}" || echo "note: pointer $command failed"
  sleep "${POINTER_PAUSE:-1}"
}
"$POINTER" check

# The component gallery: every control in every state.
WIN_W="${SCREEN_W:-1024}"
launch -gallery 1
capture g1-basics
pointer move $(( WIN_W - 45 )) 24
capture g1-hover-export
pointer move $(( WIN_W - 203 )) 24
POINTER_PAUSE=2 pointer move $(( WIN_W - 204 )) 24
capture g1-tooltip
pointer click $(( WIN_W - 128 )) 24
capture g1-menu-open
press 'tell application "System Events" to key code 125' 1
press 'tell application "System Events" to key code 125' 1
capture g1-menu-keyboard
press 'tell application "System Events" to key code 53' 1
capture g1-menu-closed
quit_app

launch -gallery 2
capture g2-controls
quit_app

launch -gallery 3
capture g3-overlays
quit_app

# Sections of the inspector can start collapsed, to bring the lower ones into view.
UPPER_CLOSED=(-section.Input NO -section.Light NO -section.Colour NO "-section.Colour Wheels" NO)
ONLY_MASKS=("${UPPER_CLOSED[@]}" -section.Look NO -section.Effects NO)

VIDEO_GRADE='{"MOVIE": {"input": {"profile": 1}, "basic": {"contrast": 10, "saturation": 8},
  "glow": {"amount": 45, "threshold": 70, "radius": 60}, "vignette": {"amount": 30}}}'
PHOTO_GRADE='{"PHOTO": {"basic": {"exposure": -0.3, "temperature": 15},
  "wheels": {"shadows": {"x": -0.2, "y": -0.25}, "highlights": {"x": 0.3, "y": 0.2}},
  "look": {"lut": "Warm Cool", "intensity": 80}, "blurVignette": {"amount": 70},
  "masks": [{"id": "'"$MASK_ID"'", "name": "Radial 1", "shape": "radial", "centerX": 0.72, "centerY": 0.2,
             "radiusX": 0.25, "radiusY": 0.2, "rotation": 15, "feather": 60, "exposure": -1.0, "saturation": 30},
            {"name": "Gradient 1", "shape": "linear", "centerY": 0.7, "radiusX": 0.25, "rotation": 180, "exposure": 0.6}]},
  "selectedMask": "'"$MASK_ID"'"}'

seed movie '{}'
launch
capture 1-video-as-shot
quit_app

seed movie "$VIDEO_GRADE"
launch
capture 2-video-flog-graded
quit_app

seed movie '{"MOVIE": {"input": {"profile": 1}, "look": {"lut": "Warm Cool", "intensity": 100}}}'
launch
press "$KEY_SPACE"
capture 3-video-playing
quit_app

seed photo "$PHOTO_GRADE"
launch
capture 4-photo-masks
quit_app

launch "${UPPER_CLOSED[@]}"
capture 5-photo-look-and-effects
quit_app

launch "${ONLY_MASKS[@]}"
capture 6-photo-mask-settings
quit_app

# A real export through the interface: Export sheet, save panel, then the written file.
export_through_ui() {
  local name="$1" file="$2"
  rm -f "$HOME/Documents/$file" "$HOME/Desktop/$file"
  launch
  press "$KEY_EXPORT"
  capture "$name-sheet"
  press "$KEY_RETURN" 3
  capture "$name-save-panel"
  press "$KEY_RETURN" 1
  capture "$name-running"
  sleep 12
  capture "$name-done"
  quit_app
  local found
  found="$(find "$HOME" -maxdepth 3 -name "$file" -not -path "*/Library/*" 2>/dev/null | head -n 1)"
  if [ -n "$found" ]; then
    echo "::notice title=Export through the interface::$file written, $(stat -f %z "$found") bytes"
    mdls -name kMDItemCodecs -name kMDItemDurationSeconds -name kMDItemPixelWidth -name kMDItemPixelHeight "$found" || true
    cp "$found" "$OUT/"
  else
    echo "::warning title=Export through the interface::$file was not written"
  fi
}

seed movie "$VIDEO_GRADE"
export_through_ui 7-video-export "sample-flog graded.mov"

seed photo "$PHOTO_GRADE"
export_through_ui 8-photo-export "sample-photo graded.jpg"

ls -la "$OUT"
