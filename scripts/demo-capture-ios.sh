#!/usr/bin/env bash
# The README's iPhone pictures, from the native app's `demo` debug fixture (made-up figures).
#
#   pnpm demo:capture:ios
#
# Creates a simulator of its own (deleted at the end), builds the app and its UI tests once, then
# runs only DemoCaptureTests with BELAY_DEMO_CAPTURE=1: it walks Home, the program, the history,
# Body, Tools, Settings, a session with its rest running and a summary, in light and dark, and
# Home and the session once at a large text size. The simulator and the app both run in English
# (United States). The screenshots it keeps are exported from the
# result bundle into docs/media/ as iphone-<screen>-<light|dark|large>.png. A clip of a session is
# recorded from the simulator meanwhile (iphone-clip.gif and .mp4), then the hero and the social
# preview are composed again from the new pictures.
#
# Needs Xcode (see apps/apple/README.md), ffmpeg and the web workspace installed (pnpm install).
# It waits while another xcodebuild runs or the 1-minute load is 12 or more, and runs niced.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/docs/media"
WORK="$(mktemp -d -t belay-ios-demo)"
DD="${BELAY_DERIVED_DATA:-$WORK/dd}"
DEVICE_TYPE="${BELAY_DEMO_DEVICE:-iPhone 17 Pro}"
GATE="${BELAY_LOAD_GATE:-12}"
PROJECT="$ROOT/apps/apple/Belay.xcodeproj"

wait_for_quiet() {
  while pgrep -x xcodebuild >/dev/null ||
    [ "$(sysctl -n vm.loadavg | awk '{print int($2)}')" -ge "$GATE" ]; do
    echo "waiting: another xcodebuild runs or the load is $GATE or more"
    sleep 120
  done
}

UDID="$(xcrun simctl create belay-demo "$DEVICE_TYPE")"
cleanup() {
  xcrun simctl shutdown "$UDID" >/dev/null 2>&1 || true
  xcrun simctl delete "$UDID" >/dev/null 2>&1 || true
  rm -rf "$WORK"
}
trap cleanup EXIT
xcrun simctl boot "$UDID"
xcrun simctl bootstatus "$UDID" -b >/dev/null
# English and the US region for the whole simulator, read at the next boot. The simulator takes
# the Mac's 24-hour clock unless told otherwise: a US phone writes 5:30.
sim_default() { xcrun simctl spawn "$UDID" defaults write -g "$@"; }
sim_default AppleLanguages -array en
sim_default AppleLocale -string en_US
sim_default AppleICUForce24HourTime -bool false
sim_default AppleICUForce12HourTime -bool true
xcrun simctl shutdown "$UDID"
xcrun simctl boot "$UDID"
xcrun simctl bootstatus "$UDID" -b >/dev/null
# The demo account's clock, 17:30 here, given as the instant it is: a bare time is written 24-hour.
at="$(date -j -f "%Y-%m-%d %H:%M:%S" "2026-10-07 17:30:00" +%s)"
xcrun simctl status_bar "$UDID" override --time "$(date -u -r "$at" +%Y-%m-%dT%H:%M:%S.000Z)" --batteryState charged --batteryLevel 100 \
  --cellularBars 4 --wifiBars 3

xcode() {
  nice -n 10 xcodebuild -project "$PROJECT" -scheme Belay -configuration Debug \
    -destination "platform=iOS Simulator,id=$UDID" -derivedDataPath "$DD" "$@"
}

wait_for_quiet
echo "building the app and its UI tests"
xcode CODE_SIGNING_ALLOWED=NO build-for-testing -quiet

capture() { # result bundle, then the tests to run
  local bundle="$1"
  shift
  local only=()
  for t in "$@"; do only+=("-only-testing:BelayUITests/DemoCaptureTests/$t"); done
  wait_for_quiet
  TEST_RUNNER_BELAY_DEMO_CAPTURE=1 xcode test-without-building -resultBundlePath "$bundle" \
    "${only[@]}" -quiet
}

echo "taking the screenshots"
# The appearance is the simulator's own: set from here, the app follows it.
xcrun simctl ui "$UDID" appearance light
capture "$WORK/light.xcresult" testLight testLargeText
xcrun simctl ui "$UDID" appearance dark
capture "$WORK/dark.xcresult" testDark
xcrun simctl ui "$UDID" appearance light
mkdir -p "$OUT" "$WORK/attachments"
for result in light dark; do
  xcrun xcresulttool export attachments --path "$WORK/$result.xcresult" --output-path "$WORK/attachments/$result"
done
# The manifest maps each exported file to the attachment's name, followed by an index and an id.
python3 - "$WORK/attachments" "$OUT" <<'PY'
import json, os, re, shutil, subprocess, sys
root, out = sys.argv[1], sys.argv[2]
for src, test in [(os.path.join(root, d), t) for d in sorted(os.listdir(root))
                  for t in json.load(open(os.path.join(root, d, "manifest.json")))]:
    for a in test.get("attachments", []):
        m = re.match(r"(iphone-[a-z]+-(?:light|dark|large))", a.get("suggestedHumanReadableName", ""))
        if not m:
            continue
        target = os.path.join(out, m.group(1) + ".png")
        shutil.copyfile(os.path.join(src, a["exportedFileName"]), target)
        # 3x is more than a README needs: 1.5x in 256 colours stays sharp at a tenth of the weight.
        subprocess.run(["sips", "--resampleWidth", "603", target], check=True, capture_output=True)
        subprocess.run(["ffmpeg", "-y", "-v", "error", "-i", target, "-vf",
                        "split[a][b];[a]palettegen=stats_mode=full[p];[b][p]paletteuse=dither=sierra2_4a",
                        target + ".tmp.png"], check=True)
        os.replace(target + ".tmp.png", target)
        print("  " + os.path.basename(target))
PY

echo "recording the clip"
raw="$WORK/clip.mov"
marks="$WORK/marks.txt"
xcrun simctl io "$UDID" recordVideo --codec=h264 --force "$raw" >/dev/null 2>&1 &
recorder=$!
began="$(python3 -c 'import time; print(time.time())')"
sleep 2
TEST_RUNNER_BELAY_DEMO_MARKS="$marks" capture "$WORK/clip.xcresult" testClip
kill -INT "$recorder"
wait "$recorder" || true
# The test marks when the cover opens and when it is done: the clip keeps that stretch only.
read -r from length < <(python3 - "$marks" "$began" <<'PY'
import sys
marks = dict(line.split() for line in open(sys.argv[1]))
began = float(sys.argv[2])
start = float(marks["start"]) - began - 0.3
print(f"{max(start, 0):.2f} {float(marks['end']) - float(marks['start']) + 0.3:.2f}")
PY
)
cut=(-ss "$from" -t "$length" -i "$raw")
ffmpeg -y -v error "${cut[@]}" -vf "scale=390:-2,fps=24" -c:v libx264 -preset slow -crf 27 \
  -pix_fmt yuv420p -movflags +faststart -an "$OUT/iphone-clip.mp4"
ffmpeg -y -v error "${cut[@]}" -vf "fps=10,scale=300:-1:flags=lanczos,palettegen=stats_mode=diff" \
  "$WORK/palette.png"
ffmpeg -y -v error "${cut[@]}" -i "$WORK/palette.png" -lavfi \
  "fps=10,scale=300:-1:flags=lanczos[x];[x][1:v]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle" \
  "$OUT/iphone-clip.gif"
echo "  iphone-clip.gif, iphone-clip.mp4"

echo "composing the hero and the social preview"
(cd "$ROOT" && pnpm exec tsx apps/web/demo/compose.ts)
