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
trap { Log ('FAILED: ' + $_.Exception.Message + ' | line ' + $_.InvocationInfo.ScriptLineNumber + ' | ' + $_.InvocationInfo.Line.Trim()); exit 4 }
Log 'install start'
# 1) stop an existing service cleanly (upgrade); data is never touched
$existing = Get-Service -Name $svc -ErrorAction SilentlyContinue
if ($existing -and $existing.Status -ne 'Stopped') {
  # SCM stop: the host then stops the server gracefully via the stop file and does NOT restart it.
  Stop-Service -Name $svc -Force
  try { (Get-Service -Name $svc).WaitForStatus('Stopped','00:01:00') } catch { Log 'service did not stop in 60s'; throw }
}
Remove-Item (Join-Path $data 'stop') -Force -ErrorAction SilentlyContinue
Get-Process -Name 'wakeel_app','milano_server' -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$dir*" } | Stop-Process -Force
# 2) copy files
New-Item -ItemType Directory -Force -Path "$dir\app","$dir\server" | Out-Null
Copy-Item -Path (Join-Path $Src 'app\*')    -Destination "$dir\app"    -Recurse -Force
Copy-Item -Path (Join-Path $Src 'server\*') -Destination "$dir\server" -Recurse -Force
Copy-Item -Path (Join-Path $Src 'MilanoServerHost.exe') -Destination $dir -Force
Copy-Item -Path (Join-Path $Src 'uninstall.ps1') -Destination $dir -Force
# 3) data folder: administrators + SYSTEM only
$o = & icacls.exe $data /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' 2>&1 | Out-String; if ($LASTEXITCODE -ne 0) { throw ('icacls failed: ' + $o.Trim()) }
# 3b) server identity (R17): self-signed TLS certificate created ONCE per machine and kept across upgrades.
# Clients pin this exact certificate after the user compares its SHA-256 fingerprint (no CA, no verification bypass).
$tlsDir = Join-Path $data 'tls'; $certPem = Join-Path $tlsDir 'cert.pem'; $keyPem = Join-Path $tlsDir 'key.pem'
function ToPem([string]$label, [byte[]]$der) {
  $b64 = [Convert]::ToBase64String($der); $sb = New-Object System.Text.StringBuilder
  [void]$sb.Append("-----BEGIN $label-----`n"); for ($i=0; $i -lt $b64.Length; $i+=64) { [void]$sb.Append($b64.Substring($i,[Math]::Min(64,$b64.Length-$i)) + "`n") }
  [void]$sb.Append("-----END $label-----`n"); $sb.ToString()
}
$tlsOk = $false
try {
  if (-not ((Test-Path $certPem) -and (Test-Path $keyPem))) {
    New-Item -ItemType Directory -Force -Path $tlsDir | Out-Null
    $rsa = New-Object System.Security.Cryptography.RSACng(2048)   # ephemeral key: nothing is written to any key store
    $req = New-Object System.Security.Cryptography.X509Certificates.CertificateRequest('CN=MILANO ZEUS ELITE Server', $rsa, [System.Security.Cryptography.HashAlgorithmName]::SHA256, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
    $san = New-Object System.Security.Cryptography.X509Certificates.SubjectAlternativeNameBuilder
    $san.AddDnsName('localhost'); $san.AddDnsName($env:COMPUTERNAME); $san.AddIpAddress([Net.IPAddress]::Loopback)
    foreach ($a in [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) { foreach ($u in $a.GetIPProperties().UnicastAddresses) { if ($u.Address.AddressFamily -eq 'InterNetwork') { try { $san.AddIpAddress($u.Address) } catch {} } } }
    $req.CertificateExtensions.Add($san.Build())
    $req.CertificateExtensions.Add((New-Object System.Security.Cryptography.X509Certificates.X509BasicConstraintsExtension($false,$false,0,$true)))
    $cert = $req.CreateSelfSigned([DateTimeOffset]::UtcNow.AddDays(-1), [DateTimeOffset]::UtcNow.AddYears(10))
    # private key -> PKCS#1 DER (RSAPrivateKey) -> PEM; assembled by hand from the in-memory RSA parameters
    $rp = $rsa.ExportParameters($true)
    $der = New-Object 'System.Collections.Generic.List[byte]'
    function DerLen([int]$n) { if ($n -lt 128) { [byte[]]@($n) } elseif ($n -lt 256) { [byte[]]@(0x81,$n) } else { [byte[]]@(0x82, ($n -shr 8), ($n -band 255)) } }
    function DerInt([byte[]]$b) { $i = 0; while ($i -lt $b.Length - 1 -and $b[$i] -eq 0) { $i++ }; $v = New-Object 'System.Collections.Generic.List[byte]'
      if ($b[$i] -band 0x80) { $v.Add(0) }; for ($j = $i; $j -lt $b.Length; $j++) { $v.Add($b[$j]) }
      $o = New-Object 'System.Collections.Generic.List[byte]'; $o.Add(2); $o.AddRange([byte[]](DerLen $v.Count)); $o.AddRange($v); ,$o.ToArray() }
    foreach ($f in @([byte[]]@(0), $rp.Modulus, $rp.Exponent, $rp.D, $rp.P, $rp.Q, $rp.DP, $rp.DQ, $rp.InverseQ)) { $der.AddRange([byte[]](DerInt $f)) }
    $seq = New-Object 'System.Collections.Generic.List[byte]'; $seq.Add(0x30); $seq.AddRange([byte[]](DerLen $der.Count)); $seq.AddRange($der)
    $key1 = $seq.ToArray()
    [IO.File]::WriteAllText($keyPem,  (ToPem 'RSA PRIVATE KEY' $key1), (New-Object System.Text.UTF8Encoding($false)))
    [IO.File]::WriteAllText($certPem, (ToPem 'CERTIFICATE' $cert.RawData), (New-Object System.Text.UTF8Encoding($false)))
    Log 'server TLS identity created'
  }
  $tlsOk = (Test-Path $certPem) -and (Test-Path $keyPem)
} catch { Log ('WARNING: TLS identity could not be created: ' + $_.Exception.Message + ' -> the server stays on loopback only') }
$fp = $null; $thumb = $null
if ($tlsOk) {
  $der = [Convert]::FromBase64String(((Get-Content -Raw $certPem) -replace '-----[A-Z ]+-----','' -replace '\s',''))
  $fp = (([Security.Cryptography.SHA256]::Create().ComputeHash($der) | ForEach-Object { $_.ToString('X2') }) -join ':')
  $thumb = (New-Object System.Security.Cryptography.X509Certificates.X509Certificate2 (,$der)).Thumbprint
  $pub = Join-Path $env:PUBLIC 'Documents\MILANO-ZEUS-server-fingerprint.txt'
  "MILANO ZEUS ELITE server certificate SHA-256 fingerprint`r`n$fp`r`nCompare it with the fingerprint shown on the phone/PC when it first connects." | Set-Content -Path $pub -Encoding UTF8
  Set-Content -Path (Join-Path $data 'server-fingerprint.txt') -Value $fp -Encoding ASCII
  Log ('server certificate SHA-256: ' + $fp)
}
# 4) service (LocalSystem, auto start, restart on failure). With TLS it listens on the LAN (firewall: Private/Domain profiles, local subnet only); without TLS it stays on loopback.
$bin = '"{0}\MilanoServerHost.exe" --exe "{0}\server\wakeel_app.exe" --stop-file "{1}\stop" --log "{1}\host.log" -- --database "{1}\milano.db" --stop-file "{1}\stop"' -f $dir,$data
if ($tlsOk) { $bin += (' --bind 0.0.0.0 --allow-lan --tls-cert "{0}" --tls-key "{1}"' -f $certPem,$keyPem) }
if (-not $existing) {
  # New-Service passes the binary path verbatim (sc.exe + PowerShell 5.1 mangles embedded quotes -> "Command line option syntax error")
  New-Service -Name $svc -BinaryPathName $bin -DisplayName 'MILANO ZEUS Central Server' -StartupType Automatic -Description 'MILANO ZEUS ELITE central server (office primary)' | Out-Null
} else {
  Set-Service -Name $svc -StartupType Automatic
  Set-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Services\$svc" -Name ImagePath -Value $bin
  Log 'service ImagePath updated'
}
$o = & sc.exe failure $svc reset= 600 actions= restart/5000/restart/30000 2>&1 | Out-String; Log ('sc failure: ' + ($o -replace '\s+',' ').Trim())
if (-not (Get-Service -Name $svc -ErrorAction SilentlyContinue)) { throw 'service registration failed' }
Log 'service registered'
# LAN firewall rule only with TLS: Private/Domain profiles, local subnet only (never Public, never the internet).
$ruleName = 'MILANO ZEUS Server (LAN, TLS)'
Get-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue | Remove-NetFirewallRule
if ($tlsOk) {
  New-NetFirewallRule -DisplayName $ruleName -Direction Inbound -Action Allow -Protocol TCP -LocalPort 4848 -Profile Private,Domain -RemoteAddress LocalSubnet -Program "$dir\server\wakeel_app.exe" | Out-Null
  Log 'firewall rule created: TCP 4848, Private/Domain, local subnet'
}
Start-Service $svc
# 5) verify the API answers (bounded)
$ok = $false
$healthScheme = 'http'
if ($tlsOk) {
  # accept ONLY the certificate we just generated (thumbprint match), for this local probe
  Add-Type -TypeDefinition 'using System.Net.Security;using System.Security.Cryptography.X509Certificates;public static class MzePin{public static string Thumb;public static RemoteCertificateValidationCallback Callback=Check;static bool Check(object s,X509Certificate c,X509Chain ch,SslPolicyErrors e){return c!=null && new X509Certificate2(c).Thumbprint==Thumb;}}' -ErrorAction SilentlyContinue
  [MzePin]::Thumb = $thumb
  [Net.ServicePointManager]::ServerCertificateValidationCallback = [MzePin]::Callback
  $healthScheme = 'https'
}
for ($i=0; $i -lt 30 -and -not $ok; $i++) {
  Start-Sleep -Seconds 1
  try { $r = Invoke-WebRequest -UseBasicParsing -Uri ($healthScheme + '://127.0.0.1:4848/api/v1/health') -TimeoutSec 2; if ($r.StatusCode -eq 200) { $ok = $true } } catch {}
}
if ($ok) { Log ('server health: OK (' + $healthScheme + ')') } else { Log 'WARNING: service started but /api/v1/health did not answer within 30s. See host.log in the data folder.' }
# 6) shortcuts
$ws = New-Object -ComObject WScript.Shell
$sm = Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs'
$lnk = $ws.CreateShortcut((Join-Path $sm 'MILANO ZEUS ELITE.lnk')); $lnk.TargetPath = "$dir\app\wakeel_app.exe"; $lnk.WorkingDirectory = "$dir\app"; $lnk.Save()
$lnk2 = $ws.CreateShortcut((Join-Path ([Environment]::GetFolderPath('CommonDesktopDirectory')) 'MILANO ZEUS ELITE.lnk')); $lnk2.TargetPath = "$dir\app\wakeel_app.exe"; $lnk2.WorkingDirectory = "$dir\app"; $lnk2.Save()
if ($tlsOk) { Log 'Pair phones/PCs using https://<this-PC-IP>:4848 and compare the fingerprint above (also saved in Public Documents).' }
Log "install done (health_ok=$ok)"
if ($ok) { exit 0 } else { exit 3 }
