#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
OUTPUT="${1:-$PWD/IndexTTSMac-Setup.dmg}"
if [[ -e "$OUTPUT" || -L "$OUTPUT" ]]; then
    echo "输出文件已存在，请更换文件名。" >&2
    exit 1
fi
TEMP=$(mktemp -d "$PWD/.build-app.installer.XXXXXXXX")
trap 'rm -rf -- "$TEMP"' EXIT
CONTENTS="$TEMP/root/IndexTTSMac Setup.app/Contents"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources" "$TEMP/Setup.iconset"
cp Installer/Info.plist "$CONTENTS/"
cp Installer/install.py LICENSE "$CONTENTS/Resources/"
cp Installer/README.md "$TEMP/root/使用说明.txt"
xcrun swift Icon.swift "$TEMP/Setup.iconset"
iconutil -c icns "$TEMP/Setup.iconset" -o "$CONTENTS/Resources/Setup.icns"
xcrun swiftc -O -parse-as-library -target arm64-apple-macos14.0 Installer/Installer.swift -o "$CONTENTS/MacOS/IndexTTSMacSetup"
codesign --force --sign - "$TEMP/root/IndexTTSMac Setup.app"
codesign --verify --strict --deep "$TEMP/root/IndexTTSMac Setup.app"
hdiutil create -srcfolder "$TEMP/root" -volname "IndexTTSMac Setup" -fs HFS+ -format UDZO "$TEMP/setup.dmg"
hdiutil verify "$TEMP/setup.dmg" >/dev/null
mv -n "$TEMP/setup.dmg" "$OUTPUT"
shasum -a 256 "$OUTPUT"
