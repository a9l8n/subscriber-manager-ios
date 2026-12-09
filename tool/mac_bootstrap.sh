#!/bin/bash
# Run on the Mac (Terminal). Pulls the source bundle from the Windows host over the VM NAT gateway (10.0.2.2 -> host loopback),
# runs tool/ios_local_build.sh (UNSIGNED IPA, no signing identities used) and uploads logs (always) and the IPA (only if verified).
HOST=http://10.0.2.2:8000
W="$HOME/milano-build"; mkdir -p "$W"; cd "$W" || exit 90
RUN_ID=$(date +%Y%m%d-%H%M%S); START=$(date +%s)
LOG="$W/build-$RUN_ID.log"
rm -rf "$W/out" "$W/ipa.sha256"          # never reuse an IPA from an earlier attempt
RC=0

# upload <file> <remote name>: succeeds only if the server echoes the SAME sha256 and size we computed locally
up() {
  local f="$1" n="$2" want got
  want="$(shasum -a 256 "$f" | cut -c1-64) $(stat -f %z "$f")"
  got="$(curl -s --max-time 600 -T "$f" "$HOST/upload/$n" | tr -d '\r\n')"
  [ "$got" = "$want" ] && { echo "UPLOAD OK $n ($want)"; return 0; }
  echo "UPLOAD FAILED $n (expected '$want', server said '$got')"; return 1
}

(
echo "run=$RUN_ID"
echo "== preflight =="; hostname; sw_vers -productVersion; xcodebuild -version 2>&1; xcode-select -p
/bin/zsh -lc 'flutter --version 2>&1 | head -2; pod --version 2>&1; which flutter pod' 2>&1
echo "== codesign identities / profiles (names only; NOT used for this unsigned build) =="
security find-identity -v -p codesigning 2>&1 | head -6
ls "$HOME/Library/MobileDevice/Provisioning Profiles" 2>&1 | head -5
echo "== fetch source =="
curl -sf -o milano.bundle "$HOST/milano.bundle" && curl -sf -o milano.bundle.sha256 "$HOST/milano.bundle.sha256" || { echo "download failed"; exit 11; }
[ "$(shasum -a 256 milano.bundle | cut -c1-64)" = "$(cat milano.bundle.sha256)" ] && echo "bundle sha256 OK" || { echo "bundle sha mismatch"; exit 12; }
rm -rf src && git clone -q milano.bundle src -b design-v8 && ( cd src && git log --oneline -1 ) || { echo "clone failed"; exit 13; }
echo "== build =="
/bin/zsh -lc 'cd "$HOME/milano-build/src" && OUT="$HOME/milano-build/out" bash tool/ios_local_build.sh'
exit $?
) > "$LOG" 2>&1
RC=$?
cat "$LOG" | tail -40
echo "build_exit=$RC" | tee -a "$LOG"

UP_OK=1
up "$LOG" "build-$RUN_ID.log" || UP_OK=0
up "$LOG" build.log >/dev/null 2>&1 || true
IPA="$W/out/Wakeel-Zeus.ipa"
if [ "$RC" -eq 0 ] && [ -f "$IPA" ]; then
  # accept only an IPA created by THIS run
  if [ "$(stat -f %m "$IPA")" -ge "$START" ] && unzip -tq "$IPA" >/dev/null 2>&1; then
    shasum -a 256 "$IPA" > "$W/ipa.sha256"
    up "$W/ipa.sha256" ipa.sha256 || UP_OK=0
    up "$IPA" Wakeel-Zeus.ipa || UP_OK=0
  else echo "IPA rejected (stale or corrupt)"; RC=21; fi
elif [ "$RC" -eq 0 ]; then echo "build reported success but no IPA found"; RC=22
fi
[ "$RC" -eq 0 ] && [ "$UP_OK" -ne 1 ] && RC=23
echo "FINAL exit=$RC (0 = IPA built, verified and uploaded)"
exit $RC
