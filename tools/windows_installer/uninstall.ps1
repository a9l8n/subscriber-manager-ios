# Safe uninstall: stops/removes service and program files. DATA FOLDER IS KEPT (ProgramData\MILANO ZEUS ELITE).
$ErrorActionPreference = 'Continue'
$dir  = Join-Path $env:ProgramFiles 'MILANO ZEUS ELITE'
$data = Join-Path $env:ProgramData  'MILANO ZEUS ELITE\data'
$s = Get-Service -Name MilanoServer -ErrorAction SilentlyContinue
if ($s) {
  if ($s.Status -ne 'Stopped') { Stop-Service -Name MilanoServer -Force; try { (Get-Service MilanoServer).WaitForStatus('Stopped','00:01:00') } catch { Write-Host 'service did not stop in 60s'; exit 4 } }
  & sc.exe delete MilanoServer | Out-Null
}
Get-NetFirewallRule -DisplayName 'MILANO ZEUS Server (LAN, TLS)' -ErrorAction SilentlyContinue | Remove-NetFirewallRule
Remove-Item (Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs\MILANO ZEUS ELITE.lnk') -Force -ErrorAction SilentlyContinue
Remove-Item (Join-Path ([Environment]::GetFolderPath('CommonDesktopDirectory')) 'MILANO ZEUS ELITE.lnk') -Force -ErrorAction SilentlyContinue
Remove-Item "$dir\app","$dir\server" -Recurse -Force -ErrorAction SilentlyContinue
Write-Host "Program files removed. Data kept at: $data"
