#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
./Distribution/package.sh direct
original=$(cat build/release/direct.path)
team=$(codesign -dvv "$original" 2>&1 | awk -F= '/^TeamIdentifier=/{print $2}')
[[ -n "$team" ]]
folder=$(python3 Distribution/archive.py direct --team "$team")
archive="$folder/Relay.xcarchive"
xcodebuild -exportArchive -archivePath "$archive" -exportPath "$folder/upload" \
    -exportOptionsPlist "$folder/upload.plist" -allowProvisioningUpdates
for pass in {1..40}; do
    if xcodebuild -exportNotarizedApp -archivePath "$archive" -exportPath "$folder/notarized" > "$folder/result.log" 2>&1; then
        break
    fi
    cat "$folder/result.log" >&2
    grep -q 'processing and not ready' "$folder/result.log" || exit 1
    sleep 45
done
app="$folder/notarized/Relay.app"
codesign --verify --deep --strict "$app"
xcrun stapler validate "$app"
spctl --assess --type execute -vv "$app"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
zip="Relay-$version-arm64.zip"
mkdir -p build/public
ditto -c -k --keepParent --sequesterRsrc "$app" "$folder/$zip"
ditto -x -k "$folder/$zip" "$folder/verification"
codesign --verify --deep --strict "$folder/verification/Relay.app"
xcrun stapler validate "$folder/verification/Relay.app"
spctl --assess --type execute -vv "$folder/verification/Relay.app"
mv "$folder/$zip" build/public/
(cd build/public && shasum -a 256 "$zip" > SHA256SUMS)
