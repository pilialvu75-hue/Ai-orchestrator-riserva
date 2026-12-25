# Investigation-only, same pinned public b11753 CPU payload as the existing
# AIVEXUS Windows package. No app build, provider, credentials or release.
# Do not use a successful probe to override any existing qualification failure.
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_OS -ne 'Windows' -or
    $env:GITHUB_EVENT_NAME -ne 'pull_request') { throw 'Hosted Windows PR diagnostic only' }

$work = Join-Path $env:RUNNER_TEMP ('modern-native-probe-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work | Out-Null
$archive = Join-Path $work 'cpu.zip'
$expanded = Join-Path $work 'expanded'
$runtime = Join-Path $work 'runtime-modern'
$model = Join-Path $work 'stories15M-q8_0.gguf'

function Require-PinnedFile([string]$Path, [string]$Digest) {
    if ((Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() -cne $Digest) {
        throw 'Pinned fixture digest mismatch'
    }
}

# Exactly the same release archive and CPU file allowlist as
# tool/bundle_windows_modern_runtime.ps1 (main 6914a333).
Invoke-WebRequest 'https://github.com/ggml-org/llama.cpp/releases/download/b11753/llama-b11753-bin-win-cpu-x64.zip' -OutFile $archive -MaximumRetryCount 3 -RetryIntervalSec 8
Require-PinnedFile $archive '1a88a6a6b7dc18b3b0b064239cfc2d03a3b74e4f565a9b875dadc9cedbc73285'
Expand-Archive -LiteralPath $archive -DestinationPath $expanded
$helpers = @(Get-ChildItem -LiteralPath $expanded -Recurse -File -Filter 'llama-completion.exe')
if ($helpers.Count -ne 1) { throw 'Missing or ambiguous pinned completion helper' }
New-Item -ItemType Directory -Path $runtime | Out-Null
Get-ChildItem -LiteralPath $helpers[0].DirectoryName -File | Where-Object {
    $_.Name -in @('llama-completion.exe','llama-server.exe') -or $_.Name -like 'ggml*.dll' -or
    $_.Name -in @('llama.dll','llama-common.dll','llama-completion-impl.dll','llama-server-impl.dll','mtmd.dll','libomp.dll','LICENSE-LLVM-OpenMP')
} | Copy-Item -Destination $runtime
foreach ($required in @('llama-completion.exe','llama-completion-impl.dll','llama-server.exe','llama-server-impl.dll','mtmd.dll','llama-common.dll','llama.dll','ggml.dll','ggml-base.dll','ggml-cpu-x64.dll','libomp.dll')) {
    if (!(Test-Path -LiteralPath (Join-Path $runtime $required))) { throw 'Required pinned CPU payload missing' }
}
$helper = Join-Path $runtime 'llama-completion.exe'
Require-PinnedFile $helper 'a5bb7b0429a4f3013ff13d4686158255d89ab36447787ebc17f6055fd30b34cf'
$revision = 'def3e2dd70df35ecbf6403ea347de4c5977220c1'
Invoke-WebRequest "https://huggingface.co/ggml-org/tiny-llamas/resolve/$revision/stories15M-q8_0.gguf?download=true" -OutFile $model
Require-PinnedFile $model '2eda49203f2f044f3dddf29a7dd7cc861ef5a0340f518a19613d73ba6d9c06b6'
if ((Get-Item -LiteralPath $model).Length -ne 26671328) { throw 'Pinned model size mismatch' }

foreach ($item in (Get-ChildItem -LiteralPath $runtime -File | Sort-Object Name)) {
    if ($item.Name -match '^[A-Za-z0-9._-]{1,100}\.(exe|dll)$') {
        Write-Output ("PROBE_FILE name={0} bytes={1} sha256={2}" -f $item.Name, $item.Length, (Get-FileHash -LiteralPath $item.FullName -Algorithm SHA256).Hash.ToLowerInvariant())
    }
}
Write-Output ("PROBE_HOST os={0} processors={1} threads=2 context=4096 gpu_layers=0 archive_sha256=1a88a6a6b7dc18b3b0b064239cfc2d03a3b74e4f565a9b875dadc9cedbc73285 model_sha256=2eda49203f2f044f3dddf29a7dd7cc861ef5a0340f518a19613d73ba6d9c06b6" -f [Environment]::OSVersion.Version, [Environment]::ProcessorCount)
try {
    foreach ($cpu in @(Get-CimInstance Win32_Processor -ErrorAction Stop)) {
        $name = [string]$cpu.Name
        if ($name -match '^[A-Za-z0-9 .()@_+-]{1,120}$') {
            Write-Output ("PROBE_CPU name={0} logical={1}" -f $name, [int]$cpu.NumberOfLogicalProcessors)
        }
    }
} catch { Write-Output 'PROBE_CPU unavailable' }

# Exact synthetic TinyLlama prompt composed by LocalPromptTemplates at
# 6914a333 then SamplingMetadata.stripFrom (leading newline removed).
$prompt = "<|system|>" + [char]10 + "You are a helpful assistant. Give complete answers when appropriate." + [char]10 + "</s>" + [char]10 + "<|user|>" + [char]10 + "Once upon a time" + [char]10 + "</s>" + [char]10 + "<|assistant|>" + [char]10
$arguments = @('-m',$model,'-p',$prompt,'-n','8','--temp','0.0','--top-p','0.9','--top-k','40','--repeat-penalty','1.1','--no-conversation','--simple-io','--color','off','--verbosity','0','-c','4096','-t','2','-ngl','0','--no-display-prompt')
# No shell, same synthetic args and temp cwd for each independent process.
# Eight trials on each OS regardless of earlier result. Never retry only failed
# trials or turn an earlier failure into a pass.
$started = [DateTime]::UtcNow
$results = @()
$abortRemaining = $false
for ($i = 1; $i -le 8; $i++) {
    if ($abortRemaining) {
        $row = [ordered]@{trial=$i;status='not-started-safety-stop';exit=$null;elapsed_ms=0;stdout_chars=$null;stderr_chars=$null;visible_chars=$null}
        $results += [pscustomobject]$row
        Write-Output ('PROBE_TRIAL ' + ($row | ConvertTo-Json -Compress))
        continue
    }
    $psi = [Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $helper
    $psi.WorkingDirectory = [IO.Path]::GetTempPath()
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    foreach ($argument in $arguments) { $psi.ArgumentList.Add($argument) }
    $process = [Diagnostics.Process]::new()
    $process.StartInfo = $psi
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $launched = $false
    $status = 'start-error'
    $code = $null
    $stdoutLength = $null
    $stderrLength = $null
    $visibleLength = $null
    try {
        if (!$process.Start()) { throw 'Native process did not start' }
        $launched = $true
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (!$process.WaitForExit(30000)) {
            $process.Kill($true)
            if (!$process.WaitForExit(5000)) { throw 'Probe process did not exit after timeout' }
            $status = 'timeout'
        } else {
            $code = $process.ExitCode
            if (!$stdout.Wait(5000) -or !$stderr.Wait(5000)) { throw 'Probe output did not close' }
            $stdoutLength = $stdout.Result.Length
            $stderrLength = $stderr.Result.Length
            $visibleLength = [regex]::Replace($stdout.Result, '(?:[ \t]*\[end of text\]\s*)+$', '').Trim().Length
            if ($code -eq 0 -and $visibleLength -gt 0) { $status = 'ok' }
            elseif ($code -eq -1073740940) { $status = 'heap-corruption' }
            elseif ($code -eq 0) { $status = 'empty-output' }
            else { $status = 'native-exit' }
        }
    } catch {
        # Only the probe process we created is ever terminated. No host paths,
        # raw native output or exception message are logged.
        if ($status -ne 'timeout') { $status = 'probe-error' }
        if ($launched) {
            try {
                if (!$process.HasExited) { $process.Kill($true); [void]$process.WaitForExit(5000) }
                if (!$process.HasExited) { $abortRemaining = $true }
            } catch { $abortRemaining = $true }
        }
    } finally {
        $watch.Stop()
        $process.Dispose()
    }
    $row = [ordered]@{trial=$i; status=$status; exit=$code; elapsed_ms=$watch.ElapsedMilliseconds; stdout_chars=$stdoutLength; stderr_chars=$stderrLength; visible_chars=$visibleLength}
    $results += [pscustomobject]$row
    Write-Output ('PROBE_TRIAL ' + ($row | ConvertTo-Json -Compress))
}

# Event data restricted to this exact synthetic binary and bounded time range.
# No user/host, rendered event, unrelated path or crash dump collection.
try {
    $events = @(Get-WinEvent -FilterHashtable @{
        LogName='Application'; ProviderName='Application Error'; Id=1000
        StartTime=$started.ToLocalTime()
    } -MaxEvents 20 -ErrorAction Stop)
    $found = $false
    foreach ($event in $events) {
        $fields = @{}
        foreach ($datum in ([xml]$event.ToXml()).Event.EventData.Data) {
            if ($datum.Name -in @('AppPath','ModuleName','ExceptionCode')) {
                $fields[[string]$datum.Name] = [string]$datum.'#text'
            }
        }
        if ($fields.AppPath -ne $helper) { continue }
        $module = $fields.ModuleName
        $exception = $fields.ExceptionCode
        if ($module -notmatch '^[A-Za-z0-9._-]{1,80}$') { $module = 'unavailable' }
        if ($exception -notmatch '^(?:0x)?[0-9a-fA-F]{8}$') { $exception = 'unavailable' }
        Write-Output ("PROBE_FAULT utc={0} module={1} exception={2}" -f $event.TimeCreated.ToUniversalTime().ToString('o'), $module, $exception)
        $found = $true
    }
    if (!$found) { Write-Output 'PROBE_FAULT unavailable' }
} catch { Write-Output 'PROBE_FAULT unavailable' }

$passed = @($results | Where-Object status -eq 'ok').Count
$heap = @($results | Where-Object status -eq 'heap-corruption').Count
Write-Output ("PROBE_SUMMARY trials={0} passed={1} heap_corruption={2} other_failures={3}" -f $results.Count,$passed,$heap,($results.Count-$passed-$heap))
if ($results.Count -ne 8 -or $passed -ne 8) { throw 'Native crash probe recorded failure(s); see all eight results above' }
