# Builds the service host and checks it in console mode with a fake server.
# Installs nothing and needs no administrator rights.
$ErrorActionPreference = 'Stop'
$work = Join-Path ([IO.Path]::GetTempPath()) ("milano-host-" + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory $work | Out-Null
$csc = "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
$exe = Join-Path $work 'MilanoServerHost.exe'
& $csc /nologo /warnaserror /r:System.ServiceProcess.dll "/out:$exe" (Join-Path $PSScriptRoot 'MilanoServerHost.cs')
if ($LASTEXITCODE -ne 0) { throw 'build failed' }

# Fake server: records each start; "crash" mode fails once, then waits for the stop file.
$fake = Join-Path $work 'fake server.ps1'
@'
param($stop, $runs, $mode)
Add-Content $runs 'start'
if ($mode -eq 'usage') { exit 64 }
if (@(Get-Content $runs).Count -eq 1) { exit 1 }
while (-not (Test-Path $stop)) { Start-Sleep -Milliseconds 100 }
Add-Content $runs 'clean-stop'
'@ | Set-Content $fake -Encoding utf8

function Invoke-Host($mode, $seconds) {
    $stop = Join-Path $work "$mode.stop"
    $runs = Join-Path $work "$mode.runs"
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = $exe
    $info.Arguments = "--console --exe powershell.exe --stop-file `"$stop`" --log `"$work\$mode.log`" --restart-delay-ms 200 -- -NoProfile -ExecutionPolicy Bypass -File `"$fake`" `"$stop`" `"$runs`" $mode"
    $info.UseShellExecute = $false
    $info.RedirectStandardInput = $true
    $process = [Diagnostics.Process]::Start($info)
    Start-Sleep -Seconds $seconds
    $process.StandardInput.WriteLine()
    if (-not $process.WaitForExit(60000)) { $process.Kill(); throw "$mode hung" }
    return @{ Code = $process.ExitCode; Runs = @(Get-Content $runs) }
}

$crash = Invoke-Host 'crash' 8
if ($crash.Code -ne 0 -or ($crash.Runs -join ',') -ne 'start,start,clean-stop') {
    throw "restart/clean stop failed: $($crash.Code) $($crash.Runs -join ',')"
}
$usage = Invoke-Host 'usage' 4
if ($usage.Code -ne 1 -or $usage.Runs.Count -ne 1) {
    throw "usage error must not restart: $($usage.Code) $($usage.Runs -join ',')"
}
Remove-Item -Recurse -Force $work
'OK: build, restart after crash, clean stop, no restart on usage error'
