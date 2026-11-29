#!/usr/bin/env bash
# Optional: iPhone pictures for the README, from the native app's debug fixtures.
#
# Builds the Debug app for the simulator, installs it on the booted iPhone simulator, then
# launches it on a few fixture accounts (made-up people, nothing from a server) in light and
# dark and screenshots each launch screen. It also records one short clip. The files land in
# docs/media/ as ios-*.png and ios-clip.mp4.
#
# simctl cannot tap, so only what a fixture opens on is captured; other screens need a UI
# test. Needs Xcode (see apps/apple/README.md) and a booted iPhone simulator that nothing else
# is using:
#
#   xcrun simctl boot "iPhone 17"     # or any installed iPhone
#   scripts/demo-capture-ios.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/docs/media"
DD="${BELAY_DERIVED_DATA:-$HOME/belay-dd}"
BUNDLE=cloud.libresoftware.belay
# The clock the web demo stands on too: Wednesday 7 October 2026, 6 p.m.
NOW="${BELAY_DEMO_NOW:-2026-10-07T18:00:00}"
# Fixture modes from apps/apple/Belay/Debug/Fixture.swift: twelve weeks of sessions, a weight
# trend, and a session open on its first work set.
MODES=(${BELAY_DEMO_MODES:-weeks trend workSet})

booted=$(xcrun simctl list devices booted | grep -c "(Booted)" || true)
if [ "$booted" -ne 1 ]; then
  echo "Boot exactly one iPhone simulator first (found $booted booted)." >&2
  exit 1
fi

mkdir -p "$OUT"
xcodebuild -project "$ROOT/apps/apple/Belay.xcodeproj" -scheme Belay -configuration Debug \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath "$DD" CODE_SIGNING_ALLOWED=NO build -quiet
xcrun simctl install booted "$DD/Build/Products/Debug-iphonesimulator/Belay.app"

# A tidy status bar: full signal and battery, the classic 9:41.
xcrun simctl status_bar booted override --time 9:41 --batteryState charged --batteryLevel 100 \
  --cellularBars 4 --wifiBars 3

launch() {
  xcrun simctl launch --terminate-running-process booted "$BUNDLE" \
    -AppleLanguages "(en)" -AppleLocale en_US -BelayFixture "$1" -BelayNow "$NOW" >/dev/null
  sleep "${BELAY_DEMO_WAIT:-4}"
}

for appearance in light dark; do
  xcrun simctl ui booted appearance "$appearance"
  for mode in "${MODES[@]}"; do
    launch "$mode"
    xcrun simctl io booted screenshot --type=png "$OUT/ios-$mode-$appearance.png" >/dev/null
    echo "  ios-$mode-$appearance.png"
  done
done

# A short clip of a cold launch on the open session, recorded then cut to a small MP4.
xcrun simctl ui booted appearance light
raw="$(mktemp -d)/raw.mov"
xcrun simctl io booted recordVideo --codec=h264 --force "$raw" &
recorder=$!
sleep 1
launch workSet
sleep 4
kill -INT "$recorder"
wait "$recorder" || true
ffmpeg -y -v error -i "$raw" -vf "scale=390:-2,fps=24" -c:v libx264 -crf 26 -pix_fmt yuv420p \
  -movflags +faststart -an "$OUT/ios-clip.mp4"
echo "  ios-clip.mp4"

xcrun simctl status_bar booted clear
