#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-}" in
    Full) APP="$PWD/IndexTTSMac Full.app";;
    Lite) APP="$PWD/IndexTTSMac.app";;
    *) echo "请运行 bash Tools/package.sh Lite 或 bash Tools/package.sh Full" >&2; exit 1;;
esac
OUT="$PWD/IndexTTSMac-$1.dmg"
if [[ -e "$OUT" || -L "$OUT" ]]; then
    echo "请先移走旧安装包 $OUT" >&2
    exit 1
fi
if [[ ! -d "$APP" || -L "$APP" ]]; then
    echo "请先构建 $1 版应用。" >&2
    exit 1
fi
TMP=$(mktemp -d "$PWD/.build-app.dmg-$1-XXXXXXXX")
trap 'rm -rf -- "$TMP"' EXIT
mkdir -p "$TMP/root"
codesign --verify --deep --strict "$APP"
NAME="$(basename "$APP")"
if [[ "$1" == Lite ]]; then NAME="IndexTTSMac Lite.app"; fi
cp -cR "$APP" "$TMP/root/$NAME"
ln -s /Applications "$TMP/root/Applications"
hdiutil create -srcfolder "$TMP/root" -volname "IndexTTSMac $1" -format UDZO -imagekey zlib-level=3 -fs HFS+ "$TMP/new.dmg"
hdiutil verify "$TMP/new.dmg"
hdiutil attach -nobrowse -readonly -mountpoint "$TMP/mnt" "$TMP/new.dmg"
trap 'hdiutil detach "$TMP/mnt" || exit 1; rm -rf -- "$TMP"' EXIT
codesign --verify --deep --strict "$TMP/mnt/$NAME"
test -L "$TMP/mnt/Applications"
hdiutil detach "$TMP/mnt"
trap 'rm -rf -- "$TMP"' EXIT
mv -n "$TMP/new.dmg" "$OUT"
ls -lh "$OUT"
