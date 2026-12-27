#!/bin/zsh
# Build a new bundle from a fixed list. Never archive the development workspace.
set -euo pipefail
cd "${0:A:h:h}"
variant=${1:-direct}
case "$variant" in
    direct) identity=${DEVELOPER_ID:?Set DEVELOPER_ID to the Developer ID Application signing identity}
            entitlement=DeveloperID; flags=(); timeflag=--timestamp ;;
    store)  identity=${STORE_IDENTITY:--}
            entitlement=Store; flags=(-D APP_STORE); timeflag=--timestamp=none ;;
    *) echo "Usage: $0 [direct|store]" >&2; exit 2 ;;
esac
if [[ $variant == direct ]]; then
    security find-identity -v -p codesigning | grep 'Developer ID Application:' | grep -F "$identity" >/dev/null
fi
./voice-build.sh
mkdir -p build/notices build/release
while read -r sha name source; do
    target="build/notices/$name"
    if [[ ! -e "$target" ]]; then
        curl -fsSL --retry 3 "https://raw.githubusercontent.com/$source" -o "$target.partial"
        mv "$target.partial" "$target"
    fi
    echo "$sha  $target" | shasum -a 256 -c -
done < Distribution/notices.txt
folder=$(mktemp -d "build/release/$variant.XXXXXX")
app="$folder/Relay.app"
root="$app/Contents"
mkdir -p "$root"/{MacOS,Frameworks,Resources/Notices,Resources/ko.lproj}
cp Info.plist "$root/"
plist="$root/Info.plist"
plutil -replace CFBundleIdentifier -string 'com.yangtopia.Relay' "$plist"
if [[ $variant == store ]]; then
    plutil -replace CFBundleShortVersionString -string "1.0" "$plist"
fi
plutil -insert DTPlatformName -string macosx "$plist"
plutil -insert DTSDKName -string "macosx$(xcrun --sdk macosx --show-sdk-version)" "$plist"
plutil -insert DTSDKBuild -string "$(xcrun --sdk macosx --show-sdk-build-version)" "$plist"
plutil -insert DTPlatformBuild -string "$(xcrun --sdk macosx --show-sdk-build-version)" "$plist"
plutil -insert DTXcodeBuild -string "$(xcodebuild -version | awk '/Build version/{print $3}')" "$plist"
plutil -insert DTXcode -string "$(xcodebuild -version | awk -F'[ .]' '/Xcode /{printf "%02d%d%d",$2,$3,$4}')" "$plist"
plutil -insert CFBundleSupportedPlatforms -json '["MacOSX"]' "$plist"
echo '"CFBundleDisplayName" = "Relay";' > "$root/Resources/ko.lproj/InfoPlist.strings"
cp LICENSE THIRD_PARTY.md Distribution/PrivacyInfo.xcprivacy "$root/Resources/"
while read -r sha name source; do cp "build/notices/$name" "$root/Resources/Notices/"; done < Distribution/notices.txt
cp build/VoiceKit/Resources/LICENSE "$root/Resources/Notices/Kokoro-LICENSE"
cp -R build/VoiceKit/Resources/{model.onnx,voices.bin,tokens.txt,espeak-ng-data,lexicon-us-en.txt,speaker-campplus.onnx,tiny-encoder.int8.onnx,tiny-decoder.int8.onnx,silero.onnx,smart-turn.onnx,tasnet.onnx,activity.onnx,Activity-LICENSE} "$root/Resources/"
cp build/VoiceKit/MacOS/{Kokoro,Language,SpeakerID,Turns,Separate,Activity} "$root/MacOS/"
cp build/VoiceKit/Frameworks/{libonnxruntime.1.23.2.dylib,libsherpa-onnx-c-api.dylib} "$root/Frameworks/"
swift Voice/Icon.swift
iconutil -c icns build/Relay.iconset -o "$root/Resources/Relay.icns"
swiftc -O -whole-module-optimization -swift-version 5 -target arm64-apple-macos26.0 -parse-as-library "${flags[@]}" Sources/*.swift -o "$root/MacOS/Relay"
sign=(codesign --force --options runtime "$timeflag" --sign "$identity")
for binary in "$root"/Frameworks/*.dylib; do
    "${sign[@]}" "$binary"
done
for helper in Kokoro Language SpeakerID Turns Separate Activity; do
    args=()
    if [[ "$variant" == store ]]; then args=(--entitlements Distribution/Helper.entitlements); fi
    "${sign[@]}" "${args[@]}" -i "com.yangtopia.Relay.$helper" "$root/MacOS/$helper"
done
"${sign[@]}" --entitlements "Distribution/$entitlement.entitlements" "$app"
codesign --verify --deep --strict --verbose=2 "$app"
if [[ "$variant" == direct ]]; then
    codesign --verify -R='anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$app"
    for helper in Kokoro Language SpeakerID Turns Separate Activity; do
        (cd "$root/Resources"; "../MacOS/$helper" < /dev/null)
    done
fi
echo "$PWD/$app" > "build/release/$variant.path"
echo "$app"
