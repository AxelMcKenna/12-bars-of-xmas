#!/bin/bash
set -euo pipefail

usage() {
  printf '%s\n' 'Usage: ios/build.sh [simulator|device|archive] [output-directory]' >&2
  exit 2
}

mode="${1:-simulator}"
case "$mode" in
  simulator|device|archive) ;;
  *) usage ;;
esac
if [[ $# -gt 2 ]]; then usage; fi

if [[ "$(uname -s)" != Darwin ]] || ! xcrun --find xcodebuild >/dev/null 2>&1; then
  printf '%s\n' 'A Mac with full Xcode selected is required to build this iPhone app.' >&2
  exit 1
fi

ios_dir="$(cd "$(dirname "$0")" && pwd)"
output="${2:-$ios_dir/.build}"
mkdir -p "$output"
output="$(cd "$output" && pwd)"
project="$ios_dir/Xmas.xcodeproj"
derived="$output/DerivedData-$mode"

xcodebuild -version

if [[ "$mode" == archive ]]; then
  archive="$output/12 Bars of Xmas.xcarchive"
  command=(xcodebuild archive -project "$project" -scheme Xmas -configuration Release
    -destination 'generic/platform=iOS' -derivedDataPath "$derived" -archivePath "$archive")
  if [[ -n "${XMAS_DEVELOPMENT_TEAM:-}" ]]; then
    command+=("DEVELOPMENT_TEAM=$XMAS_DEVELOPMENT_TEAM")
  fi
  "${command[@]}"
  signed_app="$archive/Products/Applications/12 Bars of Xmas.app"
  test -d "$signed_app"
  codesign --verify --deep --strict "$signed_app"
  printf '\nSigned archive: %s\n' "$archive"
  exit 0
fi

if [[ "$mode" == simulator ]]; then
  signing=YES
  sdk=iphonesimulator
  configuration=Debug
  platform=IOSSIMULATOR
  destination='generic/platform=iOS Simulator'
else
  signing=NO
  sdk=iphoneos
  configuration=Release
  platform=IOS
  destination='generic/platform=iOS'
fi

xcodebuild build -project "$project" -scheme Xmas -configuration "$configuration" \
  -sdk "$sdk" -destination "$destination" -derivedDataPath "$derived" CODE_SIGNING_ALLOWED="$signing"
app="$derived/Build/Products/$configuration-$sdk/12 Bars of Xmas.app"
executable="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$app/Info.plist")"
test -x "$app/$executable"
xcrun vtool -show-build "$app/$executable" | grep -Eq "[[:space:]]platform[[:space:]]+$platform[[:space:]]*$"

archive="$output/12-bars-of-xmas-$mode.zip"
ditto -c -k --keepParent "$app" "$archive"
printf '\nApp bundle: %s\nBuild ZIP: %s\n' "$app" "$archive"
