#!/bin/bash
# Assembles build/Monocle.app from the release binary.
#
#   scripts/make_app.sh              build, assemble, sign
#   scripts/make_app.sh --no-sign    build and assemble only
#   scripts/make_app.sh --skip-build assemble from the release binary that is already built
#
# Signing uses the identity whose SHA-1 hash is in $MONOCLE_SIGN_IDENTITY
# (see `security find-identity -v -p codesigning`); ad-hoc ("-") when unset.
# The script never launches the app.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SIGN=1
BUILD=1
SCRATCH=""
while [ $# -gt 0 ]; do
    case "$1" in
        --no-sign) SIGN=0 ;;
        --skip-build) BUILD=0 ;;
        --scratch-path) shift; SCRATCH="$1" ;;
        -h|--help) sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "make_app.sh: unknown argument $1" >&2; exit 2 ;;
    esac
    shift
done

SWIFT_ARGS=(-c release --package-path "$ROOT")
if [ -n "$SCRATCH" ]; then SWIFT_ARGS+=(--scratch-path "$SCRATCH"); fi

if [ "$BUILD" = 1 ]; then
    swift build "${SWIFT_ARGS[@]}" --product Monocle
fi
BIN="$(swift build "${SWIFT_ARGS[@]}" --show-bin-path)/Monocle"
if [ ! -x "$BIN" ]; then
    echo "make_app.sh: no release binary at $BIN (run without --skip-build)" >&2
    exit 1
fi

VERSION="$(tr -d ' \n' < "$ROOT/VERSION")"
BUILD_NUMBER="$(date +%Y%m%d%H%M)"
APP="$ROOT/build/Monocle.app"
CONTENTS="$APP/Contents"

rm -rf "$APP"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources/Themes"
cp "$BIN" "$CONTENTS/MacOS/Monocle"
cp "$ROOT"/Themes/*.json "$CONTENTS/Resources/Themes/"
# The application icon (drawn by scripts/make_icon.swift; the .icns is checked in).
cp "$ROOT/Assets/AppIcon.icns" "$CONTENTS/Resources/AppIcon.icns"

cat > "$CONTENTS/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>Monocle</string>
    <key>CFBundleIdentifier</key>
    <string>app.monocle.personal</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Monocle</string>
    <key>CFBundleDisplayName</key>
    <string>Monocle</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>NSHumanReadableCopyright</key>
    <string>Copyright © $(date +%Y). All rights reserved.</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>LSMinimumSystemVersion</key>
    <string>26.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSSupportsAutomaticTermination</key>
    <false/>
    <key>NSSupportsSuddenTermination</key>
    <false/>
    <key>NSAppleEventsUsageDescription</key>
    <string>Monocle asks Finder and System Events to carry out the commands you choose, such as Get Info, Empty Trash, Restart or Log Out.</string>
    <key>NSDesktopFolderUsageDescription</key>
    <string>Monocle indexes the names of files on your Desktop so you can find and open them from the launcher.</string>
    <key>NSDocumentsFolderUsageDescription</key>
    <string>Monocle indexes the names of files in your Documents folder so you can find and open them from the launcher.</string>
    <key>NSDownloadsFolderUsageDescription</key>
    <string>Monocle indexes the names of files in your Downloads folder so you can find and open them from the launcher.</string>
    <key>NSRemovableVolumesUsageDescription</key>
    <string>Monocle indexes the names of files in folders you add on external disks so you can find and open them from the launcher.</string>
    <key>NSNetworkVolumesUsageDescription</key>
    <string>Monocle indexes the names of files in folders you add on network volumes so you can find and open them from the launcher.</string>
</dict>
</plist>
PLIST
printf 'APPL????' > "$CONTENTS/PkgInfo"

plutil -lint "$CONTENTS/Info.plist" > /dev/null

if [ "$SIGN" = 1 ]; then
    IDENTITY="${MONOCLE_SIGN_IDENTITY:--}"
    codesign --force --sign "$IDENTITY" --identifier app.monocle.personal --timestamp=none "$APP"
    codesign --verify --strict "$APP"
    echo "signed with ${IDENTITY}"
else
    echo "not signed (--no-sign)"
fi

echo "assembled $APP (version ${VERSION}, build ${BUILD_NUMBER})"
