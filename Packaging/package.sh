#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

version=${1:-$(plutil -extract CFBundleShortVersionString raw Info.plist)}
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Expected X.Y.Z" >&2; exit 1; }
out="$PWD/.build/release/$version"
mkdir -p "$out"
work=$(mktemp -d)
keychain="$work/release.keychain-db"
cleanup() {
    if [[ -f "$keychain" ]]; then security delete-keychain "$keychain" || true; fi
    rm -rf "$work"
}
trap cleanup EXIT

make generate
xcodebuild -project .build/Velo.xcodeproj -scheme Velo -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath .build/Universal \
    ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO build
mkdir "$work/image"
app="$work/image/Velo.app"
ditto .build/Universal/Build/Products/Release/Velo.app "$app"
plutil -replace CFBundleShortVersionString -string "$version" "$app/Contents/Info.plist"
architectures=$(lipo -archs "$app/Contents/MacOS/Velo")
for arch in arm64 x86_64; do
    [[ " $architectures " == *" $arch "* ]] || { echo "Missing $arch" >&2; exit 1; }
done
ln -s /Applications "$work/image/Applications"
dmg="$out/Velo-$version-universal.dmg"

if [[ -n "${DEVELOPER_ID_P12_BASE64:-}" ]]; then
    : "${DEVELOPER_ID_P12_PASSWORD:?Missing certificate password}"
    password=$(openssl rand -hex 24)
    security create-keychain -p "$password" "$keychain"
    security unlock-keychain -p "$password" "$keychain"
    printf '%s' "$DEVELOPER_ID_P12_BASE64" | base64 -D > "$work/signing.p12"
    security import "$work/signing.p12" -k "$keychain" -P "$DEVELOPER_ID_P12_PASSWORD" -T /usr/bin/codesign
    security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$keychain" >/dev/null
    identity=$(security find-identity -v -p codesigning "$keychain" | awk '/Developer ID Application:/ && !found { print $2; found=1 }')
    : "${identity:?Missing Developer ID Application identity}"
    codesign --force --options runtime --timestamp --keychain "$keychain" --sign "$identity" "$app"
    status="Developer ID signed. This build has not been notarized."
else
    codesign --force --sign - "$app"
    status="Ad-hoc signed only. No Developer ID signature or Apple notarization. Gatekeeper may block this build."
fi
codesign --verify --strict --deep "$app"
hdiutil create -ov -fs HFS+ -format UDZO -volname Velo -srcfolder "$work/image" "$dmg"
if [[ -n "${identity:-}" ]]; then
    codesign --timestamp --keychain "$keychain" --sign "$identity" "$dmg"
    if [[ -n "${APPLE_ID:-}${APPLE_TEAM_ID:-}${APPLE_APP_PASSWORD:-}" ]]; then
        xcrun notarytool submit "$dmg" --wait --apple-id "${APPLE_ID:?}" \
            --team-id "${APPLE_TEAM_ID:?}" --password "${APPLE_APP_PASSWORD:?}"
        xcrun stapler staple "$dmg"
        xcrun stapler validate "$dmg"
        status="Developer ID signed and notarized by Apple. The ticket is stapled to the DMG."
    fi
fi
hdiutil verify "$dmg"
(cd "$out" && shasum -a 256 "Velo-$version-universal.dmg" > SHA256SUMS)
sha=$(awk '{print $1}' "$out/SHA256SUMS")
sed -e "s/@VERSION@/$version/g" -e "s/@SHA256@/$sha/g" Packaging/velo.rb > "$out/velo.rb"
ruby -c "$out/velo.rb"
printf 'Universal build for Apple silicon and Intel, macOS 14 or later.\n\n%s\n' "$status" > "$out/notes.md"
cat "$out/notes.md"
