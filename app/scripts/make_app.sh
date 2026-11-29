#!/bin/bash
# Assembles build/Monocle.app from the release binary.
#
#   scripts/make_app.sh              build, assemble, sign
#   scripts/make_app.sh --no-sign    build and assemble only
#   scripts/make_app.sh --skip-build assemble from the release binary that is already built
#   scripts/make_app.sh --print-identity
#                                    print the signing identity it would use, and exit
#   scripts/make_app.sh --next-build-number
#                                    take the next build number (as a build does), print it, exit
#
# Signing: with a stable identity macOS keeps Monocle's permissions (Accessibility, Finder
# automation, folders) across rebuilds; an ad-hoc signature changes with every build and they
# are lost. The identity is, in this order:
#   1. the SHA-1 in app/.signing-identity (local, not in version control), which
#      scripts/make_signing_identity.sh writes; used if `security find-identity` lists it;
#   2. $MONOCLE_SIGN_IDENTITY;
#   3. the identity named "Monocle Local Signing", if the keychain has one;
#   4. ad hoc ("-"), with a warning.
# $MONOCLE_SIGNING_IDENTITY_FILE names another file in place of app/.signing-identity.
#
# Build number: CFBundleVersion is a counter kept in app/.build-number (local, not in version
# control; $MONOCLE_BUILD_NUMBER_FILE names another file), one higher for every build. A running
# Monocle offers "Relaunch to Update" when its bundle on disk carries a higher one, so two builds
# a few seconds apart must still differ.
#
# The bundle is assembled and signed under build/.staging/ and moved into place only once it is
# whole, so a Monocle watching its bundle never sees a half-written or unsigned one. Copy it on
# into dist/ the same way: `ditto build/Monocle.app dist/.Monocle.app.new && rm -rf
# dist/Monocle.app && mv dist/.Monocle.app.new dist/Monocle.app`.
# The script never launches the app.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SIGN=1
BUILD=1
SCRATCH=""
PRINT_IDENTITY=0
NEXT_BUILD_NUMBER=0
while [ $# -gt 0 ]; do
    case "$1" in
        --no-sign) SIGN=0 ;;
        --skip-build) BUILD=0 ;;
        --scratch-path) shift; SCRATCH="$1" ;;
        --print-identity) PRINT_IDENTITY=1 ;;
        --next-build-number) NEXT_BUILD_NUMBER=1 ;;
        -h|--help) sed -n '2,/^set -euo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "make_app.sh: unknown argument $1" >&2; exit 2 ;;
    esac
    shift
done

# The identity to sign with (see the header), on stdout; why, on stderr.
SIGNING_NAME="Monocle Local Signing"
resolve_identity() {
    local file="${MONOCLE_SIGNING_IDENTITY_FILE:-$ROOT/.signing-identity}"
    # "  1) <40 hex> "Name"" per valid identity. Captured once, then searched: no early-closing
    # pipe under pipefail.
    local listed
    listed="$(security find-identity -v -p codesigning 2>/dev/null || true)"
    if [ -f "$file" ]; then
        local sha
        sha="$(grep -v '^[[:space:]]*#' "$file" | tr -d ' \t\r' | grep -v '^$' | head -n 1 || true)"
        # A whole SHA-1, matched as the listing's hash field: a stray "1" or a name is not one,
        # and handing it to codesign would end the build instead of falling back.
        if [[ "$sha" =~ ^[0-9A-Fa-f]{40}$ ]] \
            && printf '%s\n' "$listed" | awk -v s="$sha" '$1 ~ /^[0-9]+\)$/ && toupper($2) == toupper(s) { f = 1 } END { exit !f }'; then
            echo "make_app.sh: signing with the identity in $file" >&2
            echo "$sha"
            return
        fi
        echo "make_app.sh: WARNING: $file names '${sha}', which is not a valid code-signing identity in the keychain" >&2
    fi
    if [ -n "${MONOCLE_SIGN_IDENTITY:-}" ]; then
        echo "make_app.sh: signing with \$MONOCLE_SIGN_IDENTITY" >&2
        echo "$MONOCLE_SIGN_IDENTITY"
        return
    fi
    local named
    named="$(printf '%s\n' "$listed" | awk -v n="\"$SIGNING_NAME\"" '$1 ~ /^[0-9]+\)$/ && index($0, n) { print $2; exit }')"
    if [ -n "$named" ]; then
        echo "make_app.sh: signing with \"$SIGNING_NAME\" from the keychain" >&2
        echo "$named"
        return
    fi
    echo "make_app.sh: WARNING: Signing ad hoc: macOS will forget Monocle's permissions after this build. Run scripts/make_signing_identity.sh once." >&2
    echo "-"
}

# Takes the next build number: one more than the counter file holds (0 when it is missing or
# not a number), written back and printed.
next_build_number() {
    local file="${MONOCLE_BUILD_NUMBER_FILE:-$ROOT/.build-number}"
    local n=0
    if [ -f "$file" ]; then n="$(tr -d ' \t\r\n' < "$file")"; fi
    [[ "$n" =~ ^[0-9]{1,15}$ ]] || n=0
    n=$((10#$n + 1))
    echo "$n" > "$file"
    echo "$n"
}

if [ "$PRINT_IDENTITY" = 1 ]; then
    resolve_identity
    exit 0
fi
if [ "$NEXT_BUILD_NUMBER" = 1 ]; then
    next_build_number
    exit 0
fi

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
BUILD_NUMBER="$(next_build_number)"
APP="$ROOT/build/Monocle.app"
# Assembled here, under the same name (codesign signs a bundle named Monocle.app), then moved.
STAGING="$ROOT/build/.staging"
STAGED="$STAGING/Monocle.app"
CONTENTS="$STAGED/Contents"

rm -rf "$STAGING"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources/Themes"
cp "$BIN" "$CONTENTS/MacOS/Monocle"
cp "$ROOT"/Themes/*.json "$CONTENTS/Resources/Themes/"
# The application icon and the menu-bar glyph: concept A, Chain (SPEC 18), generated by
# ../design/icon/render.swift and copied into Resources/. The status item loads
# MonocleTemplate.pdf as a template image (StatusMenuController.glyph); the PNGs are kept beside it.
for f in Monocle.icns MonocleTemplate.pdf MonocleTemplate.png MonocleTemplate@2x.png MonocleTemplate@3x.png; do
    if [ ! -f "$ROOT/Resources/$f" ]; then
        echo "make_app.sh: Resources/$f is missing" >&2
        exit 1
    fi
    cp "$ROOT/Resources/$f" "$CONTENTS/Resources/$f"
done
# What's New (SPEC 24): the app reads the newest section and shows its first line once after
# the build changes. Optional.
if [ -f "$ROOT/WHATSNEW.md" ]; then cp "$ROOT/WHATSNEW.md" "$CONTENTS/Resources/WHATSNEW.md"; fi

# NSAppleEventsUsageDescription covers both uses of Apple Events: the system commands (Finder and
# System Events) and Instant Send (SPEC 20), which asks Finder for its selection only while the
# shortcut is held. Without the key macOS refuses the event (-1743) without asking. The app is
# signed without the hardened runtime (no --options runtime below), so the
# com.apple.security.automation.apple-events entitlement is not needed; add it if that changes.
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
    <string>Monocle</string>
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
    <string>Monocle asks Finder and System Events to carry out the commands you choose, such as Get Info, Empty Trash, Restart or Log Out. When you press and hold the Monocle shortcut, it also asks Finder which files you have selected, so you can open, move or send them. It reads nothing at any other time.</string>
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
    IDENTITY="$(resolve_identity)"
    codesign --force --sign "$IDENTITY" --identifier app.monocle.personal --timestamp=none "$STAGED"
    codesign --verify --strict "$STAGED"
    echo "signed with ${IDENTITY}"
else
    echo "not signed (--no-sign)"
fi

# Whole and signed: into place in one rename.
rm -rf "$APP"
mv "$STAGED" "$APP"
rmdir "$STAGING"

echo "assembled $APP (version ${VERSION}, build ${BUILD_NUMBER})"
