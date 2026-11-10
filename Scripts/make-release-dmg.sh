#!/bin/zsh
# Builds a release DMG the way Xcode's Organizer would: Product › Archive (the archive shows up in the Organizer, with
# its dSYMs), export the app from it, then a compressed DMG with the app and an Applications link to drag it onto.
#
#   Scripts/make-release-dmg.sh [existing .xcarchive] [output.dmg]
#
# Default output: ~/Desktop/GitFuse-<version>.dmg.
#
# Signing: without the variables below it's ad hoc ("Sign to Run Locally"): another Mac asks once (System Settings ›
# Privacy & Security › Open Anyway). With a paid Apple Developer account, set all three to get a Developer ID signed,
# notarized and stapled DMG that opens on any Mac without warnings:
#   TEAM_ID=ABCDE12345                      # developer.apple.com › Membership
#   DEVELOPER_ID="Developer ID Application: Your Name (ABCDE12345)"   # the certificate, installed in your Keychain
#   NOTARY_PROFILE=gitfuse-notary           # once: xcrun notarytool store-credentials gitfuse-notary --apple-id … --team-id …
set -euo pipefail
cd "$(dirname "$0")/.."

signed=false
if [[ -n "${TEAM_ID:-}" && -n "${DEVELOPER_ID:-}" && -n "${NOTARY_PROFILE:-}" ]]; then
  signed=true
  security find-identity -v -p codesigning | grep -q "$DEVELOPER_ID" || { echo "Certificate not in the Keychain: $DEVELOPER_ID" >&2; exit 1; }
fi

archive="${1:-}"
if [[ -z "$archive" ]]; then
  day=$(date +%Y-%m-%d)
  archive="$HOME/Library/Developer/Xcode/Archives/$day/GitFuse $day $(date +%H.%M).xcarchive"
  echo "Archiving to $archive"
  signing=()
  if $signed; then
    signing=(DEVELOPMENT_TEAM="$TEAM_ID" CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$DEVELOPER_ID" OTHER_CODE_SIGN_FLAGS=--timestamp)
  fi
  xcodebuild -project GitFuse.xcodeproj -scheme GitFuse -configuration Release -derivedDataPath build/archive \
    -archivePath "$archive" archive "${signing[@]}" | grep -E "error:|ARCHIVE" || true
fi
[[ -d "$archive/Products/Applications/GitFuse.app" ]] || { echo "No app in $archive" >&2; exit 1; }

version=$(/usr/libexec/PlistBuddy -c "Print ApplicationProperties:CFBundleShortVersionString" "$archive/Info.plist")
output="${2:-$HOME/Desktop/GitFuse-$version.dmg}"

# Export (method "mac-application" = the Organizer's Copy App), keeping the archive's signature.
rm -rf build/export && mkdir -p build/export
if $signed; then
  cat > build/export/ExportOptions.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key>
    <string>developer-id</string>
    <key>teamID</key>
    <string>$TEAM_ID</string>
    <key>signingStyle</key>
    <string>manual</string>
    <key>signingCertificate</key>
    <string>Developer ID Application</string>
</dict>
</plist>
PLIST
else
  cat > build/export/ExportOptions.plist <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key>
    <string>mac-application</string>
    <key>signingStyle</key>
    <string>manual</string>
    <key>signingCertificate</key>
    <string>-</string>
</dict>
</plist>
PLIST
fi
xcodebuild -exportArchive -archivePath "$archive" -exportPath build/export/out \
  -exportOptionsPlist build/export/ExportOptions.plist | grep -E "error|EXPORT" || true
app=build/export/out/GitFuse.app
codesign --verify --deep --strict "$app"

# Stage: the app, an Applications link, and the app icon as the disk's icon.
stage=build/dmg/stage
rm -rf build/dmg && mkdir -p "$stage"
ditto "$app" "$stage/GitFuse.app"
ln -s /Applications "$stage/Applications"
cp "$app/Contents/Resources/AppIcon.icns" "$stage/.VolumeIcon.icns"
hdiutil create -quiet -volname "GitFuse" -srcfolder "$stage" -fs APFS -format UDRW -ov build/dmg/rw.dmg
mount=$(hdiutil attach -nobrowse -noverify -noautoopen build/dmg/rw.dmg 2>/dev/null | awk -F'\t' '/\/Volumes\//{print $NF}')
SetFile -a C "$mount" 2>/dev/null || echo "SetFile not found: the disk keeps the default icon"
hdiutil detach -quiet "$mount"
hdiutil convert -quiet build/dmg/rw.dmg -format UDZO -imagekey zlib-level=9 -o "$output" -ov
rm -f build/dmg/rw.dmg

# Developer ID: sign the DMG, notarize it with Apple, and staple the ticket so it opens offline too.
if $signed; then
  codesign --sign "$DEVELOPER_ID" --timestamp "$output"
  xcrun notarytool submit "$output" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$output"
  spctl --assess --type open --context context:primary-signature --verbose "$output"
fi

# Check what will be shipped.
hdiutil verify -quiet "$output"
mount=$(hdiutil attach -readonly -nobrowse -noverify -noautoopen "$output" 2>/dev/null | awk -F'\t' '/\/Volumes\//{print $NF}')
codesign --verify --deep --strict "$mount/GitFuse.app"
hdiutil detach -quiet "$mount"
echo "Wrote $output ($(du -h "$output" | cut -f1)) from $archive"
