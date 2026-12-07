# SPDX-License-Identifier: GPL-3.0-or-later
[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)] [string] $Upstream,
  [Parameter(Mandatory = $true)] [string] $ZigBuild
)
$ErrorActionPreference = 'Stop'
$probe = Join-Path $PSScriptRoot 'windows-capabilities.el'
function Get-Capabilities([string] $Installation) {
  $exe = (Resolve-Path -LiteralPath (Join-Path $Installation 'bin/emacs.exe')).Path
  $snapshot = @(& $exe -Q --batch -l $probe)
  if ($LASTEXITCODE -ne 0 -or !$snapshot) {
    throw "Emacs capability probe failed: $exe ($LASTEXITCODE)"
  }
  $snapshot
}
$reference = Get-Capabilities $Upstream
$candidate = Get-Capabilities $ZigBuild
$diff = Compare-Object -ReferenceObject $reference -DifferenceObject $candidate -CaseSensitive
if ($diff) {
  $diff | Format-Table -AutoSize
  throw 'Windows capabilities differ (<= upstream, => Zig)'
}
Write-Output 'Windows feature and capability snapshots match.'
