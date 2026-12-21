#!/bin/bash
# Build the prototype and wrap it into build/Islet.app（开沙盒，ad-hoc 签名）
# ISLET_NO_SANDBOX=1 ./scripts/bundle.sh 另出一个不开沙盒的 build/Islet-dev.app：
# 只给自动验证用（它能按 --dev-key 读 ~/.ssh 里的私钥），不要拿来日常用。
# 出开发版时只动 build/Islet-dev.app，不碰 build/Islet.app（用户可能正开着它）。
set -euo pipefail
cd "$(dirname "$0")/.."

# 用完整 Xcode 的工具链（@State 等 SwiftUI 宏只在 Xcode 里有，libghostty 也要它）。
# 用环境变量指定，不需要 sudo xcode-select 切换全局设置
if [ -z "${DEVELOPER_DIR:-}" ]; then
    if [ -d /Applications/Xcode.app/Contents/Developer ]; then
        export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
    else
        echo "需要完整的 Xcode（/Applications/Xcode.app）：只装命令行工具编译不了 @State" >&2
        exit 1
    fi
fi
echo "toolchain: $DEVELOPER_DIR"

swift build -c release
BIN=.build/release

if [ "${ISLET_NO_SANDBOX:-}" = "1" ]; then
    APP=build/Islet-dev.app
else
    APP=build/Islet.app
fi
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/Islet" "$APP/Contents/MacOS/Islet"
cp Support/Info.plist "$APP/Contents/Info.plist"
if [ "${ISLET_NO_SANDBOX:-}" = "1" ]; then
    # 开发版用自己的包名：系统通知、通知权限、点通知回到哪个 App 都按包名分，
    # 不然开发版发的通知会被算到正在用的 Islet.app 头上
    plutil -replace CFBundleIdentifier -string local.islet.prototype.dev "$APP/Contents/Info.plist"
    plutil -replace CFBundleName -string "Islet Dev" "$APP/Contents/Info.plist"
fi
cp Support/Fonts/*.otf Support/Fonts/*.ttf "$APP/Contents/Resources/"
# App icon (DESIGN.md §24): compile the Icon Composer document with actool into Assets.car
# (Liquid Glass icon with dark / clear / tinted appearances) plus AppIcon.icns.
# The dev build gets the green-glow variant so the two apps are easy to tell apart in the Dock.
# actool names the icon after the .icon file, so copy it to AppIcon.icon first.
python3 scripts/make_icon.py --check
ICON_SRC=Support/AppIcon.icon
[ "${ISLET_NO_SANDBOX:-}" = "1" ] && ICON_SRC=Support/AppIcon-Dev.icon
ICON_TMP=$(mktemp -d /tmp/islet-icon-build.XXXXXX)
cp -R "$ICON_SRC" "$ICON_TMP/AppIcon.icon"
# Deployment target matches Package.swift (platforms: .macOS("26.0"))
xcrun actool "$ICON_TMP/AppIcon.icon" --compile "$APP/Contents/Resources" --platform macosx \
    --minimum-deployment-target 26.0 --app-icon AppIcon \
    --output-partial-info-plist "$ICON_TMP/icon.plist" --output-format human-readable-text > "$ICON_TMP/actool.log" 2>&1 \
    || { cat "$ICON_TMP/actool.log" >&2; exit 1; }
for f in Assets.car AppIcon.icns; do
    [ -s "$APP/Contents/Resources/$f" ] || { echo "actool did not produce $f" >&2; cat "$ICON_TMP/actool.log" >&2; exit 1; }
done
plutil -replace CFBundleIconFile -string AppIcon "$APP/Contents/Info.plist"
plutil -replace CFBundleIconName -string AppIcon "$APP/Contents/Info.plist"
rm -rf "$ICON_TMP"
# Licence texts travel with the app (Apache-2.0 section 4 asks for LICENSE and NOTICE)
for f in LICENSE NOTICE THIRD_PARTY_NOTICES.md; do
    [ -f "$f" ] && cp "$f" "$APP/Contents/Resources/"
done
# SwiftPM 的资源包（libghostty 的 GhosttyKit_GhosttyTerminal.bundle 等）：包会先在 Contents/Resources 里找（E12 报告 3.8）
for b in "$BIN"/*.bundle; do
    [ -e "$b" ] && cp -R "$b" "$APP/Contents/Resources/"
done
# UI translations (DESIGN.md §23): both bundles must carry both languages, otherwise the UI silently falls back to English
for t in Islet_Islet Islet_IsletKit; do
    for l in en zh-Hans; do
        f="$APP/Contents/Resources/$t.bundle/Contents/Resources/$l.lproj/Localizable.strings"
        if [ ! -s "$f" ]; then
            echo "缺翻译：$f（swift build 没把 Sources/*/Resources 打进资源包？）" >&2
            exit 1
        fi
    done
done
# The main bundle lists both languages too (Info.plist CFBundleLocalizations), so AppKit's own menu items
# (About, Quit, Edit...) follow the chosen language; the .lproj folders make that explicit
for l in en zh-Hans; do
    mkdir -p "$APP/Contents/Resources/$l.lproj"
    cp "$APP/Contents/Resources/Islet_Islet.bundle/Contents/Resources/$l.lproj/Localizable.strings" "$APP/Contents/Resources/$l.lproj/"
done

if [ "${ISLET_NO_SANDBOX:-}" = "1" ]; then
    codesign --force --sign - "$APP"
else
    codesign --force --sign - --entitlements Support/Islet.entitlements "$APP"
fi
codesign --verify --strict "$APP"
echo "$APP"
