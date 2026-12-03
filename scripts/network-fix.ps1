# MILANO Connect Gateway — إصلاح الشبكة (يشتغل بصلاحية المسؤول فقط بعد موافقة المستخدم)
# - قاعدة جدار حماية للمنفذ 8765: وارد، TCP، الشبكات الخاصة فقط، ومن نفس الشبكة المحلية فقط.
# - إزالة PortProxy القديم اللي يخص البرنامج فقط (8765 → 127.0.0.1:8765). أي قاعدة ثانية ما تنلمس.
# - تحويل شبكة معيّنة لـ «خاصة» فقط إذا طلب المستخدم ذلك صراحةً.
# ما يعطّل جدار الحماية وما يفتح أي منفذ بالراوتر.
param(
  [ValidateSet('fix', 'firewall', 'portproxy', 'private', 'remove')][string]$Action = 'fix',
  [int]$Port = 8765,
  [string]$Alias = ''
)
$ErrorActionPreference = 'Stop'
$name = 'MILANO Connect Gateway'
$log = Join-Path $env:TEMP 'milano-network-fix.log'
function Log($m) { Add-Content -Path $log -Value ("{0} {1}" -f (Get-Date -Format s), $m) -Encoding UTF8 }

try {
  if ($Action -in @('fix', 'firewall')) {
    Get-NetFirewallRule -DisplayName $name -ErrorAction SilentlyContinue | Remove-NetFirewallRule
    New-NetFirewallRule -DisplayName $name -Description 'MILANO Connect Gateway: iPhone app access on private local network only' `
      -Direction Inbound -Action Allow -Protocol TCP -LocalPort $Port -Profile Private -RemoteAddress LocalSubnet | Out-Null
    Log "firewall rule set port=$Port profile=Private remote=LocalSubnet"
  }
  if ($Action -in @('fix', 'portproxy')) {
    $lines = netsh interface portproxy show v4tov4
    foreach ($l in $lines) {
      if ($l -match '^\s*(\S+)\s+(\d+)\s+(\S+)\s+(\d+)\s*$') {
        $la = $matches[1]; $lp = [int]$matches[2]; $ca = $matches[3]; $cp = [int]$matches[4]
        if ($lp -eq $Port -and $cp -eq $Port -and ($ca -eq '127.0.0.1' -or $ca -eq 'localhost')) {
          netsh interface portproxy delete v4tov4 listenport=$lp listenaddress=$la | Out-Null
          Log "removed old portproxy $la`:$lp -> $ca`:$cp"
        }
      }
    }
  }
  if ($Action -eq 'private') {
    if (-not $Alias) { throw 'Alias required' }
    Set-NetConnectionProfile -InterfaceAlias $Alias -NetworkCategory Private
    Log "network '$Alias' set to Private"
  }
  if ($Action -eq 'remove') {
    Get-NetFirewallRule -DisplayName $name -ErrorAction SilentlyContinue | Remove-NetFirewallRule
    Log 'firewall rule removed'
  }
  exit 0
} catch {
  Log ("error: " + $_.Exception.Message)
  exit 1
}
