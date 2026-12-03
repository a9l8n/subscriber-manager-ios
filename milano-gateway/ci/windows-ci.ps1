# MILANO Connect Gateway — بوابة الجودة على ويندوز حقيقي (Codemagic windows_x2)
# بناء → اختبارات → تثبيت صامت → فحص ذاتي للنسخة المثبتة → تشغيل فعلي واستماع LAN → جدار الحماية/PortProxy
# → ترقية بدون فقدان بيانات → إزالة مع إبقاء البيانات → SHA-256. لا يرسل أي رسالة حقيقية (مزوّد تجربة فقط).
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$root = (Resolve-Path "$PSScriptRoot\..").Path
Set-Location $root
New-Item -ItemType Directory -Force -Path "$root\reports" | Out-Null
$report = "$root\reports\windows-test-report.txt"
"MILANO Connect Gateway — Windows test report" | Out-File $report -Encoding utf8
$results = [ordered]@{}
function Section($t) { Write-Host "`n==================== $t ====================" ; Add-Content $report "`n## $t" -Encoding utf8 }
function Note($t) { Write-Host $t; Add-Content $report $t -Encoding utf8 }
function Result($name, $ok, $detail = '') {
  $results[$name] = [ordered]@{ ok = [bool]$ok; detail = "$detail" }
  $mark = if ($ok) { 'PASS' } else { 'FAIL' }
  Note "[$mark] $name $detail"
}

Section 'Environment'
Note ("Windows: " + (Get-CimInstance Win32_OperatingSystem).Caption + " " + (Get-CimInstance Win32_OperatingSystem).Version)
Note ("User: $env:USERNAME  Admin: " + ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator))

# ---------- Node 22 ----------
Section 'Node.js'
$needNode = $true
try { $v = (& node --version) 2>$null; if ($v -and [int]($v.TrimStart('v').Split('.')[0]) -ge 22 -and [int]($v.TrimStart('v').Split('.')[1]) -ge 13) { $needNode = $false } } catch {}
if ($needNode) {
  $idx = Invoke-RestMethod 'https://nodejs.org/dist/index.json'
  $rel = $idx | Where-Object { $_.version -like 'v22.*' } | Select-Object -First 1
  $zip = "$env:TEMP\node.zip"
  Invoke-WebRequest "https://nodejs.org/dist/$($rel.version)/node-$($rel.version)-win-x64.zip" -OutFile $zip
  Expand-Archive $zip -DestinationPath "$env:TEMP\nodejs" -Force
  $env:Path = "$env:TEMP\nodejs\node-$($rel.version)-win-x64;" + $env:Path
}
Note ("node " + (node --version) + " / npm " + (npm --version))

# ---------- تثبيت المكتبات ----------
Section 'npm install'
$env:PUPPETEER_SKIP_DOWNLOAD = 'true'
$env:PUPPETEER_SKIP_CHROMIUM_DOWNLOAD = 'true'
npm install --no-audit --no-fund 2>&1 | Out-Host
if ($LASTEXITCODE -ne 0) { throw 'npm install failed' }
Note ("electron " + (node -p "require('electron/package.json').version") + " / whatsapp-web.js " + (node -p "require('whatsapp-web.js/package.json').version") + " / electron-builder " + (node -p "require('electron-builder/package.json').version"))

# ---------- اختبارات الجودة (Node على ويندوز) ----------
Section 'Quality Gate tests (node --test on Windows)'
$testOut = "$root\reports\quality-gate-tests.txt"
node --test --test-concurrency=1 --test-reporter=spec (Get-ChildItem test\*.test.js | ForEach-Object { $_.FullName }) 2>&1 | Tee-Object -FilePath $testOut | Out-Host
$testsOk = ($LASTEXITCODE -eq 0)
Result 'quality_gate_node_tests' $testsOk
Get-Content $testOut | Select-String -Pattern '^\s*(ℹ|#) (tests|pass|fail|skipped)' | ForEach-Object { Note $_.Line }
if (-not $testsOk) { throw 'Quality Gate tests failed' }

# ---------- البناء ----------
Section 'Build NSIS installer (x64)'
npx electron-builder --win nsis --x64 --publish never 2>&1 | Out-Host
if ($LASTEXITCODE -ne 0) { throw 'electron-builder failed' }
$setup = Get-ChildItem "$root\dist\MILANO-Connect-Gateway-*-Setup.exe" | Select-Object -First 1
Result 'installer_built' ($null -ne $setup) $setup.Name
$hash = (Get-FileHash $setup.FullName -Algorithm SHA256).Hash.ToLower()
"$hash  $($setup.Name)" | Out-File "$root\dist\SHA256SUMS.txt" -Encoding ascii
Note ("SHA-256: $hash  size: " + [math]::Round($setup.Length / 1MB, 2) + " MB")
$sig = Get-AuthenticodeSignature $setup.FullName
Note ("Authenticode: " + $sig.Status)

# ---------- تثبيت صامت ----------
Section 'Silent install (per-user, no admin needed)'
$p = Start-Process $setup.FullName -ArgumentList '/S' -Wait -PassThru
$exe = "$env:LOCALAPPDATA\Programs\milano-connect-gateway\MILANO Connect Gateway.exe"
Result 'install_exit_code' ($p.ExitCode -eq 0) "code=$($p.ExitCode)"
Result 'installed_exe_exists' (Test-Path $exe) $exe
Result 'start_menu_shortcut' (Test-Path "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\MILANO Connect Gateway.lnk")
Result 'desktop_shortcut' ((Test-Path "$env:USERPROFILE\Desktop\MILANO Connect Gateway.lnk") -or (Test-Path "$env:PUBLIC\Desktop\MILANO Connect Gateway.lnk"))
Result 'network_script_bundled' (Test-Path "$env:LOCALAPPDATA\Programs\milano-connect-gateway\resources\network-fix.ps1")

# ---------- جدار الحماية و PortProxy (بصلاحية مسؤول كما يصير بعد موافقة المستخدم) ----------
Section 'Firewall rule + old PortProxy cleanup'
$fwBefore = (Get-NetFirewallProfile | ForEach-Object { "$($_.Name)=$($_.Enabled)" }) -join ' '
netsh interface portproxy add v4tov4 listenport=8765 listenaddress=0.0.0.0 connectport=8765 connectaddress=127.0.0.1 | Out-Null
netsh interface portproxy add v4tov4 listenport=9999 listenaddress=0.0.0.0 connectport=9999 connectaddress=127.0.0.1 | Out-Null
$diagBefore = node -e "const N=require('./src/core/net');N.windowsChecks().then(w=>{console.log(JSON.stringify(N.diagnose({listening:false,bindError:null,lan:N.lanAddresses(),win:w}).map(x=>x.code)))})"
Note "diagnose before fix: $diagBefore"
Result 'diagnose_detects_old_portproxy' ($diagBefore -match 'old_portproxy')
Result 'diagnose_detects_missing_firewall' ($diagBefore -match 'firewall_missing')
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\Programs\milano-connect-gateway\resources\network-fix.ps1" -Action fix -Port 8765
Result 'network_fix_exit' ($LASTEXITCODE -eq 0)
$rule = Get-NetFirewallRule -DisplayName 'MILANO Connect Gateway' -ErrorAction SilentlyContinue
$pf = $rule | Get-NetFirewallPortFilter
$af = $rule | Get-NetFirewallAddressFilter
Result 'firewall_rule_inbound_tcp_8765_private_only' (($rule.Direction -eq 'Inbound') -and ($rule.Profile -eq 'Private') -and ($pf.LocalPort -eq '8765') -and ($pf.Protocol -eq 'TCP')) "profile=$($rule.Profile) port=$($pf.LocalPort) remote=$($af.RemoteAddress)"
$pp = netsh interface portproxy show v4tov4 | Out-String
Result 'old_portproxy_8765_removed' (-not ($pp -match '\s8765\s'))
Result 'unrelated_portproxy_untouched' ($pp -match '\s9999\s')
netsh interface portproxy delete v4tov4 listenport=9999 listenaddress=0.0.0.0 | Out-Null
$fwAfter = (Get-NetFirewallProfile | ForEach-Object { "$($_.Name)=$($_.Enabled)" }) -join ' '
Result 'firewall_profiles_unchanged' ($fwAfter -eq $fwBefore) "before: $fwBefore / after: $fwAfter"

# ---------- فحص ذاتي للنسخة المثبتة ----------
Section 'Installed app selftest (Electron: utilityProcess, node:sqlite, DPAPI, LAN)'
$st = "$root\reports\selftest.json"
$p = Start-Process $exe -ArgumentList "--selftest=$st" -Wait -PassThru
Result 'selftest_exit_code' ($p.ExitCode -eq 0) "code=$($p.ExitCode)"
if (Test-Path $st) {
  $j = Get-Content $st -Raw -Encoding utf8 | ConvertFrom-Json
  Note ("electron " + $j.electron + " node " + $j.node)
  foreach ($c in $j.checks) { Result ("selftest:" + $c.name) $c.ok ("" + ($c.detail | ConvertTo-Json -Compress -Depth 4)) }
} else { Result 'selftest_report' $false 'missing' }

# ---------- تشغيل فعلي ----------
Section 'Real run: tray app + server on 0.0.0.0:8765'
$proc = Start-Process $exe -ArgumentList '--hidden' -PassThru
Start-Sleep -Seconds 25
$listen = Get-NetTCPConnection -LocalPort 8765 -State Listen -ErrorAction SilentlyContinue | Select-Object -First 1
Result 'listening_8765' ($null -ne $listen) ("address=" + $listen.LocalAddress)
Result 'listening_all_interfaces' ($listen.LocalAddress -eq '0.0.0.0')
$lan = (Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' } | Select-Object -First 1).IPAddress
try { $h = Invoke-RestMethod "http://$($lan):8765/health" -TimeoutSec 8; Result 'lan_health' ($h.ok -eq $true) "http://$($lan):8765" } catch { Result 'lan_health' $false $_.Exception.Message }
try { Invoke-RestMethod "http://127.0.0.1:8765/api/v1/status" -TimeoutSec 8 | Out-Null; Result 'status_requires_token' $false } catch { Result 'status_requires_token' ($_.Exception.Response.StatusCode.value__ -eq 401) }
$data = "$env:APPDATA\MILANO Connect Gateway"
Result 'userdata_created' (Test-Path "$data\data\gateway.db")
Result 'token_dpapi_file' (Test-Path "$data\secrets\api-token.bin")
$tokFile = [IO.File]::ReadAllBytes("$data\secrets\api-token.bin")
Result 'token_not_plaintext' (-not ([Text.Encoding]::ASCII.GetString($tokFile) -match '^[A-Za-z0-9_-]{43}$'))
$autorun = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -ErrorAction SilentlyContinue
Result 'autostart_registered' (($autorun.PSObject.Properties | Where-Object { $_.Value -like '*MILANO Connect Gateway.exe*' }).Count -gt 0)
# واتساب ويب الحقيقي (بدون مسح QR ولا إرسال): نتأكد إن الصفحة تفتح عبر Edge وتوصل لمرحلة QR
$waLog = "$data\data\logs\gateway.log"
$waOk = $false
for ($i = 0; $i -lt 18 -and -not $waOk; $i++) { Start-Sleep -Seconds 5; if ((Test-Path $waLog) -and (Select-String -Path $waLog -Pattern 'whatsapp (qr_required|connected)' -Quiet)) { $waOk = $true } }
$waLines = if (Test-Path $waLog) { (Select-String -Path $waLog -Pattern 'whatsapp' | Select-Object -Last 6 | ForEach-Object { $_.Line }) -join ' || ' } else { 'no log' }
Result 'whatsapp_web_reaches_qr' $waOk $waLines
$edge = Get-Process msedge -ErrorAction SilentlyContinue
Note ("Edge (headless WhatsApp Web) processes: " + @($edge).Count + "  working set: " + [math]::Round((($edge | Measure-Object WorkingSet64 -Sum).Sum) / 1MB) + " MB")
$procs = Get-Process | Where-Object { $_.Path -eq $exe }
$mem = [math]::Round((($procs | Measure-Object WorkingSet64 -Sum).Sum) / 1MB)
Note "processes: $($procs.Count)  working set: $mem MB"
Result 'memory_under_600MB' ($mem -lt 600) "$mem MB"
# نسخة ثانية → قفل النسخة الواحدة
$p2 = Start-Process $exe -PassThru; Start-Sleep -Seconds 6
Result 'single_instance' ($p2.HasExited) ''
# تعطل الخادم → يرجع تلقائياً
$srv = Get-CimInstance Win32_Process | Where-Object { $_.ExecutablePath -eq $exe -and $_.CommandLine -like '*--type=utility*' -and $_.CommandLine -like '*node.mojom.NodeService*' } | Select-Object -First 1
if ($srv) {
  Stop-Process -Id $srv.ProcessId -Force
  Start-Sleep -Seconds 12
  $again = Get-NetTCPConnection -LocalPort 8765 -State Listen -ErrorAction SilentlyContinue
  Result 'server_crash_auto_restart' ($null -ne $again)
} else { Result 'server_crash_auto_restart' $false 'utility process not found' }
$hashBefore = (Get-FileHash "$data\secrets\api-token.bin").Hash
Get-Process | Where-Object { $_.Path -eq $exe } | Stop-Process -Force
Start-Sleep -Seconds 3

# ---------- ترقية بدون فقدان ----------
Section 'Upgrade in place (data and key kept)'
$p = Start-Process $setup.FullName -ArgumentList '/S' -Wait -PassThru
Result 'upgrade_exit_code' ($p.ExitCode -eq 0)
Result 'data_kept_after_upgrade' ((Test-Path "$data\data\gateway.db") -and ((Get-FileHash "$data\secrets\api-token.bin").Hash -eq $hashBefore))
Get-Process | Where-Object { $_.Path -eq $exe } | Stop-Process -Force -ErrorAction SilentlyContinue

# ---------- إزالة ----------
Section 'Uninstall (silent keeps data)'
$un = Get-ChildItem "$env:LOCALAPPDATA\Programs\milano-connect-gateway\Uninstall*.exe" | Select-Object -First 1
$p = Start-Process $un.FullName -ArgumentList '/S' -Wait -PassThru
Start-Sleep -Seconds 5
Result 'uninstall_exit_code' ($p.ExitCode -eq 0)
Result 'program_removed' (-not (Test-Path $exe))
Result 'data_kept_after_uninstall' (Test-Path "$data\data\gateway.db")

# ---------- الحزم ----------
Section 'Packages'
git archive --format=zip --prefix=MILANO-Connect-Gateway-2.0.0/ -o "$root\dist\MILANO-Connect-Gateway-2.0.0-source.zip" HEAD:milano-gateway
Copy-Item "$root\docs\*.md" "$root\dist\" -Force
Copy-Item "$root\reports\*" "$root\dist\" -Force
$results | ConvertTo-Json -Depth 5 | Out-File "$root\dist\windows-test-results.json" -Encoding utf8
Copy-Item $report "$root\dist\" -Force
Get-FileHash "$root\dist\*.zip" -Algorithm SHA256 | ForEach-Object { "$($_.Hash.ToLower())  $(Split-Path $_.Path -Leaf)" } | Out-File "$root\dist\SHA256SUMS.txt" -Append -Encoding ascii
Get-Content "$root\dist\SHA256SUMS.txt" | ForEach-Object { Note $_ }

$fail = @($results.GetEnumerator() | Where-Object { -not $_.Value.ok })
$nonCritical = @('selftest:firewall_rule_present', 'selftest:browser_for_whatsapp', 'selftest:lan_present', 'desktop_shortcut', 'whatsapp_web_reaches_qr')
$critical = @($fail | Where-Object { $nonCritical -notcontains $_.Key })
Section 'Summary'
Note ("passed: " + ($results.Count - $fail.Count) + " / " + $results.Count)
foreach ($f in $fail) { Note ("FAILED: " + $f.Key + " " + $f.Value.detail) }
if ($critical.Count -gt 0) { exit 1 } else { exit 0 }
