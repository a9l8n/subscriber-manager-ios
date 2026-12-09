#!/usr/bin/env bash
# Local macOS build of an UNSIGNED iOS IPA (for re-signing with Zeus). No Codemagic, no signing identities used.
# Mirrors the previously working Codemagic workflow `ios-wakeel-zeus`. Does NOT change Bundle ID, version or entitlements.
# NOTE: ios/Runner/Assets.xcassets is NOT tracked in Git (never was). The icon catalog is produced exactly as in CI:
#   `flutter create --platforms=ios` (fills missing files, never overwrites) -> `dart run flutter_launcher_icons`
#   from the tracked brand sources assets/brand/app_icon{,_dark,_tinted}.png.
# Usage (on the Mac, inside a checkout of branch design-v8):  bash tool/ios_local_build.sh
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="${OUT:-$PWD/build/ios_local}"
EXPECT_ID="com.subscribermanager.app"
START_EPOCH=$(date +%s)
die() { echo "ERROR: $*" >&2; exit "${2:-1}"; }

# --- stale-output protection: nothing from an earlier attempt may be packaged ---
rm -rf "$OUT" build/ios/iphoneos build/ios/Release-iphoneos
mkdir -p "$OUT"

echo "== toolchain =="; sw_vers -productVersion; xcodebuild -version; flutter --version | head -1; pod --version

# --- asset/source verification BEFORE doing anything ---
for f in assets/brand/app_icon.png assets/brand/app_icon_dark.png assets/brand/app_icon_tinted.png \
         ios/Runner/Runner.entitlements ios/Runner/Info.plist ios/Runner.xcodeproj/project.pbxproj pubspec.yaml; do
  [ -s "$f" ] || die "missing required source file: $f" 2
done
grep -q "PRODUCT_BUNDLE_IDENTIFIER = $EXPECT_ID;" ios/Runner.xcodeproj/project.pbxproj || die "Bundle ID mismatch in project.pbxproj" 2
guard() { shasum -a 256 ios/Runner/Runner.entitlements ios/Runner/Info.plist | shasum -a 256 | cut -c1-16; }
SUM_BEFORE=$(guard)
ENT_BEFORE=$(shasum -a 256 ios/Runner/Runner.entitlements | cut -c1-64)

# --- same steps as the working CI workflow (minus its gate, which is run on the source machine) ---
flutter create --platforms=ios --org com.subscribermanager --project-name wakeel_app . >"$OUT/flutter_create.log" 2>&1 || { tail -20 "$OUT/flutter_create.log"; die "flutter create failed" 3; }
rm -f test/widget_test.dart
flutter config --no-enable-swift-package-manager >/dev/null
flutter pub get
SET=ios/Runner/Assets.xcassets/AppIcon.appiconset
[ -d "$SET" ] || die "AppIcon.appiconset still missing after flutter create" 3
dart run flutter_launcher_icons

# --- verify the generated icon catalog is complete (every file named in Contents.json exists; dark+tinted present) ---
python3 - "$SET" <<'PY' || die "icon catalog incomplete" 3
import json, os, sys
d = sys.argv[1]
c = json.load(open(os.path.join(d, "Contents.json")))
imgs = c.get("images", [])
missing = [i["filename"] for i in imgs if "filename" in i and not os.path.isfile(os.path.join(d, i["filename"]))]
app = {a.get("value") for i in imgs for a in i.get("appearances", [])}
print("icon entries:", len(imgs), "missing:", missing, "appearances:", sorted(x for x in app if x))
if missing or not imgs: sys.exit(1)
if "dark" not in app or "tinted" not in app: print("WARNING: dark/tinted variants not present in Contents.json")
PY

( cd ios && pod install --repo-update )

# the bundle id / entitlements / Info.plist must be untouched by the steps above
[ "$(guard)" = "$SUM_BEFORE" ] || die "entitlements/Info.plist changed by the build steps" 4
grep -q "PRODUCT_BUNDLE_IDENTIFIER = $EXPECT_ID;" ios/Runner.xcodeproj/project.pbxproj || die "Bundle ID changed in project.pbxproj" 4

# --- unsigned release build (flutter first; xcodebuild with signing disabled as fallback, like the CI workflow) ---
if ! flutter build ios --release --no-codesign > "$OUT/flutter_build.log" 2>&1; then
  echo "flutter build failed; see $OUT/flutter_build.log. Falling back to xcodebuild (no signing)"
  tail -30 "$OUT/flutter_build.log" || true
  xcodebuild -workspace ios/Runner.xcworkspace -scheme Runner -configuration Release -sdk iphoneos \
    -destination 'generic/platform=iOS' -derivedDataPath "$OUT/dd" \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" DEVELOPMENT_TEAM="" build > "$OUT/xcodebuild.log" 2>&1 \
    || { tail -80 "$OUT/xcodebuild.log"; die "xcodebuild failed" 5; }
  APP="$OUT/dd/Build/Products/Release-iphoneos/Runner.app"
else
  APP="build/ios/iphoneos/Runner.app"
fi
[ -d "$APP" ] || die "Runner.app not produced" 5
APP_M=$(stat -f %m "$APP"); [ "$APP_M" -ge "$START_EPOCH" ] || die "Runner.app predates this run (stale output)" 5

# --- package + verify ---
mkdir -p "$OUT/Payload"; cp -R "$APP" "$OUT/Payload/"
( cd "$OUT" && /usr/bin/zip -qry Wakeel-Zeus.ipa Payload )
ID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$APP/Info.plist")
VER=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Info.plist")
BLD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$APP/Info.plist")
[ "$ID" = "$EXPECT_ID" ] || die "Built bundle id is $ID" 3
[ "$(shasum -a 256 ios/Runner/Runner.entitlements | cut -c1-64)" = "$ENT_BEFORE" ] || die "Runner.entitlements changed" 4
echo "bundle=$ID version=$VER+$BLD"
[ -f "$APP/Assets.car" ] && echo "Assets.car present" || echo "WARNING: Assets.car missing (icons not compiled?)"
codesign -dv "$APP" 2>&1 | head -3 || true   # expected: not signed (Zeus signs later)
unzip -tq "$OUT/Wakeel-Zeus.ipa" >/dev/null || die "IPA zip is corrupt" 5
shasum -a 256 "$OUT/Wakeel-Zeus.ipa" | tee "$OUT/Wakeel-Zeus.ipa.sha256"; ls -l "$OUT/Wakeel-Zeus.ipa"
echo "IPA (unsigned): $OUT/Wakeel-Zeus.ipa"
