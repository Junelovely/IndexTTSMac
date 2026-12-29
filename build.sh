#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$PWD"
export C="$HOME/Library/Caches/IndexTTSMacSource"
mkdir -p "$C/project/Sources"
bash dependencies.sh
cp Package.swift "$C/project/"
rsync -a --delete "$C/upstream/Sources/IndexTTS2Kit/" "$C/project/Sources/IndexTTS2Kit/"
rsync -a --delete Sources/ "$C/project/Sources/IndexTTSMac/"
cd "$C/project"
python3 -B "$ROOT/integrate.py"
xcodebuild -scheme IndexTTSMac -destination 'platform=macOS,arch=arm64' -derivedDataPath "$C/Derived" -configuration Release -jobs 6 build > "$C/build.log" 2>&1 || { tail -60 "$C/build.log"; exit 1; }
PRODUCTS="$C/Derived/Build/Products/Release"
DEST="$ROOT/IndexTTSMac.app"
STAGE=$(mktemp -d "$ROOT/.build-app.XXXXXXXX")
trap 'rm -rf -- "$STAGE"' EXIT
APP="$STAGE/IndexTTSMac.app"
RES="$APP/Contents/Resources"
mkdir -p "$APP/Contents/MacOS" "$RES"
cp "$PRODUCTS/IndexTTSMac" "$APP/Contents/MacOS/"
cp "$ROOT/Info.plist" "$APP/Contents/"
ditto "$PRODUCTS/mlx-swift_Cmlx.bundle" "$RES/mlx-swift_Cmlx.bundle"
test -s "$RES/mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib"
cp "$ROOT/main.sha256" "$ROOT/converted.sha256" "$ROOT/Resources/ModelPlan.json" "$RES/"
ditto "$ROOT/Notices" "$RES/Notices"
cp "$ROOT/LICENSE" "$RES/Notices/IndexTTSMac-MIT.txt"
mkdir -p "$C/Studio.iconset"
xcrun swift "$ROOT/Icon.swift" "$C/Studio.iconset"
iconutil -c icns "$C/Studio.iconset" -o "$RES/Studio.icns"
codesign --force --deep --sign - "$APP"
codesign --verify --deep --strict "$APP"
MODE=create
if [[ -e "$DEST" || -L "$DEST" ]]; then
    if [[ -L "$DEST" || ! -d "$DEST" ]] ||
       [[ "$(plutil -extract CFBundleIdentifier raw "$DEST/Contents/Info.plist")" != local.indexttsmac.studio.lite ]] ||
       [[ "$(plutil -extract CFBundleExecutable raw "$DEST/Contents/Info.plist")" != IndexTTSMac ]] ||
       ! codesign --verify --deep --strict "$DEST"; then
        echo "目标不是本项目可验证的构建，已保留原目录。请先移走 $DEST" >&2
        exit 1
    fi
    MODE=replace
fi
xcrun swift "$ROOT/Install.swift" "$APP" "$DEST" "$MODE"
echo "$DEST"
