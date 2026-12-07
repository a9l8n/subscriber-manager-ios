# Reproducible database test environment.
#
# Temporarily adds sqflite_common_ffi (same as tool/ci_quality_gate.sh), runs
# the requested tests, then restores pubspec.yaml/pubspec.lock and
# analysis_options.yaml exactly to their Git state. It refuses to run if those
# files are already dirty, so user changes are never lost.
#
# Examples:
#   powershell -File tool/db_test_env.ps1
#   powershell -File tool/db_test_env.ps1 --tags integration test/integration/concurrency_scheduler_test.dart
param(
  [Parameter(ValueFromRemainingArguments = $true)]
  [string[]]$TestArgs
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Push-Location $root
$code = 0
try {
  $guarded = @('pubspec.yaml', 'pubspec.lock', 'analysis_options.yaml')
  $dirty = git status --porcelain -- $guarded
  if ($dirty) {
    throw "Guarded files are already modified; restore or commit them first: $dirty"
  }
  flutter pub add --dev sqflite_common_ffi | Out-Null
  if (-not $TestArgs -or $TestArgs.Count -eq 0) {
    $TestArgs = @('--tags', 'integration', 'test/integration')
  }
  flutter test @TestArgs
  $code = $LASTEXITCODE
}
finally {
  git checkout -- pubspec.yaml pubspec.lock 2>$null
  flutter pub get --offline 2>$null | Out-Null
  # The Flutter tool rewrites analysis_options.yaml on pub get; restore last.
  git checkout -- analysis_options.yaml 2>$null
  Pop-Location
}
exit $code
