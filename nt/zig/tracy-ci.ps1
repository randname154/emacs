# SPDX-License-Identifier: GPL-3.0-or-later
param(
    [Parameter(Mandatory)][string]$Editor,
    [Parameter(Mandatory)][string]$Tools,
    [Parameter(Mandatory)][string]$Output
)
$ErrorActionPreference = 'Stop'
$testFile = Join-Path $PSScriptRoot 'tracy-smoke.el'
Remove-Item Env:EMACS_TRACY -ErrorAction SilentlyContinue
& $Editor -Q --batch -l $testFile
if ($LASTEXITCODE -ne 0) { throw 'Tracy enabled without opt-in, or editor failed' }

$env:EMACS_TRACY = '1'
$start = [Diagnostics.ProcessStartInfo]::new($Editor)
$start.UseShellExecute = $false
foreach ($argument in @('-Q', '--batch', '-l', $testFile)) {
    $start.ArgumentList.Add($argument)
}
$editorProcess = [Diagnostics.Process]::Start($start)
try {
    $report = (& (Join-Path $Tools 'tracy-capture.exe') -a 127.0.0.1 -o $Output -f -s 25) -join "`n"
    Write-Host $report
    if ($LASTEXITCODE -ne 0 -or $report.Contains('Instrumentation failure:') -or
        !(Test-Path -LiteralPath $Output)) {
        throw 'The official Tracy client could not record a live capture'
    }
    if (!$editorProcess.WaitForExit(15000) -or $editorProcess.ExitCode -ne 0) {
        throw 'Editor live Tracy smoke test failed'
    }
} finally {
    if (!$editorProcess.HasExited) { $editorProcess.Kill() }
    $editorProcess.Dispose()
}

$csvexport = Join-Path $Tools 'tracy-csvexport.exe'
$zones = (& $csvexport $Output) -join "`n"
if ($LASTEXITCODE -ne 0) { throw 'Failed to export Tracy zone statistics' }
foreach ($name in @('tracy-test-return', 'tracy-test-root', 'tracy-test-throw', 'tracy-test-error', 'Execute command')) {
    if (!$zones.Contains($name)) { throw "Missing live Tracy zone: $name" }
}
if ($zones -match 'tracy-zone-(begin|end)') { throw 'Marker APIs must not trace themselves' }
$messages = (& $csvexport -m $Output) -join "`n"
if ($LASTEXITCODE -ne 0 -or !$messages.Contains('Emacs main thread exceeded 16.67 ms outside select')) {
    throw 'Heartbeats did not report an over-budget main-thread command'
}
if (!$messages.Contains('Emacs main thread exceeded 16.67 ms (completed)')) {
    throw 'Missing exact main-thread over-budget completion marker'
}
$sampleStatus = @($messages -split "`n" | Where-Object {
    $_.Contains('Emacs CPU stack sampling: Windows ETW ')
})
if ($sampleStatus.Count -ne 1) { throw 'Missing Windows sampling capability message' }
Write-Host $sampleStatus[0]
$fileZones = @(& $csvexport -u -f 'Load Lisp file' $Output)
if ($LASTEXITCODE -ne 0) { throw 'Failed to export Lisp load zones' }
foreach ($file in @('tracy-ci-load-source.el', 'tracy-ci-require-feature.elc')) {
    $escaped = [regex]::Escape($file)
    $count = @($fileZones | Where-Object { $_ -match ",[A-Za-z]:[/\\].*tracy-load-test-.*[/\\]$escaped$" }).Count
    if ($count -ne 1) { throw "Expected one live file zone with the resolved path: $file" }
}
$frames = @(& $csvexport -F $Output)
if ($LASTEXITCODE -ne 0) { throw 'Failed to export Tracy frame statistics' }
$sets = @($frames | ConvertFrom-Csv)
# Tracy 0.15's CSV exporter may show the unnamed base set as ???.
$main = @($sets | Where-Object { $_.frame_set -in @('???', 'Frames', '') })
$reference = @($sets | Where-Object { $_.frame_set -eq 'Emacs 60 Hz reference' })
if ($main.Count -ne 1 -or $reference.Count -ne 1 -or
    [long]$main[0].max_ns -lt 100000000 -or
    [long]$main[0].max_ns -le [long]$reference[0].max_ns) {
    throw "The primary frame chart did not expose the deliberate main-thread stall: $($frames -join '; ')"
}
Write-Host "Primary frame max $($main[0].max_ns) ns; 60 Hz reference max $($reference[0].max_ns) ns"
Write-Host 'Verified live Tracy: Lisp calls, resolved file paths, marker exclusion and missed primary frame deadlines'
