[CmdletBinding()]
param(
  [string]$OutputDirectory = (Join-Path $PSScriptRoot 'windows-dist'),
  [string]$InnoCompiler
)

$ErrorActionPreference = 'Stop'
if ($env:OS -ne 'Windows_NT' -or
    [Runtime.InteropServices.RuntimeInformation]::OSArchitecture -ne 'X64') {
  throw 'Run this script on an x64 Windows host with Flutter and Visual Studio C++.'
}
if (-not $InnoCompiler) {
  $InnoCompiler = Join-Path ${env:ProgramFiles(x86)} 'Inno Setup 6/ISCC.exe'
}
if (-not (Test-Path -LiteralPath $InnoCompiler)) {
  throw 'Inno Setup 6 is required. Pass its ISCC.exe path with -InnoCompiler.'
}
foreach ($tool in @('git', 'flutter', 'dart', 'nuget.exe')) {
  if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) { throw "$tool is required on PATH." }
}
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
if (-not (Test-Path -LiteralPath $vswhere)) { throw 'Install Visual Studio 2022 with Desktop development with C++.' }
$vs = & $vswhere -latest -version '[17.0,18.0)' -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 Microsoft.VisualStudio.Component.VC.CMake.Project -property installationPath
if (-not $vs) { throw 'Visual Studio 2022 C++ x64 tools and CMake were not found.' }
$repo = $PSScriptRoot
$output = (New-Item -ItemType Directory -Force -Path $OutputDirectory).FullName
$stage = Join-Path ([IO.Path]::GetTempPath()) ('milano-' + [guid]::NewGuid())
New-Item -ItemType Directory -Path $stage | Out-Null

function Invoke-Checked {
  param([string]$Program, [string[]]$Arguments)
  & $Program @Arguments
  if ($LASTEXITCODE -ne 0) { throw "$Program exited with $LASTEXITCODE" }
}

Push-Location $stage
try {
  $zip = Join-Path $stage 'source.zip'
  Invoke-Checked git @('-C', $repo, 'archive', '--format=zip', "--output=$zip", 'HEAD')
  Expand-Archive -LiteralPath $zip -DestinationPath $stage
  Remove-Item -LiteralPath $zip

  Invoke-Checked flutter @('pub', 'add', 'sqflite_common_ffi')
  Invoke-Checked flutter @('analyze', '--no-fatal-infos')
  Invoke-Checked flutter @('test', '--exclude-tags', 'perf,integration')
  Invoke-Checked flutter @('test', '--tags', 'integration', 'test/integration')
  $performanceArgs = @("test", "--tags", "perf", "--concurrency=1")
  & "flutter" @performanceArgs
  if ($LASTEXITCODE -ne 0) { Write-Warning 'The advisory performance suite reported a failure.' }

  Invoke-Checked dart @('run', 'flutter_launcher_icons', '-f', 'tools_windows_icon.yaml')
  Invoke-Checked flutter @('build', 'windows', '--release', '-t', 'lib/main_windows.dart')
  $release = Join-Path $stage 'build/windows/x64/runner/Release'
  foreach ($file in @('wakeel_app.exe', 'flutter_windows.dll', 'data/icudtl.dat', 'data/app.so', 'flutter_inappwebview_windows_plugin.dll')) {
    if (-not (Test-Path -LiteralPath (Join-Path $release $file))) {
      throw "Incomplete Flutter Release: $file"
    }
  }

  $runtime = Join-Path $stage 'runtime'
  New-Item -ItemType Directory -Path $runtime | Out-Null
  $downloads = @{
    'vc_redist.x64.exe' = 'https://aka.ms/vs/17/release/vc_redist.x64.exe'
    'WebView2Setup.exe' = 'https://go.microsoft.com/fwlink/?linkid=2124703'
  }
  foreach ($entry in $downloads.GetEnumerator()) {
    $destination = Join-Path $runtime $entry.Key
    Invoke-WebRequest $entry.Value -UseBasicParsing -OutFile $destination
    $signature = Get-AuthenticodeSignature -LiteralPath $destination
    if ($signature.Status -ne 'Valid' -or
        $signature.SignerCertificate.Subject -notmatch '(?:^|, )CN=Microsoft Corporation(?:,|$)') {
      throw "Microsoft signature validation failed: $($entry.Key)"
    }
  }

  $template = Join-Path $stage 'tool/windows/milano.iss'
  Invoke-Checked $InnoCompiler @("/DReleaseDir=$release", "/DOutputDir=$output", "/DRuntimeDir=$runtime", $template)
  $setup = Join-Path $output 'MILANO-Smart-Control-Setup.exe'
  if (-not (Test-Path -LiteralPath $setup)) { throw 'Setup executable is missing.' }
  $hash = Get-FileHash -LiteralPath $setup -Algorithm SHA256
  "$($hash.Hash.ToLowerInvariant())  $([IO.Path]::GetFileName($setup))" |
    Set-Content -LiteralPath "$setup.sha256" -Encoding ascii
  $hash
  Get-AuthenticodeSignature -LiteralPath $setup | Select-Object -Property @("Status", "SignerCertificate")
} finally {
  Pop-Location
  Remove-Item -LiteralPath $stage -Recurse -Force
}
