#requires -Version 5.1
<#
.SYNOPSIS
    Run WDK syntax and feature checks in an isolated scratch directory.
    Installs nothing and never contacts a printer.
#>
[CmdletBinding()]
param(
    [string] $GpdCheck = 'gpdcheck.exe',
    [string] $InfVerif = 'infverif.exe',
    [string] $SourceDirectory = (Join-Path $PSScriptRoot 'package')
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
$gpdTool = (Get-Command $GpdCheck -CommandType Application -ErrorAction Stop).Source
$infTool = (Get-Command $InfVerif -CommandType Application -ErrorAction Stop).Source
$scratch = Join-Path ([System.IO.Path]::GetTempPath()) ('openrp-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -Path $scratch -ItemType Directory -ErrorAction Stop
try {
    foreach ($file in 'OpenRP.gpd', 'OpenRP.inf') {
        Copy-Item -LiteralPath (Join-Path $SourceDirectory $file) -Destination $scratch
    }
    Push-Location -LiteralPath $scratch
    try {
        # GPDCheck may exit 0 for a broken description. Check feature discovery too.
        $gpd = Join-Path $scratch 'OpenRP.gpd'
        $features = @('InputBin','Resolution','PaperSize','Halftone','TailFeed','Cutter')
        $result = @(& $gpdTool -n -x -j -da -v4 $gpd)
        $code = $LASTEXITCODE
        $result
        Get-Content -LiteralPath (Join-Path $scratch 'gpdparse.log')
        if ($code -ne 0) { throw "GPDCheck failed ($code)." }
        foreach ($feature in $features) {
            if (-not ($result -match "^Feature: $feature \(dwFlags=0\)")) {
                throw "Missing, flagged or hidden feature '$feature'. Check GPDCheck diagnostics above."
            }
        }
        & $infTool /h /v (Join-Path $scratch 'OpenRP.inf')
        if ($LASTEXITCODE -ne 0) { throw "InfVerif failed ($LASTEXITCODE)." }
    }
    finally { Pop-Location }
}
finally { Remove-Item -LiteralPath $scratch -Recurse -Force }
