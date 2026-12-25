#!/bin/zsh
# Builds Perch and installs it in ~/Applications. Needs only the Xcode Command Line Tools.
# ./build.sh --zip makes Perch.zip for sharing instead, and installs nothing.
set -euo pipefail
cd "${0:A:h}"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
app="$work/Perch.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Info.plist "$app/Contents/Info.plist"
cp Resources/Perch.icns "$app/Contents/Resources/"

swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macosx14.0 \
  Sources/*.swift -o "$app/Contents/MacOS/Perch"

if [[ "${1:-}" == --zip ]]; then
  # Signed without a certificate, so no developer name ends up in the download.
  codesign --force --sign - "$app"
  rm -f Perch.zip
  ditto -c -k --norsrc --keepParent "$app" Perch.zip
  echo "Made $PWD/Perch.zip"
  exit
fi

# A real certificate keeps the privacy permissions across rebuilds; ad-hoc signing asks again each time.
identity=$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')
codesign --force --sign "${identity:--}" "$app"

# Quit only the copy this script installed.
pkill -f "$HOME/Applications/Perch.app/Contents/MacOS/Perch" 2>/dev/null || true
mkdir -p "$HOME/Applications"
rm -rf "$HOME/Applications/Perch.app"
ditto "$app" "$HOME/Applications/Perch.app"
echo "Installed $HOME/Applications/Perch.app"
