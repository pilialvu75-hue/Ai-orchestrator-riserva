param([Parameter(Mandatory = $true)][string]$ReleaseDir)
$ErrorActionPreference = 'Stop'
$helper = Join-Path $ReleaseDir 'llama-completion.exe'
if (-not (Test-Path -LiteralPath $helper)) { throw 'Bundled llama-completion.exe is missing' }

# Check the actual linked executable, not just the configured Windows target.
$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
$vs = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
$dumpbin = Get-ChildItem -Path (Join-Path $vs 'VC\Tools\MSVC') -Filter dumpbin.exe -Recurse |
  Where-Object FullName -match 'Hostx64\\x64\\dumpbin.exe$' | Sort-Object FullName -Descending | Select-Object -First 1
if (-not $dumpbin) { throw 'dumpbin is required for the runtime import audit' }
$imports = & $dumpbin.FullName /imports $helper | Out-String
if ($LASTEXITCODE -ne 0) { throw 'Runtime import audit failed' }
$forbidden = @('WaitOnAddress', 'WakeByAddressSingle', 'WakeByAddressAll',
  'GetSystemTimePreciseAsFileTime', 'GetCurrentThreadStackLimits', 'CreateFile2',
  'GetTempPath2W', 'GetThreadDescription', 'SetThreadDescription',
  'api-ms-win-core-path-l1-1-0.dll', 'libomp', 'cudart', 'cublas', 'node.dll')
foreach ($symbol in $forbidden) {
  if ($imports -match [regex]::Escape($symbol)) { throw "Runtime imports unsupported dependency: $symbol" }
}
$imports | Set-Content -LiteralPath (Join-Path $ReleaseDir 'data\llama-imports.txt')

$temporary = Join-Path $env:RUNNER_TEMP 'windows-gguf-smoke'
New-Item -ItemType Directory -Path $temporary -Force | Out-Null
$model = Join-Path $temporary 'stories15M-q8_0.gguf'
$revision = 'def3e2dd70df35ecbf6403ea347de4c5977220c1'
Invoke-WebRequest "https://huggingface.co/ggml-org/tiny-llamas/resolve/$revision/stories15M-q8_0.gguf?download=true" -OutFile $model
$header = [IO.File]::OpenRead($model)
try {
  $magic = New-Object byte[] 4
  if ($header.Read($magic, 0, 4) -ne 4 -or [Text.Encoding]::ASCII.GetString($magic) -ne 'GGUF') { throw 'Invalid smoke model' }
} finally { $header.Dispose() }


# Hosted synthetic smoke only. Record exact package/model identity without
# exposing host paths, environment, event messages or inference text.
$modernSmoke = $env:AI_ORCHESTRATOR_WINDOWS_SMOKE_MODERN -eq '1'
$smokeStart = [DateTime]::UtcNow
if ($modernSmoke) {
  $modernDir = Join-Path $ReleaseDir 'runtime-modern'
  $modernHelper = Join-Path $modernDir 'llama-completion.exe'
  try {
    $items = @(Get-ChildItem -LiteralPath $modernDir -File | Where-Object {
      $_.Name -match '^[A-Za-z0-9._-]{1,100}\.(?:exe|dll)$'
    } | Sort-Object Name)
    foreach ($item in $items) {
      $digest = (Get-FileHash -LiteralPath $item.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
      Write-Output ("WINDOWS_GGUF_SMOKE_MANIFEST name={0} bytes={1} sha256={2}" -f $item.Name, $item.Length, $digest)
    }
    $modelDigest = (Get-FileHash -LiteralPath $model -Algorithm SHA256).Hash.ToLowerInvariant()
    Write-Output ("WINDOWS_GGUF_SMOKE_MODEL name=stories15M-q8_0.gguf revision={0} bytes={1} sha256={2}" -f $revision, (Get-Item -LiteralPath $model).Length, $modelDigest)
  } catch {
    Write-Output 'WINDOWS_GGUF_SMOKE_MANIFEST unavailable'
  }
}

function Write-ModernSmokeApplicationErrors {
  # Only events after the synthetic test began and with its exact app path.
  # Never read/emit the rendered event message, user, host, or unrelated paths.
  try {
    $events = @(Get-WinEvent -FilterHashtable @{
      LogName = 'Application'; ProviderName = 'Application Error'; Id = 1000
      StartTime = $smokeStart.ToLocalTime()
    } -MaxEvents 20 -ErrorAction Stop)
    $found = $false
    foreach ($event in $events) {
      $fields = @{}
      foreach ($datum in ([xml]$event.ToXml()).Event.EventData.Data) {
        if ($datum.Name -in @('AppPath','ModuleName','ExceptionCode')) {
          $fields[[string]$datum.Name] = [string]$datum.'#text'
        }
      }
      if ($fields.AppPath -ne $modernHelper) { continue }
      $module = $fields.ModuleName
      $exception = $fields.ExceptionCode
      if ($module -notmatch '^[A-Za-z0-9._-]{1,80}$') { $module = 'unavailable' }
      if ($exception -notmatch '^(?:0x)?[0-9a-fA-F]{8}$') { $exception = 'unavailable' }
      Write-Output ("WINDOWS_GGUF_SMOKE_APPLICATION_ERROR utc={0} module={1} exception={2}" -f $event.TimeCreated.ToUniversalTime().ToString('o'), $module, $exception)
      $found = $true
    }
    if (!$found) { Write-Output 'WINDOWS_GGUF_SMOKE_APPLICATION_ERROR unavailable' }
  } catch {
    Write-Output 'WINDOWS_GGUF_SMOKE_APPLICATION_ERROR unavailable'
  }
}

# Exercise the same Dart provider as the UI, with inherited overrides poisoned:
# the runtime must resolve next to the executable even when cwd is elsewhere.
$env:AI_ORCHESTRATOR_WINDOWS_SMOKE_HELPER = $helper
$env:AI_ORCHESTRATOR_WINDOWS_SMOKE_MODEL = $model
try {
  flutter test test/core/runtime/inference/windows_bundle_real_inference_test.dart --reporter expanded
  if ($LASTEXITCODE -ne 0) {
    if ($modernSmoke -and $env:GITHUB_ACTIONS -eq 'true') { Write-ModernSmokeApplicationErrors }
    throw 'Real bundled GGUF inference failed'
  }
  if ($env:AI_ORCHESTRATOR_WINDOWS_SMOKE_MODERN -eq '1') {
    flutter test test/core/runtime/inference/resident_completion_runtime_real_test.dart --reporter expanded
    if ($LASTEXITCODE -ne 0) { throw 'Resident GGUF cache, session isolation or cancellation test failed' }
  }
} finally {
  Remove-Item Env:AI_ORCHESTRATOR_WINDOWS_SMOKE_HELPER -ErrorAction SilentlyContinue
  Remove-Item Env:AI_ORCHESTRATOR_WINDOWS_SMOKE_MODEL -ErrorAction SilentlyContinue
}
Write-Output 'WINDOWS_BUNDLED_GGUF_INFERENCE_OK'
