# Reproducible build of MILANO-ZEUS-Setup.exe from a clean checkout. Run from the repo root on Windows x64 with
# Flutter + Visual Studio 2022 C++ tools (+ .NET Framework csc.exe, IExpress which ship with Windows).
# The windows/ platform folder is NOT tracked in Git: it is generated here (flutter create), exactly like CI did.
# Builds the full Flutter Windows app (lib/main_windows.dart) AND the headless central server (lib/main_server.dart),
# the service host (tools/windows_service/MilanoServerHost.cs), bundles the VC++ runtime app-locally, and packs everything.
param([string]$OutDir = (Join-Path $PWD 'build\installer'), [switch]$KeepWork)
$ErrorActionPreference = 'Stop'
function Run($exe, [string[]]$a) { & $exe @a; if ($LASTEXITCODE -ne 0) { throw "$exe $($a -join ' ') failed ($LASTEXITCODE)" } }
$repo = (Get-Location).Path
$work = Join-Path ([IO.Path]::GetTempPath()) ('mze_' + [guid]::NewGuid().ToString('N').Substring(0,8))
New-Item -ItemType Directory -Force -Path $work, $OutDir | Out-Null
$src = Join-Path $work 'src'; New-Item -ItemType Directory -Path $src | Out-Null
$zip = Join-Path $work 'src.zip'
Run git @('-C',$repo,'archive','--format=zip',"--output=$zip",'HEAD'); Expand-Archive -LiteralPath $zip -DestinationPath $src
$commit = (git -C $repo rev-parse HEAD).Trim()
Push-Location $src
try {
  Run flutter @('create','--platforms=windows','--org','com.subscribermanager','--project-name','wakeel_app','.')
  Remove-Item test\widget_test.dart -ErrorAction SilentlyContinue
  Run flutter @('pub','add','sqflite_common_ffi','sqlite3_flutter_libs')   # build-time only desktop DB packages
  Run flutter @('pub','get')
  Run dart @('run','flutter_launcher_icons','-f','tools_windows_icon.yaml')
  $rel = 'build\windows\x64\runner\Release'
  $stage = Join-Path $work 'stage'; New-Item -ItemType Directory -Force -Path "$stage\app","$stage\server" | Out-Null
  Run flutter @('build','windows','--release','-t','lib/main_windows.dart')
  Copy-Item "$rel\*" "$stage\app" -Recurse -Force
  Run flutter @('build','windows','--release','-t','lib/main_server.dart')
  Copy-Item "$rel\*" "$stage\server" -Recurse -Force
  foreach ($d in 'app','server') { foreach ($f in 'wakeel_app.exe','flutter_windows.dll','data\app.so','data\icudtl.dat','sqlcipher.dll') {
      if (-not (Test-Path "$stage\$d\$f")) { throw "Incomplete Flutter release: $d\$f" } } }
  # VC++ runtime app-local (Microsoft-redistributable CRT DLLs) so clean Windows 10/11 machines need nothing installed
  $crt = Get-ChildItem "${env:ProgramFiles(x86)}\Microsoft Visual Studio\2022\*\VC\Redist\MSVC\*\x64\Microsoft.VC14*.CRT" -Directory -ErrorAction SilentlyContinue |
         Sort-Object FullName | Select-Object -Last 1
  if (-not $crt) { throw 'VC++ CRT redistributable folder not found' }
  foreach ($d in 'app','server') { foreach ($n in 'vcruntime140.dll','vcruntime140_1.dll','msvcp140.dll','msvcp140_1.dll','msvcp140_2.dll','concrt140.dll') {
      $p = Join-Path $crt.FullName $n; if (Test-Path $p) { Copy-Item $p "$stage\$d" -Force } } }
  # service host (csc from the .NET Framework that ships with Windows)
  $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
  Run $csc @('-nologo','-target:exe',"-out:$stage\MilanoServerHost.exe",'-r:System.ServiceProcess.dll',"$src\tools\windows_service\MilanoServerHost.cs")
  Copy-Item "$src\tools\windows_installer\install.ps1","$src\tools\windows_installer\uninstall.ps1" $stage -Force
  # payload + IExpress self-extracting setup
  $pack = Join-Path $work 'pack'; New-Item -ItemType Directory -Path $pack | Out-Null
  Compress-Archive -Path "$stage\*" -DestinationPath "$pack\payload.zip" -Force
  Copy-Item "$src\tools\windows_installer\setup_stub.cmd" "$pack\setup.cmd" -Force
  $target = Join-Path $OutDir 'MILANO-ZEUS-Setup.exe'
  $sed = @"
[Version]
Class=IEXPRESS
SEDVersion=3
[Options]
PackagePurpose=InstallApp
ShowInstallProgramWindow=0
HideExtractAnimation=1
UseLongFileName=1
InsideCompressed=0
CAB_FixedSize=0
CAB_ResvCodeSigning=0
RebootMode=N
InstallPrompt=%InstallPrompt%
DisplayLicense=%DisplayLicense%
FinishMessage=%FinishMessage%
TargetName=%TargetName%
FriendlyName=%FriendlyName%
AppLaunched=%AppLaunched%
PostInstallCmd=%PostInstallCmd%
AdminQuietInstCmd=%AdminQuietInstCmd%
UserQuietInstCmd=%UserQuietInstCmd%
SourceFiles=SourceFiles
[Strings]
InstallPrompt=
DisplayLicense=
FinishMessage=
TargetName=$target
FriendlyName=MILANO ZEUS ELITE Setup
AppLaunched=cmd /c setup.cmd
PostInstallCmd=<None>
AdminQuietInstCmd=
UserQuietInstCmd=
FILE0="setup.cmd"
FILE1="payload.zip"
[SourceFiles]
SourceFiles0=$pack\
[SourceFiles0]
%FILE0%=
%FILE1%=
"@
  $sedPath = Join-Path $pack 'mze.sed'
  [IO.File]::WriteAllText($sedPath, ($sed -replace "`r?`n","`r`n"), (New-Object Text.UTF8Encoding($false)))
  $p = Start-Process iexpress.exe -ArgumentList '/N','/Q',$sedPath -PassThru
  if (-not $p.WaitForExit(180000)) { $p.Kill(); throw 'IExpress timed out' }
  if (-not (Test-Path $target)) { throw "IExpress did not produce $target (exit $($p.ExitCode))" }
  $h = (Get-FileHash $target -Algorithm SHA256).Hash.ToLower()
  "commit=$commit`nsha256=$h`nsize=$((Get-Item $target).Length)" | Set-Content (Join-Path $OutDir 'BUILD_INFO.txt')
  Write-Host "OK $target  sha256=$h  commit=$commit"
} finally { Pop-Location; if (-not $KeepWork) { Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue } }
