#!/bin/bash
# Build the prototype and wrap it into build/Islet.app (sandboxed, ad-hoc signed)
# ISLET_NO_SANDBOX=1 ./scripts/bundle.sh builds a separate build/Islet-dev.app without the sandbox:
# only for automated checks (with --dev-key it can read a private key in ~/.ssh), not for everyday use.
# The dev build only touches build/Islet-dev.app, never build/Islet.app (the user may have it open).
set -euo pipefail
cd "$(dirname "$0")/.."

# Use the full Xcode toolchain (SwiftUI macros such as @State exist only in Xcode, and libghostty needs it too).
# Set through an environment variable, so there is no need to switch globally with sudo xcode-select
if [ -z "${DEVELOPER_DIR:-}" ]; then
    if [ -d /Applications/Xcode.app/Contents/Developer ]; then
        export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
    else
        echo "The full Xcode is needed (/Applications/Xcode.app): the command line tools alone can't compile @State" >&2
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
    # The dev build has its own bundle ID: notifications, notification permission and which app a click on a notification opens all go by it;
    # otherwise the dev build's notifications would count as coming from the Islet.app in use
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
# Absolute path: actool hands the job to a background process (ibtoold) that keeps the folder it was first started in,
# so a relative path can end up in another checkout's build folder
xcrun actool "$ICON_TMP/AppIcon.icon" --compile "$PWD/$APP/Contents/Resources" --platform macosx \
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
# SwiftPM resource bundles (libghostty's GhosttyKit_GhosttyTerminal.bundle and others): the package looks in Contents/Resources first (E12 report, 3.8)
for b in "$BIN"/*.bundle; do
    [ -e "$b" ] && cp -R "$b" "$APP/Contents/Resources/"
done
# UI translations (DESIGN.md §23): both bundles must carry both languages, otherwise the UI silently falls back to English
for t in Islet_Islet Islet_IsletKit; do
    for l in en zh-Hans; do
        f="$APP/Contents/Resources/$t.bundle/Contents/Resources/$l.lproj/Localizable.strings"
        if [ ! -s "$f" ]; then
            echo "missing translation: $f (did swift build leave Sources/*/Resources out of the resource bundle?)" >&2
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
# The system's camera question in Chinese (English is in Info.plist itself)
cp Support/zh-Hans-InfoPlist.strings "$APP/Contents/Resources/zh-Hans.lproj/InfoPlist.strings"

if [ "${ISLET_NO_SANDBOX:-}" = "1" ]; then
    codesign --force --sign - "$APP"
else
    codesign --force --sign - --entitlements Support/Islet.entitlements "$APP"
fi
codesign --verify --strict "$APP"
echo "$APP"
