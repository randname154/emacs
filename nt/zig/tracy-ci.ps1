# SPDX-License-Identifier: GPL-3.0-or-later
param(
    [Parameter(Mandatory)][string]$Editor,
    [Parameter(Mandatory)][string]$Tools,
    [Parameter(Mandatory)][string]$Output
)
$ErrorActionPreference = 'Stop'
$testFile = Join-Path $PSScriptRoot 'tracy-smoke.el'
Remove-Item Env:EMACS_TRACY -ErrorAction SilentlyContinue
& $Editor -Q --batch -l $testFile -f tracy-test-run
if ($LASTEXITCODE -ne 0) { throw 'Tracy enabled without opt-in, or editor failed' }

$env:EMACS_TRACY = '1'
$env:TRACY_NO_DBGHELP_INIT_LOAD = '1'
$env:EMACS_TRACY_OPENP_DETAIL = 'tracy-openp-detail-fixture'
$start = [Diagnostics.ProcessStartInfo]::new($Editor)
$start.UseShellExecute = $false
foreach ($argument in @('-Q', '--batch', '-l', $testFile, '-f', 'tracy-test-run')) {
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
if ($zones.Contains('Lisp: anonymous')) { throw 'Anonymous Lisp calls generated generic noise' }
foreach ($name in @('Load: resolve file', 'Load: read/eval', 'Require: check feature', 'Require: load feature')) {
    if (!$zones.Contains($name)) { throw "Missing C phase zone: $name" }
}
$messages = (& $csvexport -m $Output) -join "`n"
if ($LASTEXITCODE -ne 0 -or !$messages.Contains('Emacs main thread exceeded 16.67 ms outside select')) {
    throw 'Heartbeats did not report an over-budget main-thread command'
}
if (!$messages.Contains('Emacs frame recovered after missed deadline')) {
    throw 'The heartbeat did not close a missed frame on recovery'
}
$sampleStatus = @($messages -split "`n" | Where-Object {
    $_.Contains('Emacs CPU stack sampling: Windows ETW ')
})
if ($sampleStatus.Count -ne 1) { throw 'Missing Windows sampling capability message' }
Write-Host $sampleStatus[0]
$symbolStatus = @($messages -split "`n" | Where-Object { $_.Contains('Tracy symbols:') })
$symbolStatus | ForEach-Object { Write-Host $_ }
if (!$messages.Contains('Tracy symbols: DbgHelp ready; Emacs PDB resolved; query resolved')) {
    throw 'The connected client did not resolve a real callstack query with the staged PDB'
}
$fileZones = @(& $csvexport -u -f 'Load Lisp file' $Output)
if ($LASTEXITCODE -ne 0) { throw 'Failed to export Lisp load zones' }
foreach ($file in @('tracy-ci-load-source.el', 'tracy-ci-require-feature.elc')) {
    $escaped = [regex]::Escape($file)
    $count = @($fileZones | Where-Object { $_ -match ",[A-Za-z]:[/\\].*tracy-load-test-.*[/\\]$escaped$" }).Count
    if ($count -ne 1) { throw "Expected one live file zone with the resolved path: $file" }
}
$loadRequests = @(& $csvexport -u -f 'Load request' $Output)
if ($LASTEXITCODE -ne 0 -or !($loadRequests -match ',tracy-ci-missing-file$')) {
    throw 'A missing file did not retain the original load argument'
}
$requireRequests = @(& $csvexport -u -f 'Require feature' $Output)
if ($LASTEXITCODE -ne 0 -or @($requireRequests -match ',tracy-ci-require-feature$').Count -ne 2 -or
    @($requireRequests -match ',tracy-ci-require-feature file: tracy-ci-unused-argument$').Count -ne 1) {
    throw "Missing require arguments for the first, cached or explicit-filename calls"
}
$probeSummaries = @(& $csvexport -u -f 'openp probes' $Output)
if ($LASTEXITCODE -ne 0 -or @($probeSummaries -match ',attr=1/4/0 open=1/0/0 eln-open=0/0/0 dir=0 fstat=1 handler=0 predicate=0 eln-source=0$').Count -lt 2) {
    throw 'Did not see correct openp counts for the two suffix fixtures'
}
$probeDetails = @($messages -split "`n" | Where-Object { $_.Contains('openp detail: ') })
if (@($probeDetails -match 'openp detail: attr miss .*tracy-openp-detail-fixture\.miss[1-4],').Count -ne 4 -or
    @($probeDetails -match 'openp detail: open ok .*tracy-openp-detail-fixture\.el,').Count -ne 1 -or
    ($probeDetails -match 'tracy-openp-summary-fixture|openp detail: open .*\.miss[1-4],')) {
    throw 'openp detail did not distinguish four quick misses from the single open'
}
Write-Host 'Verified openp: four attribute misses, one open and fstat, path filtering'
$frames = @(& $csvexport -F $Output)
if ($LASTEXITCODE -ne 0) { throw 'Failed to export Tracy frame statistics' }
$sets = @($frames | ConvertFrom-Csv)
# The pinned Tracy 0.15 exporter labels the unnamed continuous base set Frame.
$main = @($sets | Where-Object { $_.frame_set -ceq 'Frame' -and $_.continuous -eq '1' })
if ($sets.Count -ne 1 -or $main.Count -ne 1 -or [long]$main[0].max_ns -lt 100000000) {
    throw "Expected a single primary frame set with a long frame: $($frames -join '; ')"
}
$sections = (& $csvexport -F -S $Output) -join "`n"
if ($LASTEXITCODE -ne 0 -or !$sections.Contains('Lisp range: ci-manual')) {
    throw 'Manual ranges did not appear as Tracy Sections'
}
Write-Host "Primary frame max $($main[0].max_ns) ns"
Write-Host 'Verified live Tracy: resolved file paths, manual sections and a single primary frame track'

# Run a regular GUI startup: -Q and --batch bypass the real early-init path.
$fixtureHome = Join-Path (Split-Path -Parent $Output) 'Tracy startup fixture'
$initDir = Join-Path $fixtureHome '.emacs.d'
$null = New-Item -Path $initDir -ItemType Directory -Force
@'
(defun tracy-ci-early-init-body ()
  (setq inhibit-startup-screen t))
(tracy-ci-early-init-body)
'@ | Set-Content -LiteralPath (Join-Path $initDir 'early-init.el') -Encoding utf8
$startupTrace = Join-Path $fixtureHome 'startup.tracy'
$start = [Diagnostics.ProcessStartInfo]::new($Editor)
$start.UseShellExecute = $false
$start.Environment['HOME'] = $fixtureHome
$start.Environment['APPDATA'] = $fixtureHome
foreach ($argument in @('--no-site-file', '--no-site-lisp', '--no-splash',
                        '--eval', '(kill-emacs 0)')) {
    $start.ArgumentList.Add($argument)
}
$editorProcess = [Diagnostics.Process]::Start($start)
try {
    # Give the process time to reach its pre-Lisp connection wait.
    Start-Sleep -Milliseconds 750
    $report = (& (Join-Path $Tools 'tracy-capture.exe') -a 127.0.0.1 -o $startupTrace -f -s 15) -join "`n"
    Write-Host $report
    if ($LASTEXITCODE -ne 0 -or $report.Contains('Instrumentation failure:') -or
        !(Test-Path -LiteralPath $startupTrace)) {
        throw 'Unable to record regular Emacs startup'
    }
    if (!$editorProcess.WaitForExit(15000) -or $editorProcess.ExitCode -ne 0) {
        throw 'GUI startup fixture failed'
    }
} finally {
    if (!$editorProcess.HasExited) { $editorProcess.Kill() }
    $editorProcess.Dispose()
}
$startupFiles = (& $csvexport -u -f 'Load Lisp file' $startupTrace) -join "`n"
if ($LASTEXITCODE -ne 0 -or $startupFiles -notmatch '(?m),[A-Za-z]:[/\\].*Tracy startup fixture[/\\]\.emacs\.d[/\\]early-init\.el$') {
    throw 'The startup trace has no resolved early-init.el path'
}
$startupZones = (& $csvexport $startupTrace) -join "`n"
if ($LASTEXITCODE -ne 0 -or !$startupZones.Contains('tracy-ci-early-init-body')) {
    throw 'The startup trace missed the body of early-init.el'
}
Write-Host 'Verified real startup: captured early-init.el path and Lisp body'
