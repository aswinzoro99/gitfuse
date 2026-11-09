#!/bin/zsh
# Builds a release DMG the way Xcode's Organizer would: Product › Archive (the archive shows up in the Organizer, with
# its dSYMs), export the app from it, then a compressed DMG with the app and an Applications link to drag it onto.
#
#   Scripts/make-release-dmg.sh [existing .xcarchive] [output.dmg]
#
# Default output: ~/Desktop/GitFuse-<version>.dmg. Signing is whatever the project uses (today "Sign to Run Locally",
# ad hoc): another Mac asks once (System Settings › Privacy & Security › Open Anyway). Developer ID signing and
# notarization come in Phase 10.
set -euo pipefail
cd "$(dirname "$0")/.."

archive="${1:-}"
if [[ -z "$archive" ]]; then
  day=$(date +%Y-%m-%d)
  archive="$HOME/Library/Developer/Xcode/Archives/$day/GitFuse $day $(date +%H.%M).xcarchive"
  echo "Archiving to $archive"
  xcodebuild -project GitFuse.xcodeproj -scheme GitFuse -configuration Release -derivedDataPath build/archive \
    -archivePath "$archive" archive | grep -E "error:|ARCHIVE" || true
fi
[[ -d "$archive/Products/Applications/GitFuse.app" ]] || { echo "No app in $archive" >&2; exit 1; }

version=$(/usr/libexec/PlistBuddy -c "Print ApplicationProperties:CFBundleShortVersionString" "$archive/Info.plist")
output="${2:-$HOME/Desktop/GitFuse-$version.dmg}"

# Export (method "mac-application" = the Organizer's Copy App), keeping the archive's signature.
rm -rf build/export && mkdir -p build/export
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

# Check what will be shipped.
hdiutil verify -quiet "$output"
mount=$(hdiutil attach -readonly -nobrowse -noverify -noautoopen "$output" 2>/dev/null | awk -F'\t' '/\/Volumes\//{print $NF}')
codesign --verify --deep --strict "$mount/GitFuse.app"
hdiutil detach -quiet "$mount"
echo "Wrote $output ($(du -h "$output" | cut -f1)) from $archive"
