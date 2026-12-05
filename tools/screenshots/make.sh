#!/bin/zsh
# Regenerates the App Store screenshots in docs/screenshots (2880×1800 JPEG).
# Play music first (any app) so the ring has something to move to; your running RingVisz is restarted.
# Uses the Debug build with RINGVISZ_DEMO=1, which shows a made-up track ("Neon Drift" by Aurora Lines) with a generated
# cover instead of what's really playing, so no third-party titles or artwork end up in the screenshots.
# Settings are passed as launch arguments, which macOS applies for that launch only, so your saved settings stay as
# they are. Needs Screen Recording permission for the terminal.
set -euo pipefail
cd "$(dirname "$0")/../.."
ROOT=$PWD
WORK=$(mktemp -d)
OUT=$ROOT/docs/screenshots
APP=$ROOT/build/DerivedData/Build/Products/Debug/RingVisz.app
xcodebuild -project RingVisz.xcodeproj -scheme RingVisz -configuration Debug -derivedDataPath build/DerivedData \
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual build -quiet
swiftc -O -o $WORK/winid tools/screenshots/winid.swift
swiftc -O -o $WORK/compose tools/screenshots/compose.swift
swiftc -O -o $WORK/desktop tools/screenshots/desktop.swift
mkdir -p $OUT
R='<real>'; E='</real>'

# capture <name> <side> <settings...>: relaunch with overrides, grab the ring window a few times, print the busiest frame.
capture() {
  local name=$1 side=$2; shift 2
  pkill -x RingVisz || true; sleep 1
  open -n --env RINGVISZ_DEMO=1 $APP --args -"NSWindow Frame RingViszPanel" "464 158 $side $side 0 0 1728 1117 " -size "${R}$side$E" "$@"
  sleep 6
  local id=$($WORK/winid)
  for i in 1 2 3 4 5 6; do screencapture -x -o -l $id $WORK/$name-$i.png; sleep 0.35; done
  ls -S $WORK/$name-*.png | head -1
}
# shot <file> <title> <subtitle> <hueA> <hueB> <settings...>
shot() {
  local file=$1 title=$2 sub=$3 ha=$4 hb=$5; shift 5
  local best=$(capture ${file%.*} 800 "$@")
  $WORK/compose $best $WORK/$file.png "$title" "$sub" $ha $hb
  sips -s format jpeg -s formatOptions 92 $WORK/$file.png --out $OUT/$file.jpg >/dev/null
  echo "$OUT/$file.jpg"
}
off=(-infoMode off -artMode off -controls off)
shot 1-hero "Your music, shaped into light" "A floating visualizer ring for your Mac desktop" 0.75 0.62 \
  -colorChoice reactive:rainbow -fillStyle none $off -intensity "${R}0.6$E" -brightness "${R}0.8$E" -channels mono
shot 2-now-playing "Song info and controls in the ring" "Works with Spotify, Apple Music and any other app" 0.95 0.70 \
  -colorChoice reactive:albumArt -fillStyle none -infoMode always -artMode always -controls always \
  -intensity "${R}0.45$E" -brightness "${R}0.7$E" -channels mono
shot 3-infinity-mirror "Infinity mirror" "Plus solid and black hole fills" 0.55 0.80 \
  -colorChoice reactive:spectrum -fillStyle mirror -fillOpacity "${R}0$E" $off -intensity "${R}0.55$E" -brightness "${R}0.8$E" -channels mono
shot 4-black-hole "Colors that react to the beat" "Rainbow, spectrum, heat, beat pulse or album art" 0.05 0.85 \
  -colorChoice reactive:heat -fillStyle blackHole -fillOpacity "${R}0.85$E" $off -intensity "${R}0.6$E" -brightness "${R}0.85$E" -channels mono
shot 5-stereo "Left and right channels" "No audio routing, so your sound quality stays the same" 0.52 0.66 \
  -colorChoice reactive:spectrum -fillStyle none $off -intensity "${R}0.8$E" -brightness "${R}0.85$E" -channels stereo

# A whole Mac desktop (generated wallpaper, menu bar, a notes window) with a 500 pt ring floating over it.
best=$(capture 6-desktop 500 -colorChoice reactive:albumArt -fillStyle none -infoMode always -artMode always -controls off \
  -intensity "${R}0.5$E" -brightness "${R}0.75$E" -channels mono)
$WORK/desktop $best $WORK/6-desktop.png
sips -s format jpeg -s formatOptions 92 $WORK/6-desktop.png --out $OUT/6-desktop.jpg >/dev/null
echo "$OUT/6-desktop.jpg"

pkill -x RingVisz || true
[[ -d build/RingVisz.app ]] && open build/RingVisz.app
rm -rf $WORK
