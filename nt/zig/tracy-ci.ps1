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
Write-Host 'Verified actual Tracy capture: Lisp zones, excluded marker APIs and heartbeat stall'
