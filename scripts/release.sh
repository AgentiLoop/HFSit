#!/bin/zsh
# Builds HFSit.app signed with Developer ID, notarizes and staples it, and writes
# .build/release/HFSit-<version>.zip and SHA256SUMS.txt.
# Notary credentials: NOTARY_PROFILE (default "App Store Connect Profile").
set -euo pipefail
cd "$(dirname "$0")/.."

out=.build/release
rm -rf "$out"; mkdir -p "$out"
xcodegen generate >/dev/null

xcodebuild -project HFSit.xcodeproj -scheme HFSit -configuration Release \
    -archivePath "$out/HFSit.xcarchive" -allowProvisioningUpdates archive | tail -3

cat > "$out/export.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>developer-id</string>
  <key>signingStyle</key><string>automatic</string>
  <key>teamID</key><string>469UCUB275</string>
</dict></plist>
EOF
xcodebuild -exportArchive -archivePath "$out/HFSit.xcarchive" -exportPath "$out" \
    -exportOptionsPlist "$out/export.plist" -allowProvisioningUpdates | tail -3

app="$out/HFSit.app"
codesign --verify --deep --strict "$app"
version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$app/Contents/Info.plist")
archive="$out/HFSit-$version.zip"

ditto -c -k --keepParent "$app" "$archive"
xcrun notarytool submit "$archive" --keychain-profile "${NOTARY_PROFILE:-App Store Connect Profile}" --wait
xcrun stapler staple "$app"
xcrun stapler validate "$app"
rm "$archive"; ditto -c -k --keepParent "$app" "$archive"
spctl --assess --type execute -v "$app"
(cd "$out" && shasum -a 256 "HFSit-$version.zip" > SHA256SUMS.txt)
echo "Notarized and stapled: $archive"
