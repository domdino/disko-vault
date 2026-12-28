#!/usr/bin/env bash
# Builds Disko Vault.app, signs it, and packs it into a DMG.
#
#   ./build-vault.sh                 release build, signed with your Developer ID (or ad hoc without one)
#   ./build-vault.sh debug           debug build, no DMG
#   ./build-vault.sh release --notarize
#
# DIST=<folder>            where the results go (default: ./dist)
# CSC_NAME=<identity>      a signing identity of your choice
# NOTARY_PROFILE=<name>    the notarytool keychain profile (needed for --notarize)
set -euo pipefail

CONFIG="${1:-release}"
NOTARIZE="${2:-}"
HERE="$(cd "$(dirname "$0")" && pwd)"
DIST="${DIST:-$HERE/dist}"
APP="$DIST/Disko Vault.app"
PLIST="$HERE/Resources/Info.plist"
VERSION="$(plutil -extract CFBundleShortVersionString raw "$PLIST")"
FLOOR="$(plutil -extract LSMinimumSystemVersion raw "$PLIST")"
cd "$HERE"

echo "Building $VERSION ($CONFIG)"
# Home-folder paths would otherwise be readable in the program everybody downloads.
swift build -c "$CONFIG" --arch arm64 --product DiskoVault -Xswiftc -file-prefix-map -Xswiftc "$HERE=."
BINARY="$(swift build -c "$CONFIG" --arch arm64 --show-bin-path)/DiskoVault"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BINARY" "$APP/Contents/MacOS/DiskoVault"
cp "$PLIST" "$APP/Contents/Info.plist"
cp "$HERE/Resources/AppIcon.icns" "$HERE/LICENSE" "$APP/Contents/Resources/"
if [ "$CONFIG" = release ]; then strip -S -x "$APP/Contents/MacOS/DiskoVault"; fi

# What the program was really built for must match what Info.plist promises.
MINOS="$(vtool -show-build "$APP/Contents/MacOS/DiskoVault" | awk '/minos/{print $2; exit}')"
[ "$MINOS" = "$FLOOR" ] || { echo "Built for macOS $MINOS, but Info.plist says $FLOOR"; exit 1; }
if otool -L "$APP/Contents/MacOS/DiskoVault" | tail -n +2 | awk '{print $1}' | grep -vE '^(/usr/lib|/System)/'; then
    echo "It needs a library that isn't part of macOS"; exit 1
fi
if [ "$CONFIG" = release ] && strings - "$APP/Contents/MacOS/DiskoVault" | grep -q "$HOME"; then
    echo "The program contains this Mac's home folder path"; exit 1
fi

SIGN_ID="${CSC_NAME:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: .*\)"/\1/p' | head -1)}"
if [ -n "$SIGN_ID" ]; then
    # Hardened runtime, no exceptions and no entitlements: it needs none.
    codesign --force --options runtime --timestamp --sign "$SIGN_ID" "$APP"
else
    echo "No Developer ID found: signing ad hoc, for this Mac only"
    codesign --force --options runtime --sign - "$APP"
fi
codesign --verify --strict --verbose=2 "$APP"
[ "$CONFIG" = release ] || { echo "Built $APP"; exit 0; }

notarize() {
    xcrun notarytool submit "$1" --keychain-profile "${NOTARY_PROFILE:?set NOTARY_PROFILE}" --wait | tee "$DIST/notary.log"
    grep -q "status: Accepted" "$DIST/notary.log" || { echo "Apple did not accept it"; exit 1; }
    rm "$DIST/notary.log"
}
if [ "$NOTARIZE" = --notarize ]; then
    [ -n "$SIGN_ID" ] || { echo "Notarizing needs a Developer ID"; exit 1; }
    ditto -c -k --keepParent "$APP" "$DIST/notarize.zip"
    notarize "$DIST/notarize.zip"
    rm "$DIST/notarize.zip"
    xcrun stapler staple "$APP"
fi

DMG="$DIST/Disko Vault $VERSION.dmg"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/Disko Vault.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -ov -volname "Disko Vault" -srcfolder "$STAGE" -format UDZO "$DMG"
if [ -n "$SIGN_ID" ]; then codesign --force --timestamp --sign "$SIGN_ID" "$DMG"; fi
if [ "$NOTARIZE" = --notarize ]; then
    notarize "$DMG"
    xcrun stapler staple "$DMG"
    spctl --assess --type open --context context:primary-signature -v "$DMG"
    spctl --assess --type execute -v "$APP"
fi
shasum -a 256 "$DMG"
