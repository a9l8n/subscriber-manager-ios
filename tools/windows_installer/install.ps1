# MILANO ZEUS ELITE — Windows installer (field build). Requires administrator. Never deletes data.
param([string]$Src = $PSScriptRoot)
$ErrorActionPreference = 'Stop'
$id = [Security.Principal.WindowsIdentity]::GetCurrent()
if (-not ([Security.Principal.WindowsPrincipal]$id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  Write-Host 'Administrator rights are required.'; exit 5 }
$dir  = Join-Path $env:ProgramFiles 'MILANO ZEUS ELITE'
$data = Join-Path $env:ProgramData  'MILANO ZEUS ELITE\data'
$svc  = 'MilanoServer'
$log  = Join-Path $data 'install.log'
New-Item -ItemType Directory -Force -Path $data | Out-Null
function Log($m){ ('{0} {1}' -f (Get-Date -Format s), $m) | Tee-Object -FilePath $log -Append | Write-Host }
Log 'install start'
# 1) stop an existing service cleanly (upgrade); data is never touched
$existing = Get-Service -Name $svc -ErrorAction SilentlyContinue
if ($existing -and $existing.Status -ne 'Stopped') {
  New-Item -ItemType File -Force -Path (Join-Path $data 'stop') | Out-Null
  try { $existing.WaitForStatus('Stopped','00:00:45') } catch { Log 'service did not stop in 45s'; throw }
  Remove-Item (Join-Path $data 'stop') -Force -ErrorAction SilentlyContinue
}
Get-Process -Name 'wakeel_app','milano_server' -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$dir*" } | Stop-Process -Force
# 2) copy files
New-Item -ItemType Directory -Force -Path "$dir\app","$dir\server" | Out-Null
Copy-Item -Path (Join-Path $Src 'app\*')    -Destination "$dir\app"    -Recurse -Force
Copy-Item -Path (Join-Path $Src 'server\*') -Destination "$dir\server" -Recurse -Force
Copy-Item -Path (Join-Path $Src 'MilanoServerHost.exe') -Destination $dir -Force
Copy-Item -Path (Join-Path $Src 'uninstall.ps1') -Destination $dir -Force
# 3) data folder: administrators + SYSTEM only
& icacls.exe $data /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' | Out-Null
# 4) service (LocalSystem, auto start, restart on failure). Listens on loopback only (no firewall rule is opened).
$bin = '"{0}\MilanoServerHost.exe" --exe "{0}\server\wakeel_app.exe" --stop-file "{1}\stop" --log "{1}\host.log" -- --database "{1}\milano.db" --stop-file "{1}\stop"' -f $dir,$data
if (-not $existing) { & sc.exe create $svc start= auto binPath= $bin DisplayName= 'MILANO ZEUS Central Server' | Out-Null }
else { & sc.exe config $svc binPath= $bin start= auto | Out-Null }
& sc.exe description $svc 'MILANO ZEUS ELITE central server (office primary)' | Out-Null
& sc.exe failure $svc reset= 600 actions= restart/5000/restart/30000/'""'/0 | Out-Null
Start-Service $svc
# 5) verify the API answers (bounded)
$ok = $false
for ($i=0; $i -lt 30 -and -not $ok; $i++) {
  Start-Sleep -Seconds 1
  try { $r = Invoke-WebRequest -UseBasicParsing -Uri 'http://127.0.0.1:4848/api/v1/health' -TimeoutSec 2; if ($r.StatusCode -eq 200) { $ok = $true } } catch {}
}
if ($ok) { Log 'server health: OK' } else { Log 'WARNING: service started but /api/v1/health did not answer within 30s. See host.log in the data folder.' }
# 6) shortcuts
$ws = New-Object -ComObject WScript.Shell
$sm = Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs'
$lnk = $ws.CreateShortcut((Join-Path $sm 'MILANO ZEUS ELITE.lnk')); $lnk.TargetPath = "$dir\app\wakeel_app.exe"; $lnk.WorkingDirectory = "$dir\app"; $lnk.Save()
$lnk2 = $ws.CreateShortcut((Join-Path ([Environment]::GetFolderPath('CommonDesktopDirectory')) 'MILANO ZEUS ELITE.lnk')); $lnk2.TargetPath = "$dir\app\wakeel_app.exe"; $lnk2.WorkingDirectory = "$dir\app"; $lnk2.Save()
Log "install done (health_ok=$ok)"
if ($ok) { exit 0 } else { exit 3 }
