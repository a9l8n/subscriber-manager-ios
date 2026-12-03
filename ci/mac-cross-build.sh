#!/usr/bin/env bash
# بناء مثبّت ويندوز من ماك (Codemagic mac_mini_m2) + بوابة الجودة + فحص ثابت للحزمة.
# الاختبار على ويندوز حقيقي (تثبيت/تشغيل/جدار حماية) يتم بـ ci/windows-ci.ps1 على جهاز ويندوز.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$(pwd)
mkdir -p reports dist
REP=reports/mac-build-report.txt
echo "MILANO Connect Gateway — macOS cross-build report ($(date -u +%FT%TZ))" > $REP
log() { echo "$*" | tee -a $REP; }
log "node $(node --version) npm $(npm --version) on $(sw_vers -productName) $(sw_vers -productVersion) $(uname -m)"
export PUPPETEER_SKIP_DOWNLOAD=true PUPPETEER_SKIP_CHROMIUM_DOWNLOAD=true
npm install --no-audit --no-fund
log "electron $(node -p "require('electron/package.json').version") / electron-builder $(node -p "require('electron-builder/package.json').version") / whatsapp-web.js $(node -p "require('whatsapp-web.js/package.json').version") / resedit $(node -p "require('resedit/package.json').version")"
log "## Quality Gate (node --test)"
set +e
node --test --test-concurrency=1 --test-reporter=spec test/*.test.js 2>&1 | tee reports/quality-gate-tests.txt
RC=${PIPESTATUS[0]}
set -e
grep -E "^ℹ (tests|pass|fail|skipped)" reports/quality-gate-tests.txt | tee -a $REP || true
[ "$RC" = "0" ] || { log "QUALITY GATE FAILED"; exit 1; }
log "## node:sqlite inside Electron $(node -p "require('electron/package.json').version")"
ELECTRON_RUN_AS_NODE=1 ./node_modules/.bin/electron -e "const {DatabaseSync}=require('node:sqlite');const d=new DatabaseSync(':memory:');d.exec('create table t(x)');console.log('node:sqlite OK in Electron', process.versions.node)" 2>&1 | tee -a $REP
log "## WhatsApp engine probe (puppeteer + real browser, no login, no sending)"
set +e
node ci/wa-probe.js 2>&1 | tee reports/wa-probe.txt
PRC=${PIPESTATUS[0]}
set -e
log "wa-probe exit code: $PRC (0=ok/no browser, 2=browser failed to launch)"
[ "$PRC" = "2" ] && { log "ENGINE PROBE FAILED"; exit 1; }
log "## Server under Electron's Node (fake provider): HTTP smoke"
TOK=selftest-token-$$
MILANO_DATA_DIR=$(mktemp -d) MILANO_TOKEN=$TOK MILANO_FAKE_PROVIDER=1 MILANO_PORT=18765 ELECTRON_RUN_AS_NODE=1 ./node_modules/.bin/electron src/server/index.js > reports/electron-server.log 2>&1 &
SP=$!
for i in $(seq 1 30); do curl -sf http://127.0.0.1:18765/health >/dev/null && break; sleep 1; done
curl -s -o /dev/null -w "status without token: %{http_code}\n" http://127.0.0.1:18765/api/v1/status | tee -a $REP
curl -s -H "Authorization: Bearer $TOK" http://127.0.0.1:18765/api/v1/status | node -e "let s='';process.stdin.on('data',c=>s+=c).on('end',()=>{const j=JSON.parse(s);console.log('status ok:',j.server.name,j.server.version,'caps:',j.capabilities.join(','))})" | tee -a $REP
LAN=$(ipconfig getifaddr en0 || true)
[ -n "$LAN" ] && curl -s -o /dev/null -w "LAN $LAN status with token: %{http_code}\n" -H "Authorization: Bearer $TOK" http://$LAN:18765/api/v1/status | tee -a $REP
kill $SP || true
log "## Build Windows NSIS x64 (cross)"
npx electron-builder --win nsis --x64 --publish never -c.win.signAndEditExecutable=false 2>&1 | tee reports/electron-builder.log
SETUP=$(ls dist/MILANO-Connect-Gateway-*-Setup.exe | head -1)
log "installer: $SETUP ($(du -h "$SETUP" | cut -f1))"
log "## Static checks of the packaged app"
node -e "
const R=require('resedit'),fs=require('fs');
const exe=R.NtExecutable.from(fs.readFileSync('dist/win-unpacked/MILANO Connect Gateway.exe'),{ignoreCert:true});
const res=R.NtExecutableResource.from(exe);
const vi=R.Resource.VersionInfo.fromEntries(res.entries)[0];
const l=vi.getAllLanguagesForStringValues()[0];
console.log('exe ProductName:',vi.getStringValues(l).ProductName,'FileVersion:',vi.getStringValues(l).FileVersion);
console.log('exe icon groups:',R.Resource.IconGroupEntry.fromEntries(res.entries).length);
" | tee -a $REP
npx --yes @electron/asar list "dist/win-unpacked/resources/app.asar" > reports/asar-list.txt
for f in /src/main/main.js /src/server/index.js /src/core/engine.js /src/ui/index.html /node_modules/qrcode/package.json; do
  grep -qx "$f" reports/asar-list.txt && log "asar has $f" || { log "MISSING in asar: $f"; exit 1; }
done
test -f dist/win-unpacked/resources/app.asar.unpacked/node_modules/whatsapp-web.js/package.json && log "whatsapp-web.js unpacked: OK"
for m in puppeteer puppeteer-core; do test -f dist/win-unpacked/resources/app.asar.unpacked/node_modules/$m/package.json && log "$m unpacked: OK ($(node -p "require('./dist/win-unpacked/resources/app.asar.unpacked/node_modules/$m/package.json').version"))" || log "WARN: $m not unpacked (will load from asar)"; done
grep -q "wa-launch.js" reports/asar-list.txt && log "wa-launch.js in asar: OK" || { log "MISSING wa-launch.js"; exit 1; }
test -f dist/win-unpacked/resources/network-fix.ps1 && log "network-fix.ps1 bundled: OK"
log "## Packages"
git archive --format=zip --prefix=MILANO-Connect-Gateway-2.0.1/ -o dist/MILANO-Connect-Gateway-2.0.1-source.zip HEAD:milano-gateway 2>/dev/null || git archive --format=zip --prefix=MILANO-Connect-Gateway-2.0.1/ -o dist/MILANO-Connect-Gateway-2.0.1-source.zip HEAD
(cd dist && shasum -a 256 MILANO-Connect-Gateway-*-Setup.exe MILANO-Connect-Gateway-2.0.1-source.zip > SHA256SUMS.txt && cat SHA256SUMS.txt) | tee -a $REP
cp docs/*.md dist/ || true
cp reports/*.txt dist/ || true
log "DONE"
