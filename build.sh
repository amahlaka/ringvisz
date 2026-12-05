#!/bin/zsh
# Command-line build of RingVisz.app (Release, ad-hoc signed) into ./build/RingVisz.app.
# For development and App Store archives, open RingVisz.xcodeproj in Xcode instead.
set -euo pipefail
cd "$(dirname "$0")"
xcodebuild -project RingVisz.xcodeproj -scheme RingVisz -configuration Release \
  -derivedDataPath build/DerivedData CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual build -quiet
rm -rf build/RingVisz.app
cp -R build/DerivedData/Build/Products/Release/RingVisz.app build/
echo "Built build/RingVisz.app"
