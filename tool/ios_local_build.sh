#!/usr/bin/env bash
# Local macOS build of an UNSIGNED iOS IPA (for re-signing with Zeus). No Codemagic, no signing identities used.
# Mirrors the previously working Codemagic workflow `ios-wakeel-zeus`. Does NOT change Bundle ID, version or entitlements.
# Usage (on the Mac, inside a clone/checkout of branch design-v8):  bash tool/ios_local_build.sh
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="${OUT:-$PWD/build/ios_local}"
mkdir -p "$OUT"
EXPECT_ID="com.subscribermanager.app"

echo "== toolchain =="; sw_vers -productVersion; xcodebuild -version; flutter --version | head -1; pod --version

# 1) the iOS project must carry the original bundle id (guard against accidental change)
grep -q "PRODUCT_BUNDLE_IDENTIFIER = $EXPECT_ID;" ios/Runner.xcodeproj/project.pbxproj || { echo "Bundle ID mismatch"; exit 2; }
SUM_BEFORE=$(shasum -a 256 ios/Runner/Runner.entitlements ios/Runner/Info.plist | shasum -a 256 | cut -c1-16)

# 2) same steps as Codemagic, minus its gate (the gate is run on the source machine)
rm -f test/widget_test.dart
flutter config --no-enable-swift-package-manager >/dev/null
flutter pub get
dart run flutter_launcher_icons
( cd ios && pod install --repo-update )

# 3) unsigned release build (flutter first; xcodebuild with signing disabled as fallback, like the CI workflow)
if ! flutter build ios --release --no-codesign > "$OUT/flutter_build.log" 2>&1; then
  echo "flutter build failed; see $OUT/flutter_build.log. Falling back to xcodebuild (no signing)"
  tail -30 "$OUT/flutter_build.log" || true
  xcodebuild -workspace ios/Runner.xcworkspace -scheme Runner -configuration Release -sdk iphoneos \
    -destination 'generic/platform=iOS' -derivedDataPath "$OUT/dd" \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" DEVELOPMENT_TEAM="" build > "$OUT/xcodebuild.log" 2>&1 \
    || { tail -80 "$OUT/xcodebuild.log"; exit 1; }
  APP="$OUT/dd/Build/Products/Release-iphoneos/Runner.app"
else
  APP="build/ios/iphoneos/Runner.app"
fi
test -d "$APP"

# 4) package + verify
rm -rf "$OUT/Payload" "$OUT/Wakeel-Zeus.ipa"; mkdir -p "$OUT/Payload"; cp -R "$APP" "$OUT/Payload/"
( cd "$OUT" && /usr/bin/zip -qry Wakeel-Zeus.ipa Payload )
ID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$APP/Info.plist")
VER=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Info.plist")
BLD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$APP/Info.plist")
[ "$ID" = "$EXPECT_ID" ] || { echo "Built bundle id is $ID"; exit 3; }
SUM_AFTER=$(shasum -a 256 ios/Runner/Runner.entitlements ios/Runner/Info.plist | shasum -a 256 | cut -c1-16)
[ "$SUM_BEFORE" = "$SUM_AFTER" ] || { echo "entitlements/Info.plist changed during build"; exit 4; }
echo "bundle=$ID version=$VER+$BLD"
codesign -dv "$APP" 2>&1 | head -3 || true   # expected: not signed (Zeus signs later)
shasum -a 256 "$OUT/Wakeel-Zeus.ipa"; ls -l "$OUT/Wakeel-Zeus.ipa"
echo "IPA (unsigned): $OUT/Wakeel-Zeus.ipa"
