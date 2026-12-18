#!/bin/bash
# Zostaví nepodpísané IPA pre Apple TV na vašom Macu (rovnako ako GitHub Actions).
# Potrebné: Xcode 26 (z App Store) a Homebrew. Spustenie z koreňa repozitára:
#   ./scripts/build-ipa.sh
# Výsledok: download/TV-Archiv-tvOS.ipa (pretiahnite ho do Sideloadly)
set -euo pipefail
cd "$(dirname "$0")/../TVArchivTV"

command -v xcodegen >/dev/null || { echo "Inštalujem XcodeGen…"; brew install xcodegen; }
xcodebuild -version
xcodegen generate

xcodebuild -project TVArchivTV.xcodeproj -scheme TVArchivTV \
  -configuration Release -sdk appletvos -destination 'generic/platform=tvOS' \
  -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" build | tail -5

APP=$(find build/Build/Products/Release-appletvos -maxdepth 1 -name '*.app' | head -1)
rm -rf Payload && mkdir Payload && cp -R "$APP" Payload/
APPN=$(basename "$APP")
/usr/libexec/PlistBuddy -c "Add :TVABuildDate string $(date '+%d.%m.%Y %H:%M')" "Payload/$APPN/Info.plist" || true
/usr/libexec/PlistBuddy -c "Add :TVACommit string $(git rev-parse --short HEAD)" "Payload/$APPN/Info.plist" || true
for EXT in "Payload/$APPN"/PlugIns/*.appex; do [ -d "$EXT" ] && codesign -f -s - "$EXT"; done
codesign -f -s - "Payload/$APPN"
mkdir -p ../download
rm -f ../download/TV-Archiv-tvOS.ipa
zip -qry ../download/TV-Archiv-tvOS.ipa Payload
rm -rf Payload
echo
echo "Hotovo: $(cd .. && pwd)/download/TV-Archiv-tvOS.ipa"
