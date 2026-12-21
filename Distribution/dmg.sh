#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
app=$(cat build/release/direct.path)
codesign --verify --deep --strict "$app"
codesign --verify -R='anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$app"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
stage=$(mktemp -d build/release/dmg.XXXXXX)
mkdir "$stage/volume"
ditto --norsrc --noextattr "$app" "$stage/volume/Relay.app"
ln -s /Applications "$stage/volume/Applications"
dmg="$stage/Relay-$version-arm64.dmg"
hdiutil create -quiet -volname Relay -srcfolder "$stage/volume" -fs HFS+ -format UDZO "$dmg"
codesign --force --sign "${DEVELOPER_ID:?Developer ID Application identity required}" --timestamp -i com.yangtopia.Relay.diskimage "$dmg"
codesign --verify --strict --verbose=2 "$dmg"
hdiutil verify -quiet "$dmg"
echo "$PWD/$dmg" > build/release/dmg.path
echo "$dmg"
