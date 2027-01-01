#!/bin/zsh
set -eu
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
app="$PWD/.build/Dupebot.app"
if [[ ${1:-} == --preview ]]; then
  app="$PWD/.build/Dupebot Review.app"
fi
if pgrep -f "^$app/Contents/MacOS/Dupebot" >/dev/null; then
  echo "Close the running preview before rebuilding."
  exit 1
fi
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
xcrun swiftc -swift-version 5 -target arm64-apple-macosx13.0 -whole-module-optimization -O Sources/*.swift -o "$app/Contents/MacOS/Dupebot"
cp Info.plist "$app/Contents/Info.plist"
if [[ ${1:-} == --preview ]]; then
  plutil -replace CFBundleIdentifier -string com.tommyent.dupebot.review "$app/Contents/Info.plist"
  plutil -replace CFBundleDisplayName -string 'Dupebot Review' "$app/Contents/Info.plist"
  plutil -replace CFBundleName -string 'Dupebot Review' "$app/Contents/Info.plist"
fi
if [[ -f .build/DeletionVolumes.plist ]]; then
  /usr/libexec/PlistBuddy -c "Merge .build/DeletionVolumes.plist" "$app/Contents/Info.plist"
fi
xcrun actool Dupebot.icon --compile "$app/Contents/Resources" --app-icon Dupebot --minimum-deployment-target 13.0 --platform macosx --target-device mac --output-partial-info-plist .build/Icon.plist
# With a real identity in SIGN_IDENTITY, macOS keeps the folder permissions you gave an earlier build.
codesign --force ${SIGN_IDENTITY:+--options=runtime} -s "${SIGN_IDENTITY:--}" "$app"
codesign --verify --strict "$app"
