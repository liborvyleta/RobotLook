#!/bin/bash
# Builds build/RobotLook.app with its Finder preview.
#
#   scripts/build.sh              for this Mac, signed for local use
#   scripts/build.sh --release    universal, plus a DMG and its checksum
#   scripts/build.sh --install    also copies it to /Applications and opens it
#
# VERSION sets the version number. SIGN_IDENTITY overrides the signing identity.
set -euo pipefail
cd "$(dirname "$0")/.."

release=false install=false
for arg in "$@"; do
  case "$arg" in
    --release) release=true ;;
    --install) install=true ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

version="${VERSION:-0.2.1}"
app=build/RobotLook.app
appex="$app/Contents/PlugIns/Preview.appex"
flags=(-c release)
# SwiftPM records the oldest supported macOS as the SDK, which makes newer systems
# draw the app in its old look. Tell the linker which SDK it really is.
for word in -platform_version macos 14.0 "$(xcrun --sdk macosx --show-sdk-version)"; do flags+=(-Xlinker "$word"); done

bins=()
if $release; then
  # Separate builds joined with lipo, so this needs no Xcode project.
  for arch in arm64 x86_64; do
    one=("${flags[@]}" --triple "$arch-apple-macosx14.0" --scratch-path ".build/$arch")
    swift build "${one[@]}"
    bins+=("$(swift build "${one[@]}" --show-bin-path)")
  done
else
  swift build "${flags[@]}"
  bins=("$(swift build "${flags[@]}" --show-bin-path)")
fi

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$appex/Contents/MacOS"
lipo -create "${bins[@]/%//RobotLook}" -output "$app/Contents/MacOS/RobotLook"
lipo -create "${bins[@]/%//Preview}" -output "$appex/Contents/MacOS/Preview"
strip -x "$app/Contents/MacOS/RobotLook" "$appex/Contents/MacOS/Preview"
cp Resources/AppIcon.icns "$app/Contents/Resources/"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp Resources/Preview.plist "$appex/Contents/Info.plist"
for plist in "$app/Contents/Info.plist" "$appex/Contents/Info.plist"; do
  plutil -replace CFBundleShortVersionString -string "$version" "$plist"
  plutil -replace CFBundleVersion -string "$version" "$plist"
done

# Releases are ad hoc signed unless told otherwise: a personal development
# certificate would put its owner's email address in every download.
identity="${SIGN_IDENTITY:--}"
options=(--force --options runtime)
[[ "$identity" == "Developer ID"* ]] && options+=(--timestamp)
codesign "${options[@]}" --entitlements Resources/Extension.entitlements --sign "$identity" "$appex"
codesign "${options[@]}" --sign "$identity" "$app"
codesign --verify --strict --deep "$app"
echo "Built $app ($version)"

if $release; then
  # The disk image holds the app next to a link to Applications, ready to drag.
  # Its name has no version, so the download link in the README never changes.
  stage="$(mktemp -d)"
  trap 'rm -rf "$stage"' EXIT
  ditto "$app" "$stage/RobotLook.app"
  ln -s /Applications "$stage/Applications"
  hdiutil create -quiet -ov -fs HFS+ -format UDZO -volname "RobotLook $version" -srcfolder "$stage" build/RobotLook.dmg
  (cd build && shasum -a 256 RobotLook.dmg | tee RobotLook.dmg.sha256)
fi

if $install; then
  pkill -x RobotLook || true
  # Opening it again fails while the old one is still closing.
  while pgrep -xq RobotLook; do sleep 0.2; done
  rm -rf /Applications/RobotLook.app
  ditto "$app" /Applications/RobotLook.app
  open /Applications/RobotLook.app
fi
