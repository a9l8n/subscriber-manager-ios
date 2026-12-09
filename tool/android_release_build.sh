#!/usr/bin/env bash
# Signed Android release APK using the ORIGINAL keystore. Secrets come from the environment only (never stored/printed).
#   MILANO_KEYSTORE_PATH, MILANO_KEYSTORE_PASSWORD, MILANO_KEY_PASSWORD  (MILANO_KEY_ALIAS defaults to wakeel)
#   EXPECTED_SHA256 (optional): certificate SHA-256 of the original signing identity; the build fails on mismatch.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${MILANO_KEYSTORE_PATH:?}" "${MILANO_KEYSTORE_PASSWORD:?}" "${MILANO_KEY_PASSWORD:?}"
export MILANO_KEY_ALIAS="${MILANO_KEY_ALIAS:-wakeel}"
KT="${KEYTOOL:-keytool}"
FP=$("$KT" -list -v -keystore "$MILANO_KEYSTORE_PATH" -alias "$MILANO_KEY_ALIAS" -storepass "$MILANO_KEYSTORE_PASSWORD" 2>/dev/null | grep -m1 "SHA256:" | sed 's/.*SHA256: *//' | tr -d ':' | tr 'A-F' 'a-f')
echo "keystore certificate SHA-256: $FP"
if [ -n "${EXPECTED_SHA256:-}" ] && [ "$(echo "$EXPECTED_SHA256" | tr -d ':' | tr 'A-F' 'a-f')" != "$FP" ]; then echo "Certificate does not match the expected original identity"; exit 2; fi
flutter build apk --release
APK=build/app/outputs/flutter-apk/app-release.apk
test -f "$APK"
AS=$(ls "$ANDROID_HOME"/build-tools/*/apksigner* 2>/dev/null | sort | tail -1 || true)
[ -n "$AS" ] && "$AS" verify --print-certs "$APK" | grep -E "Signer #1 certificate (DN|SHA-256)|Verified" || echo "apksigner not found; verify manually"
sha256sum "$APK"; ls -l "$APK"
