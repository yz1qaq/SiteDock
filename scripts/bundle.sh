#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mode="$1"
out="$PWD/dist/SiteDock.app"
mkdir -p dist
if [ "$mode" = "install" ]; then
    install_dir="${2:-/Applications}"
    mkdir -p "$install_dir"
    out="$install_dir/SiteDock.app"
fi
if [ -L "$out" ] || { [ -e "$out" ] && [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$out/Contents/Info.plist" 2>/dev/null || true)" != "local.sitedock.mac" ]; }; then
    printf '保留同名的未知文件，未覆盖 %s\n' "$out" >&2
    exit 1
fi
if [ -e "$out" ] && /usr/bin/pgrep -f "^$out/Contents/MacOS/SiteDock([[:space:]]|$)" >/dev/null; then
    echo "SiteDock 正在使用这个应用包。请先退出，再运行 make install。" >&2
    exit 1
fi
tmp="$(mktemp -d "$(dirname "$out")/.sitedock-install.XXXXXXXX")"
trap 'test ! -e "$tmp/previous.app" || test -e "$out" || mv "$tmp/previous.app" "$out"; if test -e "$out" || test ! -e "$tmp/previous.app"; then rm -rf -- "$tmp"; fi' EXIT
app="$tmp/SiteDock.app"
if [ "$mode" = "install" ]; then
    ditto "$PWD/dist/SiteDock.app" "$app"
else
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
    plutil -lint Resources/Info.plist
    cp Resources/Info.plist "$app/Contents/"
    cp Resources/AppIcon.icns "$app/Contents/Resources/SiteDock.icns"
    cp "$(swift build -c release --show-bin-path)/SiteDock" "$app/Contents/MacOS/SiteDock"
    chmod 755 "$app/Contents/MacOS/SiteDock"
    # Keep SwiftPM's debug map local. It records absolute build and source paths.
    /usr/bin/strip -S "$app/Contents/MacOS/SiteDock"
    codesign --force --sign - --timestamp=none "$app"
fi
codesign --verify --strict --verbose=1 "$app"
if [ -d "$out" ]; then mv "$out" "$tmp/previous.app"; fi
mv "$app" "$out"
printf '已生成 %s\n' "$out"
