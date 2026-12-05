#!/bin/zsh
# Builds RingVisz.app into ./build and ad-hoc signs it.
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
APP=build/RingVisz.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/RingVisz "$APP/Contents/MacOS/RingVisz"
cp Resources/Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
echo "Built $APP"
