#!/bin/zsh
# Builds "PDF Desk.app" next to this script. Needs only Apple's Command Line Tools.
#   ./build.sh         build the app
#   ./build.sh test    run the tests
set -euo pipefail
cd "$(dirname "$0")"
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT

if [[ "${1:-}" == test ]]; then
  swiftc -swift-version 5 Sources/{Engine,Signature,DER,PDFFile,DigitalSigning,DigitalVerifier,Identities}.swift Tests/*.swift -o "$work/tests"
  "$work/tests" "$work"
  exit
fi

app="$work/PDF Desk.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
swiftc -swift-version 5 -O -target "$(uname -m)-apple-macosx14.0" Sources/*.swift -o "$app/Contents/MacOS/PDFDesk" &
swiftc -swift-version 5 Resources/make-icon.swift -o "$work/icon" && "$work/icon" "$work/AppIcon.iconset"
iconutil -c icns "$work/AppIcon.iconset" -o "$app/Contents/Resources/AppIcon.icns"
wait $!
cp Resources/Info.plist "$app/Contents/Info.plist"
# The sandbox has no network permission, so macOS blocks the app from going online.
codesign --force --sign - --entitlements Resources/PDFDesk.entitlements "$app"
rm -rf "PDF Desk.app"
ditto "$app" "PDF Desk.app"
echo "Built: $PWD/PDF Desk.app"
