#!/bin/bash
# CI only: launches the packaged app on generated sample media, drives it with real
# keyboard and mouse input, and saves screenshots, so the interface can be reviewed
# from a build without a Mac at hand.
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
LONG_NAME="A very long file name straight off the camera card 2026-12-21 14.32.07 (edited copy 2).png"
LONG_LUT="XT4_FLog_FGamut_to_WDR_BT.709_33grid_V.1.01 (my tweaked copy)"
mkdir -p "$OUT" "$SUPPORT/LUTs"

# Motion is judged with the system's Reduce Motion setting off, and once more with it on
# near the end. What the runner had it set to is reported, then put back.
MOTION_DEFAULT="$(defaults read com.apple.universalaccess reduceMotion 2>/dev/null || echo unset)"
defaults write com.apple.universalaccess reduceMotion -bool false 2>/dev/null \
  || echo "note: could not switch Reduce Motion off"
# The app is stopped abruptly between steps; it must not reopen the way it was left
# (in full screen, for one).
defaults write com.evs.color NSQuitAlwaysKeepsWindows -bool false

# The app's own debug messages, for the figures at the end.
log stream --level debug --style compact --predicate 'subsystem == "com.evs.color"' > "$OUT/window.log" 2>&1 &
LOG_STREAM=$!

swift build -c release --product evs-sample || exit 1
swift build -c release --product evs-pointer || exit 1
BIN="$(swift build -c release --show-bin-path)"
"$BIN/evs-sample" "$SAMPLES" || exit 1
POINTER="$BIN/evs-pointer"
cp "$SAMPLES/sample-photo.png" "$SAMPLES/$LONG_NAME"

# The sample clip with the note a GoPro leaves in its files about the lens, here "W" for
# Wide. The header is the last thing in the file, so it can grow without moving the video.
python3 - "$SAMPLES/sample-flog.mov" "$SAMPLES/sample-gopro.mov" <<'PY' || exit 1
import struct, sys
data = open(sys.argv[1], "rb").read()
at = 0
while True:
    size, kind = struct.unpack(">I4s", data[at:at + 8])
    if size == 1:
        size = struct.unpack(">Q", data[at + 8:at + 16])[0]
    if kind == b"moov":
        break
    at += size
assert at + size == len(data), "the header is not at the end of the file"
def box(kind, body):
    return struct.pack(">I4s", len(body) + 8, kind) + body
note = b"VFOV" + b"c" + bytes([1]) + struct.pack(">H", 1) + b"W\0\0\0"
udta = box(b"udta", box(b"GPMF", b"DEVC" + bytes([0, 4]) + struct.pack(">H", len(note) // 4) + note))
moov = data[at + 8:]
first = struct.unpack(">I", moov[:4])[0]
open(sys.argv[2], "wb").write(data[:at] + box(b"moov", moov[:first] + udta + moov[first:]))
PY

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
cp "$SUPPORT/LUTs/Warm Cool.cube" "$SUPPORT/LUTs/$LONG_LUT.cube"

# seed <movie|photo|long|chart|gopro|raw> <grades JSON, with the same words in capitals
# standing for the sample paths>
seed() {
  python3 - "$SUPPORT" "$SAMPLES" "$1" "$2" "$LONG_NAME" <<'PY'
import json, os, sys
support, samples, selected, grades, long_name = sys.argv[1:6]
paths = {
    "MOVIE": os.path.join(samples, "sample-flog.mov"),
    "PHOTO": os.path.join(samples, "sample-photo.png"),
    "LONG": os.path.join(samples, long_name),
    "CHART": os.path.join(samples, "sample-wide.png"),
    "GOPRO": os.path.join(samples, "sample-gopro.mov"),
    "RAW": os.path.join(samples, "sample-d300.nef"),
}
data = json.loads(grades)
files = [paths["MOVIE"], paths["PHOTO"]]
if selected not in ("movie", "photo"):
    files.append(paths[selected.upper()])
session = {"files": files, "selected": paths[selected.upper()]}
if "selectedMask" in data:
    session["selectedMask"] = data.pop("selectedMask")
grades = {paths[key]: value for key, value in data.items()}
json.dump(session, open(os.path.join(support, "session.json"), "w"))
json.dump(grades, open(os.path.join(support, "grades.json"), "w"))
PY
}

# The checks with one right answer, one to a line of this file: `ok` or `FAILED`, then
# what was checked. The build's next step reads it, and is red on a FAILED line or on no
# line at all. The rest of this script is pictures and notices for a person to judge.
CHECKS="$OUT/interface-checks.txt"
: > "$CHECKS"
passed() {
  echo "ok      $1" | tee -a "$CHECKS"
}
failed() {
  echo "FAILED  $1" >> "$CHECKS"
  echo "::error title=Interface check::$1"
}
# expect_equal <what> <what came out> <what should have>
expect_equal() {
  if [ "$2" = "$3" ]; then
    passed "$1: $2"
  else
    failed "$1: got '$2', expected '$3'"
  fi
}

# Chooses an item of the Grade menu by its name. An item that is not there fails the
# build, and says what the menu holds instead and which keys the system takes to be held:
# the names of the paste items follow the selection, and the selection follows the keys.
grade_menu() {
  if osascript -e "tell application \"System Events\" to tell (first process whose name is \"EVSColor\") to click menu item \"$1\" of menu 1 of menu bar item \"Grade\" of menu bar 1" > /dev/null; then
    passed "Grade menu: $1"
  else
    local items
    items="$(osascript -e 'tell application "System Events" to tell (first process whose name is "EVSColor") to get name of every menu item of menu 1 of menu bar item "Grade" of menu bar 1' 2>&1)"
    failed "no item '$1' in the Grade menu, which holds: $items; $("$POINTER" keys 2>&1)"
  fi
  sleep "${2:-2}"
}

# Prints one value from the saved grades, e.g. `saved PHOTO basic exposure`.
saved() {
  python3 - "$SUPPORT" "$SAMPLES" "$LONG_NAME" "$@" <<'PY'
import json, os, sys
support, samples, long_name, which = sys.argv[1:5]
name = {"MOVIE": "sample-flog.mov", "PHOTO": "sample-photo.png", "LONG": long_name, "GOPRO": "sample-gopro.mov",
        "RAW": "sample-d300.nef"}[which]
value = json.load(open(os.path.join(support, "grades.json"))).get(os.path.join(samples, name), {})
for key in sys.argv[5:]:
    value = value[int(key)] if isinstance(value, list) else value.get(key, {})
print(value)
PY
}

# The CI display is small: hide the Dock and fit the window to the screen.
defaults write com.apple.dock autohide -bool true && killall Dock
SCREEN="$(osascript -e 'tell application "Finder" to get bounds of window of desktop' | tr -d ' ')"
SCREEN_W="$(echo "$SCREEN" | cut -d, -f3)"
SCREEN_H="$(echo "$SCREEN" | cut -d, -f4)"
echo "screen: ${SCREEN_W:-?} x ${SCREEN_H:-?}"
WIN_W="${SCREEN_W:-1024}"
WIN_H="$(( ${SCREEN_H:-768} - 26 ))"
# Where the window really is and how large, read back after each resize: the system
# moves it below the menu bar and trims it to the screen.
WIN_X=0
WIN_Y=26
CUR_W="$WIN_W"
CUR_H="$WIN_H"

resize() {
  osascript -e "tell application \"System Events\" to tell (first process whose name is \"EVSColor\")
    set position of window 1 to {0, 26}
    set size of window 1 to {$1, $2}
  end tell" || echo "note: could not resize the window"
  sleep 1
  local frame
  frame="$(osascript -e 'tell application "System Events" to tell (first process whose name is "EVSColor")
    set p to position of window 1
    set s to size of window 1
    return ((item 1 of p) as text) & "," & ((item 2 of p) as text) & "," & ((item 1 of s) as text) & "," & ((item 2 of s) as text)
  end tell' 2>/dev/null)"
  if [[ "$frame" =~ ^-?[0-9]+,-?[0-9]+,[0-9]+,[0-9]+$ ]]; then
    IFS=, read -r WIN_X WIN_Y CUR_W CUR_H <<< "$frame"
  else
    echo "note: could not read the window frame ('$frame'); assuming the one asked for"
    CUR_W="$1"
    CUR_H="$2"
  fi
  echo "window: ${CUR_W} x ${CUR_H} at ${WIN_X}, ${WIN_Y}"
  place
}

# Where things are, for the pointer, in window points from the window's top-left corner.
# The inspector is 340 wide on the right. The left column holds the top bar (44), the
# viewer, the transport (44) and the strip (100). In the inspector, the histogram and
# tabs take 144; the Grade page's first dropdown and its sliders follow from that.
place() {
  LEFT_W=$(( CUR_W - 340 ))
  BAR_Y=22
  PRESETS_X=$(( LEFT_W - 123 ))
  ORIGINAL_X=$(( LEFT_W - 187 ))
  FIELD_X=$(( CUR_W - 124 ))
  PROFILE_Y=198
  # The third row of the Input section, 32 points a row: a raw file's Picture Control.
  PICTURE_Y=$(( PROFILE_Y + 64 ))
  ZOOM_Y=404
  EXPOSURE_Y=484
  EXPOSURE_ZERO_X=$(( CUR_W - 148 ))
  # The sample photo is 3:2 and is shown with 24 points around it; the radial mask's
  # centre starts 72% across and 20% down.
  IMAGE_W=$(( LEFT_W - 48 ))
  IMAGE_H=$(( IMAGE_W * 2 / 3 ))
  MASK_X=$(( 24 + IMAGE_W * 72 / 100 ))
  MASK_Y=$(( 44 + (CUR_H - 188 - IMAGE_H) / 2 + IMAGE_H / 5 ))
}

KEY_SPACE='tell application "System Events" to key code 49'
KEY_EXPORT='tell application "System Events" to keystroke "e" using command down'
KEY_RETURN='tell application "System Events" to key code 36'
KEY_ESCAPE='tell application "System Events" to key code 53'
KEY_DOWN='tell application "System Events" to key code 125'
KEY_RIGHT='tell application "System Events" to key code 124'

launch() {
  open "$APP" --args -ApplePersistenceIgnoreState YES "$@"
  sleep 6
  resize "$WIN_W" "$WIN_H"
}

press() {
  osascript -e "$1" || echo "note: could not send input"
  sleep "${2:-2}"
}

capture() {
  screencapture -x "$OUT/$1.png" || echo "note: screencapture failed for $1"
}

# With the pointer in the picture, for shots that are about hovering or dragging.
capture_pointer() {
  screencapture -x -C "$OUT/$1.png" || echo "note: screencapture failed for $1"
}

quit_app() {
  pkill -x EVSColor
  sleep 2
}

# Real mouse input. Positions are window points from the window's top-left corner.
pointer() {
  local command="$1"
  shift
  local args=()
  while [ "$#" -ge 2 ]; do
    args+=("$(( $1 + WIN_X ))" "$(( $2 + WIN_Y ))")
    shift 2
  done
  # What is left over is not a position: a key to hold, or how far to scroll.
  args+=("$@")
  "$POINTER" "$command" "${args[@]}" || echo "note: pointer $command failed"
  sleep "${POINTER_PAUSE:-1}"
}
"$POINTER" check

VIDEO_GRADE='{"MOVIE": {"input": {"profile": 1}, "basic": {"contrast": 10, "saturation": 8},
  "glow": {"amount": 45, "threshold": 70, "radius": 60}, "vignette": {"amount": 30}}}'
PHOTO_GRADE='{"PHOTO": {"basic": {"exposure": -0.3, "temperature": 15},
  "wheels": {"shadows": {"x": -0.2, "y": -0.25}, "highlights": {"x": 0.3, "y": 0.2}},
  "look": {"lut": "Warm Cool", "intensity": 80}, "blurVignette": {"amount": 70},
  "masks": [{"id": "'"$MASK_ID"'", "name": "Radial 1", "shape": "radial", "centerX": 0.72, "centerY": 0.2,
             "radiusX": 0.25, "radiusY": 0.2, "rotation": 15, "feather": 60, "exposure": -1.0, "saturation": 30},
            {"name": "Gradient 1", "shape": "linear", "centerY": 0.7, "radiusX": 0.25, "rotation": 180, "exposure": 0.6}]},
  "selectedMask": "'"$MASK_ID"'"}'

# ---- The component gallery: every control in every state.
launch -gallery 1
capture g1-basics
pointer click $(( CUR_W - 123 )) "$BAR_Y"
press "$KEY_DOWN" 1
press "$KEY_DOWN" 1
capture g1-menu-keyboard
press "$KEY_ESCAPE" 1
quit_app
launch -gallery 2
capture g2-controls
quit_app
launch -gallery 3
capture g3-overlays
quit_app

# ---- The app itself.
seed movie '{}'
launch -inspectorTab grade
capture 1-video-as-shot
quit_app

seed movie "$VIDEO_GRADE"
launch -inspectorTab grade
capture 2-video-flog-graded
pointer move "$ORIGINAL_X" "$BAR_Y"
POINTER_PAUSE=2 pointer move $(( ORIGINAL_X + 1 )) "$BAR_Y"
capture_pointer 2b-tooltip
pointer click "$PRESETS_X" "$BAR_Y"
capture 2c-presets-menu
press "$KEY_ESCAPE" 1
quit_app

seed movie '{"MOVIE": {"input": {"profile": 1}, "look": {"lut": "Warm Cool", "intensity": 100}}}'
launch -inspectorTab grade
press "$KEY_SPACE"
capture 3-video-playing
press "$KEY_SPACE" 1
quit_app

seed photo "$PHOTO_GRADE"
launch -inspectorTab grade
capture 4-photo-grade
# A dropdown, opened with the mouse and walked with the keyboard.
pointer click "$FIELD_X" "$PROFILE_Y"
press "$KEY_DOWN" 1
capture 4b-dropdown-open
press "$KEY_ESCAPE" 1
# Drag the Exposure slider two stops to the right and see what was saved.
BEFORE="$(saved PHOTO basic exposure)"
pointer move $(( EXPOSURE_ZERO_X - 5 )) "$EXPOSURE_Y"
capture_pointer 4c-slider-hover
pointer down $(( EXPOSURE_ZERO_X - 5 )) "$EXPOSURE_Y"
pointer dragto $(( EXPOSURE_ZERO_X + 26 )) "$EXPOSURE_Y"
capture_pointer 4d-slider-dragging
pointer up $(( EXPOSURE_ZERO_X + 26 )) "$EXPOSURE_Y"
sleep 2
capture 4e-slider-after
quit_app
echo "::notice title=Slider drag with a real mouse::exposure $BEFORE -> $(saved PHOTO basic exposure) (expected about 1.69)"

# The colour mixer sits further down the Grade page. The picture as it is, then with its
# orange turned towards yellow and its blue made darker.
INSPECTOR_X=$(( CUR_W - 170 ))
seed photo '{}'
launch -inspectorTab grade
pointer scroll "$INSPECTOR_X" 500 330
capture 4f-mixer-before
quit_app
seed photo '{"PHOTO": {"mixer": {"orange": {"hue": 80, "saturation": 30}, "blue": {"hue": -40, "brightness": -50}}}}'
launch -inspectorTab grade
pointer scroll "$INSPECTOR_X" 500 330
capture 4g-mixer-orange-and-blue
quit_app

seed photo "$PHOTO_GRADE"
launch -inspectorTab effects
capture 5-photo-effects
quit_app
# Zoom blur: drag its centre on the picture, then switch it off and on again with the
# switch in its row, which is the first on the page.
seed photo '{"PHOTO": {"blur": {"amount": 45}, "vignette": {"amount": 40, "enabled": false}}}'
launch -inspectorTab effects
CENTER_X=$(( 24 + IMAGE_W / 2 ))
CENTER_Y=$(( 44 + (CUR_H - 188) / 2 ))
pointer move "$CENTER_X" "$CENTER_Y"
capture_pointer 5b-blur-zoom
pointer down "$CENTER_X" "$CENTER_Y"
pointer dragto $(( CENTER_X + IMAGE_W / 5 )) $(( CENTER_Y - IMAGE_H / 5 ))
pointer up $(( CENTER_X + IMAGE_W / 5 )) $(( CENTER_Y - IMAGE_H / 5 ))
sleep 2
capture 5c-blur-centre-moved
EFFECT_CENTER="$(saved PHOTO blur centerX), $(saved PHOTO blur centerY)"
pointer click $(( CUR_W - 30 )) 162
sleep 2
capture 5d-blur-switched-off
EFFECT_OFF="$(saved PHOTO blur enabled) with amount $(saved PHOTO blur amount)"
pointer click $(( CUR_W - 30 )) 162
sleep 2
EFFECT_ON="$(saved PHOTO blur enabled) with amount $(saved PHOTO blur amount)"
quit_app
seed photo '{"PHOTO": {"blur": {"amount": 40, "style": "spin"}, "haze": {"amount": 60}}}'
launch -inspectorTab effects
capture 5e-spin-and-haze
quit_app
seed photo '{"PHOTO": {"colorSplit": {"amount": 80}, "noise": {"amount": 60}}}'
launch -inspectorTab effects
capture 5f-split-and-noise
quit_app
# Echo: jump to the middle of the clip, where the earlier frames have to be read from the
# file, and step on by one.
seed movie '{"MOVIE": {"input": {"profile": 1}, "echo": {"amount": 100, "spacing": 100, "copies": 4}}}'
launch -inspectorTab effects
pointer click $(( (180 + LEFT_W - 84) / 2 )) $(( CUR_H - 122 ))
sleep 2
capture 5g-echo-after-a-jump
press "$KEY_RIGHT" 2
capture 5h-echo-one-frame-on
press "$KEY_SPACE" 2
capture 5i-echo-playing
quit_app
# The effects that move by themselves, in the middle of the clip. The glitch's seventh
# variation has a burst there.
seed movie '{"MOVIE": {"input": {"profile": 1}, "shake": {"amount": 70, "style": "hits"}, "leaks": {"amount": 60}}}'
launch -inspectorTab effects
pointer click $(( (180 + LEFT_W - 84) / 2 )) $(( CUR_H - 122 ))
sleep 2
capture 5j-shake-and-leaks
quit_app
seed movie '{"MOVIE": {"input": {"profile": 1}, "glitch": {"amount": 60, "frequency": 100, "variation": 7}}}'
launch -inspectorTab effects
pointer click $(( (180 + LEFT_W - 84) / 2 )) $(( CUR_H - 122 ))
sleep 2
capture 5k-glitch
quit_app
seed photo '{"PHOTO": {"glitch": {"amount": 60, "style": "tape"}, "film": {"dust": 80, "flicker": 40, "wobble": 40}}}'
launch -inspectorTab effects
capture 5l-tape-and-old-film-on-a-photo
quit_app
# Old film's dust by itself: on a photo, then at three moments of a clip, where its
# scratches come and go, then fine and coarse.
seed photo '{"PHOTO": {"film": {"dust": 80, "flicker": 0, "wobble": 0}}}'
launch -inspectorTab effects
capture 5n-old-film-dust
quit_app
seed movie '{"MOVIE": {"input": {"profile": 1}, "film": {"dust": 100, "flicker": 0, "wobble": 0}}}'
launch -inspectorTab effects
pointer scroll $(( CUR_W - 170 )) 500 420
capture 5o-old-film-on-a-clip
press "$KEY_RIGHT" 1
capture 5o2-one-frame-on
press "$KEY_RIGHT" 1
capture 5o3-two-frames-on
pointer click $(( (180 + LEFT_W - 84) / 2 )) $(( CUR_H - 122 ))
sleep 2
capture 5o4-in-the-middle
quit_app
for size in 0 100; do
  seed photo '{"PHOTO": {"film": {"dust": 80, "flicker": 0, "wobble": 0, "size": '"$size"'}}}'
  launch -inspectorTab effects
  capture "5p-old-film-size-$size"
  quit_app
  seed movie '{"MOVIE": {"input": {"profile": 1}, "glitch": {"amount": 60, "frequency": 100, "variation": 7, "size": '"$size"'}}}'
  launch -inspectorTab effects
  pointer click $(( (180 + LEFT_W - 84) / 2 )) $(( CUR_H - 122 ))
  sleep 2
  capture "5q-glitch-size-$size"
  quit_app
  seed photo '{"PHOTO": {"glitch": {"amount": 60, "style": "tape", "size": '"$size"'}, "leaks": {"amount": 60, "size": '"$size"'}}}'
  launch -inspectorTab effects
  capture "5r-tape-and-leaks-size-$size"
  quit_app
done
# ---- A change of speed: half speed over the middle of the three-second clip, eased in
# and out. Its bracket is over the timeline, whose track starts 186 from the left.
SPEED='"speed": {"enabled": true, "start": 0.75, "end": 2.25, "stops": -1, "shape": "sine"}'
TRACK_X=186
TRACK_W=$(( LEFT_W - 276 ))
MARKER_Y=$(( CUR_H - 136 ))
seed movie '{"MOVIE": {"input": {"profile": 1}, '"$SPEED"'}}'
launch -inspectorTab effects
capture s1-speed-ramp
# The end marker, at three quarters of the clip, dragged back to the half.
pointer move $(( TRACK_X + TRACK_W * 3 / 4 )) "$MARKER_Y"
capture_pointer s2-marker-hover
pointer down $(( TRACK_X + TRACK_W * 3 / 4 )) "$MARKER_Y"
pointer dragto $(( TRACK_X + TRACK_W / 2 )) "$MARKER_Y"
capture_pointer s3-marker-dragging
pointer up $(( TRACK_X + TRACK_W / 2 )) "$MARKER_Y"
sleep 2
press "$KEY_SPACE" 2
capture s4-playing-through-it
press "$KEY_SPACE" 1
quit_app
SPEED_DRAGGED="$(saved MOVIE speed end)"
# With no stretch yet: I in the middle of the clip and O at five sixths of it.
seed movie '{"MOVIE": {"input": {"profile": 1}}}'
launch -inspectorTab effects
pointer click $(( TRACK_X + TRACK_W / 2 )) $(( CUR_H - 122 ))
sleep 1
press 'tell application "System Events" to keystroke "i"' 1
capture s5-start-set-with-i
pointer click $(( TRACK_X + TRACK_W * 5 / 6 )) $(( CUR_H - 122 ))
sleep 1
press 'tell application "System Events" to keystroke "o"' 2
capture s6-end-set-with-o
quit_app
SPEED_KEYS="$(saved MOVIE speed start) to $(saved MOVIE speed end), enabled $(saved MOVIE speed enabled)"
# The custom shape, here speeding up, with film dirt that keeps its own pace.
seed movie '{"MOVIE": {"input": {"profile": 1}, "film": {"dust": 80},
  "speed": {"enabled": true, "start": 0.5, "end": 2.5, "stops": 1.5, "shape": "custom", "rampIn": 40, "rampOut": 20}}}'
launch -inspectorTab effects
capture s7-custom-shape
quit_app
# At an eighth of the speed over nearly all of the clip, the viewer plays it that slowly:
# a few seconds of playing get it less than a second into the clip.
seed movie '{"MOVIE": {"input": {"profile": 1},
  "speed": {"enabled": true, "start": 0.2, "end": 2.8, "stops": -3, "shape": "custom", "rampIn": 0, "rampOut": 0}}}'
launch -inspectorTab effects
press "$KEY_SPACE" 2
capture s8-playing-at-an-eighth
press "$KEY_SPACE" 1
capture s9-where-it-got-to
quit_app
echo "::notice title=Speed ramp::end marker dragged from 2.25 s to the middle: $SPEED_DRAGGED (expected about 1.5); I in the middle and O at five sixths: $SPEED_KEYS (expected about 1.5 to 2.5, True)"

# With a mask selected the camera rests, so the picture is as it would be without a shake.
seed movie '{"MOVIE": {"input": {"profile": 1}, "shake": {"amount": 100},
  "masks": [{"id": "'"$MASK_ID"'", "name": "Radial 1", "shape": "radial", "centerX": 0.6, "centerY": 0.3, "radiusX": 0.2, "radiusY": 0.25, "exposure": -1}]},
  "selectedMask": "'"$MASK_ID"'"}'
launch -inspectorTab masks
pointer click $(( (180 + LEFT_W - 84) / 2 )) $(( CUR_H - 122 ))
sleep 2
capture 5m-mask-while-shaking
quit_app
echo "::notice title=Effects::blur centre 0.5, 0.5 -> $EFFECT_CENTER (expected about 0.7, 0.3); its switch: $EFFECT_OFF (expected False, 45), then $EFFECT_ON (expected True, 45); $(grep -c 'echo: [1-9][0-9]* earlier frames read' "$OUT/window.log") times earlier frames were read for the echo (expected 2)"

seed photo "$PHOTO_GRADE"
launch -inspectorTab masks
capture 6-photo-masks
# The radial mask's centre handle: hover it, then drag it down and to the left.
pointer move "$MASK_X" "$MASK_Y"
capture_pointer 6b-mask-handle-hover
pointer down "$MASK_X" "$MASK_Y"
pointer dragto $(( MASK_X - 100 )) $(( MASK_Y + 100 ))
capture_pointer 6c-mask-dragging
pointer up $(( MASK_X - 100 )) $(( MASK_Y + 100 ))
sleep 2
capture 6d-mask-after
quit_app
echo "::notice title=Mask drag with a real mouse::centre 0.72, 0.2 -> $(saved PHOTO masks 0 centerX), $(saved PHOTO masks 0 centerY) (expected about 0.56, 0.44)"

# ---- The lens: straight lines as a GoPro bends them, straightened, and zoomed in.
seed chart '{}'
launch -inspectorTab grade
capture 6e-lens-as-shot
quit_app
seed chart '{"CHART": {"lens": {"mode": "wide"}}}'
launch -inspectorTab grade
capture 6f-lens-straightened
quit_app
# A clip that says it was shot in Wide opens straightened. Nothing is saved until
# something is changed, so its Zoom is then set by pressing in the middle of the slider.
seed gopro '{}'
launch -inspectorTab grade
capture 6g-lens-from-the-file
pointer down "$EXPOSURE_ZERO_X" "$ZOOM_Y"
pointer up "$EXPOSURE_ZERO_X" "$ZOOM_Y"
sleep 2
capture 6h-lens-zoomed
quit_app
echo "::notice title=Lens read from the file::$(saved GOPRO lens) (expected mode wide, amount 100, zoom about 50)"

# ---- A real export through the interface: dialog, save panel, then the written file.
export_through_ui() {
  local name="$1" file="$2"
  rm -f "$HOME/Documents/$file" "$HOME/Desktop/$file"
  launch -inspectorTab grade
  press "$KEY_EXPORT"
  capture "$name-dialog"
  press "$KEY_RETURN" 3
  capture "$name-save-panel"
  press "$KEY_RETURN" 1
  capture "$name-running"
  sleep "${3:-5}"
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

# With a change of speed first: the file is longer, and its sound is written again.
seed movie '{"MOVIE": {"input": {"profile": 1}, '"$SPEED"'}}'
export_through_ui 7s-speed-export "sample-flog graded.mov" 9
mv "$OUT/sample-flog graded.mov" "$OUT/sample-flog speed ramp.mov" 2>/dev/null

seed movie "$VIDEO_GRADE"
export_through_ui 7-video-export "sample-flog graded.mov"

seed photo "$PHOTO_GRADE"
export_through_ui 8-photo-export "sample-photo graded.jpg"

# ---- A Nikon D300 raw file. The app develops it itself and opens it through the
# Picture Control the camera was set to, which for the sample is Vivid.
seed raw '{}'
launch -inspectorTab grade
sleep 2
capture 8r-raw-as-shot
# Another Picture Control from the menu: down from Vivid to Monochrome.
pointer click "$FIELD_X" "$PICTURE_Y"
press "$KEY_DOWN" 1
capture 8s-raw-picture-controls
press "$KEY_DOWN" 1
press "$KEY_DOWN" 1
press "$KEY_DOWN" 1
press "$KEY_RETURN" 3
capture 8t-raw-monochrome
RAW_SAVED="profile $(saved RAW input profile), Picture Control $(saved RAW input pictureControl)"
# The profile menu, which offers the raw profile for this file; then Standard from it,
# which is the picture macOS makes of the file, if it can read it.
pointer click "$FIELD_X" "$PROFILE_Y"
press "$KEY_DOWN" 1
capture 8u-raw-profiles
press "$KEY_ESCAPE" 1
quit_app
echo "::notice title=Nikon D300 raw file::after choosing Monochrome in the menu the saved grade has $RAW_SAVED (expected profile 5, Picture Control monochrome)"

# A raw file holds more of the highlights than a picture: two stops down, the sky
# around the sun comes back. And the looks of the camera are in the LUT library.
seed raw '{"RAW": {"input": {"profile": 5, "pictureControl": "landscape"}, "basic": {"exposure": -2}}}'
launch -inspectorTab grade
sleep 2
capture 8v-raw-two-stops-down
# Its original is the camera's picture: the Picture Control without the grade.
grade_menu "Show Original"
capture 8w-raw-original
grade_menu "Show Graded" 1
quit_app
ls "$SUPPORT/LUTs" | grep -c "^Nikon D300 " | sed 's/^/Nikon D300 looks in the LUT library: /'

seed raw '{"RAW": {"input": {"profile": 5, "pictureControl": "landscape"}, "basic": {"exposure": -0.5}}}'
export_through_ui 8x-raw-export "sample-d300 graded.jpg"

# ---- Content that tries to break the layout: a very long file name and LUT name, the
# most masks a file can have, and the smallest window.
EIGHT_MASKS="$(python3 - "$LONG_LUT" <<'PY'
import json, sys
masks = []
for i in range(8):
    shape = ["radial", "linear", "none"][i % 3]
    masks.append({
        "name": ["Radial", "Gradient", "Luminance"][i % 3] + " %d" % (i // 3 + 1) + (" with a much longer name than usual" if i == 4 else ""),
        "shape": shape, "enabled": i != 5, "centerX": 0.2 + 0.08 * i, "centerY": 0.3 + 0.05 * i,
        "radiusX": 0.15, "radiusY": 0.12, "exposure": 0.2 * (i - 3),
        "lumaEnabled": shape == "none", "lumaLow": 60, "lumaHigh": 100})
masks[0]["id"] = "11111111-2222-3333-4444-555555555555"
print(json.dumps({"LONG": {"basic": {"exposure": -1.25, "contrast": -100, "temperature": 100},
                           "look": {"lut": sys.argv[1], "intensity": 55}, "masks": masks},
                  "selectedMask": "11111111-2222-3333-4444-555555555555"}))
PY
)"
seed long "$EIGHT_MASKS"
launch -inspectorTab masks
capture 9-long-names-eight-masks
quit_app
launch -inspectorTab grade
resize 940 600
capture 9b-smallest-window
quit_app

# ---- Motion, best effort: a short screen recording while a menu and a dialog open and
# close, to be pulled apart into frames afterwards.
seed movie "$VIDEO_GRADE"
launch -inspectorTab grade
screencapture -x -v -V 7 "$OUT/motion.mov" &
RECORDER=$!
( sleep 16; kill "$RECORDER" 2>/dev/null ) &
sleep 1.5
POINTER_PAUSE=0 pointer click "$PRESETS_X" "$BAR_Y"
sleep 1
press "$KEY_ESCAPE" 1
press "$KEY_EXPORT" 1.2
press "$KEY_ESCAPE" 1
wait "$RECORDER" || echo "note: the screen recording did not finish cleanly"
ls -la "$OUT/motion.mov" 2>/dev/null || echo "note: no screen recording was written"
quit_app

# ---- The keyboard alone. With "Keyboard navigation" switched on, Tab moves from control
# to control and each shows where focus is; the arrow keys move a focused slider.
KEY_TAB='tell application "System Events" to key code 48'
KEY_BACKTAB='tell application "System Events" to key code 48 using shift down'
capture_small() {
  screencapture -x -t jpg "$OUT/$1.jpg" || echo "note: screencapture failed for $1"
}
defaults write NSGlobalDomain AppleKeyboardUIMode -int 2

# Space still plays the clip while the picture has focus.
seed movie "$VIDEO_GRADE"
launch -inspectorTab grade
press "$KEY_SPACE" 1
capture_small k-space-plays
press "$KEY_SPACE" 1
quit_app

# Tab through the Grade page, pressing the right arrow at every stop: each slider that
# is reached moves by one step, and nothing else changes.
seed photo "$PHOTO_GRADE"
launch -inspectorTab grade
for i in $(seq 1 40); do
  press "$KEY_TAB" 0.3
  press "$KEY_RIGHT" 0.3
  capture_small "k-grade-$(printf %02d "$i")"
done
quit_app
echo "::notice title=Keyboard alone::after Tab and right arrow at 40 stops, Light and Colour are $(saved PHOTO basic) (they started as exposure -0.3, temperature 15, the rest 0)"

# The same page with Tab alone, twice round, to see the whole order and that every
# stop is reached again after the inspector has scrolled.
seed photo "$PHOTO_GRADE"
launch -inspectorTab grade
for i in $(seq 1 110); do
  press "$KEY_TAB" 0.25
  capture_small "k-order-$(printf %02d "$i")"
done
quit_app

# And backwards: down to the bottom of the inspector, then Shift-Tab out of it again.
seed photo "$PHOTO_GRADE"
launch -inspectorTab grade
for i in $(seq 1 43); do
  press "$KEY_TAB" 0.2
done
for i in $(seq 1 45); do
  press "$KEY_BACKTAB" 0.25
  capture_small "k-back-$(printf %02d "$i")"
done
quit_app

# Tab through the Masks page: rows, their buttons, the switch and the shape choice.
seed photo "$PHOTO_GRADE"
launch -inspectorTab masks
for i in $(seq 1 30); do
  press "$KEY_TAB" 0.3
  if [ "$i" -ge 12 ]; then
    capture_small "k-masks-$(printf %02d "$i")"
  fi
done
quit_app

# With a dialog open, Tab stays inside it.
seed movie "$VIDEO_GRADE"
launch -inspectorTab grade
press "$KEY_EXPORT" 2
for i in $(seq 1 13); do
  press "$KEY_TAB" 0.3
  capture_small "k-dialog-$(printf %02d "$i")"
done
press "$KEY_ESCAPE" 1
quit_app
defaults write NSGlobalDomain AppleKeyboardUIMode -int 0

# ---- Speed: one slider dragged back and forth, on a photo and on a video. The app times
# the drag itself and writes the figures to its log, which is read at the end.
# speed_drag [height of the slider], Exposure unless another is given.
speed_drag() {
  local y="${1:-$EXPOSURE_Y}"
  POINTER_PAUSE=0 pointer down "$EXPOSURE_ZERO_X" "$y"
  for leg in 1 2 3 4; do
    POINTER_PAUSE=0 pointer dragto $(( EXPOSURE_ZERO_X + 70 )) "$y"
    POINTER_PAUSE=0 pointer dragto $(( EXPOSURE_ZERO_X - 70 )) "$y"
  done
  POINTER_PAUSE=0 pointer dragto "$EXPOSURE_ZERO_X" "$y"
  pointer up "$EXPOSURE_ZERO_X" "$y"
  sleep 1
}
seed photo "$PHOTO_GRADE"
launch -inspectorTab grade
speed_drag
quit_app
seed movie "$VIDEO_GRADE"
launch -inspectorTab grade
speed_drag
quit_app
# And once more on the photo with the interface's grain switched off, to see what it costs.
seed photo "$PHOTO_GRADE"
launch -inspectorTab grade -grain NO
speed_drag
quit_app
# And the lens's Zoom, which works out a new lens table at every step, on the lens that
# takes the most working out.
seed photo '{"PHOTO": {"lens": {"mode": "hyperView"}}}'
launch -inspectorTab grade
speed_drag "$ZOOM_Y"
quit_app
# And with the heaviest effects on, on a photo and on a video.
HEAVY='"blur": {"amount": 60}, "haze": {"amount": 50}, "glow": {"amount": 40}, "colorSplit": {"amount": 50}, "noise": {"amount": 40}'
seed photo '{"PHOTO": {'"$HEAVY"'}}'
launch -inspectorTab grade
speed_drag
quit_app
seed movie '{"MOVIE": {"input": {"profile": 1}, "echo": {"amount": 60}, '"$HEAVY"'}}'
launch -inspectorTab grade
speed_drag
quit_app

# And with all of them.
seed movie '{"MOVIE": {"input": {"profile": 1}, "echo": {"amount": 60}, "shake": {"amount": 60}, "leaks": {"amount": 50},
  "glitch": {"amount": 50, "style": "tape"}, "film": {"dust": 60, "flicker": 40, "wobble": 40}, '"$HEAVY"'}}'
launch -inspectorTab grade
speed_drag
quit_app

# ---- On the press: a menu opens and a thumbnail is chosen as the mouse button goes down,
# before it comes back up. A thumbnail's remove button must not also choose that file.
session_now() {
  python3 - "$SUPPORT" <<'PY'
import json, os, sys
s = json.load(open(os.path.join(sys.argv[1], "session.json")))
print("%s selected, %d files" % (os.path.basename(s.get("selected") or "nothing")[:22], len(s.get("files", []))))
PY
}
seed long '{}'
launch -inspectorTab grade
pointer down "$PRESETS_X" "$BAR_Y"
capture_pointer p1-menu-while-pressed
pointer up "$PRESETS_X" "$BAR_Y"
capture p2-menu-after-release
press "$KEY_ESCAPE" 1
# Pictures are 96 wide and 108 apart, the first 16 from the left; their remove buttons
# sit in the top right corner.
THUMB_Y=$(( CUR_H - 57 ))
pointer down 64 "$THUMB_Y"
PRESSED="$(session_now)"
capture_pointer p3-thumbnail-while-pressed
pointer up 64 "$THUMB_Y"
pointer move 208 $(( CUR_H - 72 ))
capture_pointer p4-remove-hover
pointer click 208 $(( CUR_H - 72 ))
sleep 1
echo "::notice title=On the press::with the button still down on the first thumbnail: $PRESSED (expected sample-flog.mov, 3 files); after its neighbour's remove button: $(session_now) (expected sample-flog.mov, 2 files)"
capture p5-after-remove
quit_app

# ---- A grade copied from one file onto others. The third file has a grade, an effect and
# a mask. Its thumbnail's menu copies them; the first two files are then selected
# together and everything is pasted onto both.
SOURCE_GRADE='{"LONG": {"basic": {"exposure": 0.7, "saturation": 40}, "mixer": {"orange": {"hue": 50}}, "glow": {"amount": 60},
  "masks": [{"name": "Radial 1", "shape": "radial", "centerX": 0.3, "centerY": 0.4, "radiusX": 0.2, "radiusY": 0.2, "exposure": -1.5}]},
  "MOVIE": {"input": {"profile": 1}}}'
pasted() {
  echo "exposure $(saved "$1" basic exposure), orange $(saved "$1" mixer orange hue), glow $(saved "$1" glow amount), $(saved "$1" masks | grep -o "'name'" | wc -l | tr -d ' ') masks, profile $(saved "$1" input profile)"
}
seed long "$SOURCE_GRADE"
launch -inspectorTab grade
THUMB_Y=$(( CUR_H - 57 ))
pointer rightclick 280 "$THUMB_Y"
capture c1-thumbnail-menu
press "$KEY_DOWN" 0.5
press "$KEY_RETURN" 1
pointer click 64 "$THUMB_Y"
pointer click 172 "$THUMB_Y" command
capture c2-two-files-selected
osascript -e 'tell application "System Events" to tell (first process whose name is "EVSColor") to click menu bar item "Grade" of menu bar 1' > /dev/null
sleep 1
capture c3-grade-menu
press "$KEY_ESCAPE" 1
press 'tell application "System Events" to keystroke "v" using {command down, shift down}' 2
capture c4-pasted-onto-both
quit_app
PASTED_ALL="the clip: $(pasted MOVIE); the photo: $(pasted PHOTO)"
# Only the effects, onto the one file that is selected, which is the photo; the toast's
# Undo is not there for a paste that the Edit menu's Undo takes back.
seed long "$SOURCE_GRADE"
launch -inspectorTab effects
grade_menu "Copy Grade" 1
# After the ⌘-click and the ⇧⌘V above: a key the system still took to be held would make
# this plain click add the photo to the selection, and not show it by itself.
echo "before the plain click: $("$POINTER" keys 2>&1)"
pointer click 172 "$THUMB_Y"
SELECTED_ALONE="$(session_now)"
grade_menu "Paste Effects Only"
capture c5-effects-only
quit_app
PASTED_EFFECTS="$(pasted PHOTO)"
# And only the masks, onto all three.
seed long "$SOURCE_GRADE"
launch -inspectorTab masks
grade_menu "Copy Grade" 1
grade_menu "Select All Files" 1
grade_menu "Paste Masks Only onto 3 Files" 3
capture c6-masks-onto-all
quit_app
PASTED_MASKS="$(pasted PHOTO)"
echo "::notice title=Copy and paste between files::all onto two: $PASTED_ALL (expected exposure 0.7, orange 50, glow 60 and 1 mask on both, and the clip still with profile 1)%0Aeffects only: $PASTED_EFFECTS (expected exposure 0, orange 0, glow 60, 0 masks)%0Amasks only onto three: $PASTED_MASKS (expected exposure 0, orange 0, glow 0, 1 mask)"
expect_equal "paste all onto two files" "$PASTED_ALL" \
  "the clip: exposure 0.7, orange 50, glow 60, 1 masks, profile 1; the photo: exposure 0.7, orange 50, glow 60, 1 masks, profile 0"
expect_equal "a plain click after a ⌘-click shows that file by itself" "$SELECTED_ALONE" "sample-photo.png selected, 3 files"
expect_equal "paste effects only" "$PASTED_EFFECTS" "exposure 0, orange 0, glow 60, 0 masks, profile 0"
expect_equal "paste masks only onto three files" "$PASTED_MASKS" "exposure 0, orange 0, glow 0, 1 masks, profile 0"

# ---- Focus mode: full screen shows the picture alone, and the panels come in from the
# right and bottom edges of the screen. In full screen the window starts at the screen's
# top-left corner.
# The same switch the green window button throws. (The keyboard shortcut for it differs
# between macOS versions.)
enter_full_screen() {
  osascript -e 'tell application "System Events" to tell (first process whose name is "EVSColor") to set value of attribute "AXFullScreen" of window 1 to true' \
    || echo "note: could not enter full screen"
  sleep "${1:-4}"
}
KEY_FOCUS='tell application "System Events" to keystroke "f" using {command down, shift down}'
defaults delete com.evs.color focusHintsShown 2>/dev/null
defaults delete com.evs.color hidesPanelsInFullScreen 2>/dev/null
full_screen_frame() {
  WIN_X=0
  WIN_Y=0
  CUR_W="${SCREEN_W:-1024}"
  CUR_H="${SCREEN_H:-768}"
  place
}
seed photo "$PHOTO_GRADE"
launch -inspectorTab grade
enter_full_screen 4
full_screen_frame
pointer move 400 300
capture f1-focus
pointer move $(( CUR_W - 1 )) 400
capture f2-inspector-in
pointer down $(( EXPOSURE_ZERO_X - 5 )) "$EXPOSURE_Y"
pointer dragto $(( EXPOSURE_ZERO_X + 26 )) "$EXPOSURE_Y"
capture_pointer f3-inspector-dragging
pointer up $(( EXPOSURE_ZERO_X + 26 )) "$EXPOSURE_Y"
pointer move 400 300
sleep 2
capture f4-picture-again
# Six points short of the edge: inside the zone that calls the panel, without pressing
# the pointer into the edge itself, which is what calls the Dock.
pointer move 400 $(( CUR_H - 6 ))
capture f5-bottom-in
# And pressed into the edge, to see what the Dock does there.
pointer move 400 $(( CUR_H - 1 ))
sleep 1
capture f5b-bottom-edge
pointer move 400 300
sleep 2
pointer move 400 0
sleep 2
capture f6-menu-bar
pointer move 400 300
sleep 2
press "$KEY_FOCUS" 2
capture f7-panels-kept
press "$KEY_FOCUS" 2
capture f8-focus-again
# The panels are out of view: Tab must not wander into them. If it did, the right arrow
# would move whichever slider it landed on.
for i in 1 2 3 4 5 6; do
  press "$KEY_TAB" 0.3
  press "$KEY_RIGHT" 0.3
done
sleep 2
capture f8b-after-tab
HIDDEN="$(saved PHOTO basic)"
press "$KEY_ESCAPE" 4
capture f9-back-in-a-window
quit_app
echo "::notice title=Focus mode::a slider dragged in the inspector brought in from the edge: exposure -0.3 -> $(saved PHOTO basic exposure) (expected about 1.69). After six Tabs and right arrows with the panels hidden, Light and Colour were $HIDDEN (expected exposure about 1.69, temperature 15, nothing else)"

# The same on video, recorded: into full screen, each panel in and out, and back.
seed movie "$VIDEO_GRADE"
launch -inspectorTab grade
screencapture -x -v -V 23 "$OUT/motion-focus.mov" &
RECORDER=$!
( sleep 36; kill "$RECORDER" 2>/dev/null ) &
sleep 2
enter_full_screen 3
full_screen_frame
POINTER_PAUSE=0 pointer move $(( CUR_W - 1 )) 400
sleep 1.3
POINTER_PAUSE=0 pointer move 400 300
sleep 1.6
POINTER_PAUSE=0 pointer move 400 $(( CUR_H - 6 ))
sleep 1.3
POINTER_PAUSE=0 pointer move 400 300
sleep 1.6
press "$KEY_ESCAPE" 2
wait "$RECORDER" || echo "note: the screen recording did not finish cleanly"
ls -la "$OUT/motion-focus.mov" 2>/dev/null || echo "note: no screen recording was written"
quit_app

# ---- Reduce Motion, best effort: a menu, a dialog and a focus-mode panel recorded with
# the system setting on. The setting lives in a protected domain, so it may be refused.
if defaults write com.apple.universalaccess reduceMotion -bool true 2>/dev/null; then
  sleep 1
  seed photo "$PHOTO_GRADE"
  launch -inspectorTab grade
  screencapture -x -v -V 23 "$OUT/motion-reduced.mov" &
  RECORDER=$!
  ( sleep 36; kill "$RECORDER" 2>/dev/null ) &
  sleep 1.5
  POINTER_PAUSE=0 pointer click "$PRESETS_X" "$BAR_Y"
  sleep 1
  press "$KEY_ESCAPE" 1
  press "$KEY_EXPORT" 1.2
  press "$KEY_ESCAPE" 1
  enter_full_screen 3
  full_screen_frame
  POINTER_PAUSE=0 pointer move $(( CUR_W - 1 )) 400
  sleep 1.3
  POINTER_PAUSE=0 pointer move 400 300
  sleep 1.6
  press "$KEY_ESCAPE" 2
  wait "$RECORDER" || echo "note: the screen recording did not finish cleanly"
  quit_app
  defaults write com.apple.universalaccess reduceMotion -bool false
else
  echo "note: the runner refused the Reduce Motion setting"
fi

# ---- Nothing open.
python3 - "$SUPPORT" <<'PY'
import json, os, sys
json.dump({"files": []}, open(os.path.join(sys.argv[1], "session.json"), "w"))
PY
launch
capture 10-empty
quit_app

sleep 2
kill "$LOG_STREAM" 2>/dev/null
# GitHub shows only ten notices from one step, so the app's own figures share two.
# The timed drags are the only ones with this many steps, and come in this order.
SPEED_LABELS=("photo" "video" "photo with the grain switched off" "lens zoom on a photo" "photo with five effects" "video with six effects" "video with ten effects")
SPEED_INDEX=0
SPEED=""
while read -r line; do
  SPEED="$SPEED${SPEED:+%0A}${SPEED_LABELS[$SPEED_INDEX]:-other}: $line"
  SPEED_INDEX=$(( SPEED_INDEX + 1 ))
done < <(grep -o 'drag: [89][0-9] changes.*' "$OUT/window.log")
echo "::notice title=Speed of a drag::${SPEED:-no timed drag was logged}"
LAUNCHES="$(grep -o 'first picture [0-9]* ms' "$OUT/window.log" | awk '
  { n += 1; s += $3; if (min == "" || $3 < min) min = $3; if ($3 > max) max = $3 }
  END { if (n) printf "%d launches to a first picture: fastest %d ms, mean %d ms, slowest %d ms", n, min, s / n, max }')"
if [ "$MOTION_DEFAULT" = unset ]; then
  defaults delete com.apple.universalaccess reduceMotion 2>/dev/null
else
  defaults write com.apple.universalaccess reduceMotion -bool "$MOTION_DEFAULT" 2>/dev/null
fi
echo "::notice title=From the app's log::${LAUNCHES:-no launch was timed}%0Awindow set up $(grep -c 'window chrome attached' "$OUT/window.log") times; macOS moved its buttons and the app put them back $(grep -c 'window buttons put back' "$OUT/window.log") times%0AReduce Motion: the runner came with it set to '$MOTION_DEFAULT'; the app saw it off $(grep -c 'reduce motion is off' "$OUT/window.log") times and on $(grep -c 'reduce motion is on' "$OUT/window.log") times"

# Said last: without this line the checks above may not all have run.
passed "the script ran to its end"
ls -la "$OUT"
