#requires -Version 5.1
<#
.SYNOPSIS
    Verify and stage an already signed OpenRP package. No changes without -Apply.
    Uses the machine's existing trust policy. Never creates or trusts a certificate.
#>
[CmdletBinding(SupportsShouldProcess=$true)]
param(
    [Parameter(Mandatory)][string] $Package,
    [switch] $Apply
)
Set-StrictMode -Version 3
$ErrorActionPreference = 'Stop'
if ($env:OS -ne 'Windows_NT' -or -not [Environment]::Is64BitProcess -or $env:PROCESSOR_ARCHITECTURE -ne 'AMD64') {
    throw 'Use Windows PowerShell x64 on an x64 Windows installation.'
}
$model = 'OpenRP Receipt 203'
$directory = Get-Item -LiteralPath $Package
if (!$directory.PSIsContainer -or $directory.PSProvider.Name -ne 'FileSystem') { throw 'Provide a local package directory.' }
$files = @(Get-ChildItem -LiteralPath $directory.FullName -Force)
if ($files.Count -ne 3 -or ($files | Where-Object { $_.PSIsContainer -or $_.Name -notin 'OpenRP.inf','OpenRP.gpd','OpenRP.cat' -or $_.Attributes -band [IO.FileAttributes]::ReparsePoint })) {
    throw 'Stage only OpenRP.inf, OpenRP.gpd and OpenRP.cat.'
}
$inf = Join-Path $directory.FullName 'OpenRP.inf'
$cat = Join-Path $directory.FullName 'OpenRP.cat'
foreach ($name in 'OpenRP.inf','OpenRP.gpd') {
    $source = Join-Path $PSScriptRoot "package\$name"
    $target = Join-Path $directory.FullName $name
    $canonical = ([IO.File]::ReadAllText($source)).Replace("`r`n","`n").Replace("`n","`r`n")
    $bytes = [Text.Encoding]::ASCII.GetBytes($canonical)
    if ([Convert]::ToBase64String($bytes) -cne [Convert]::ToBase64String([IO.File]::ReadAllBytes($target))) {
        throw "The staged $name differs from this OpenRP release."
    }
}
$signature = Get-AuthenticodeSignature -LiteralPath $cat
if ($signature.Status -ne 'Valid') { throw "A trusted signed catalog is required. Catalog status $($signature.Status)." }
Write-Host "Catalog signer $($signature.SignerCertificate.Subject)"
if ((Get-PrinterDriver -ErrorAction Stop | Where-Object { $_.Name -eq $model })) {
    throw "Driver '$model' is already installed. This tool does not replace installed drivers."
}
Write-Host "Stage $inf and register '$model' for local queues. Windows will validate package membership."
if (!$Apply -or !$PSCmdlet.ShouldProcess($model,'Stage package and register print driver')) { return }
$principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
if (!$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Apply requires elevation.' }
& "$env:SystemRoot\System32\pnputil.exe" /add-driver $inf
if ($LASTEXITCODE) { throw "Driver Store staging failed ($LASTEXITCODE)." }
$sha = (Get-FileHash -LiteralPath $inf).Hash
$matchesInStore = @(Get-WindowsDriver -Online | Where-Object {
    $_.ProviderName -eq 'OpenRP Contributors' -and $_.ClassName -eq 'Printer' -and
    [IO.Path]::GetFileName($_.OriginalFileName) -eq 'OpenRP.inf' -and
    (Get-FileHash -LiteralPath $_.OriginalFileName).Hash -eq $sha
})
if ($matchesInStore.Count -ne 1) { throw 'Expected a unique matching OpenRP package in the Windows Driver Store.' }
$stored = $matchesInStore[0]
Write-Host "Staged as $($stored.Driver) at $($stored.OriginalFileName)"
Add-PrinterDriver -Name $model -InfPath $stored.OriginalFileName -ErrorAction Stop
$driver = Get-PrinterDriver -Name $model -ErrorAction Stop
$driver | Format-List Name,PrinterEnvironment,MajorVersion,InfPath,DataFile,ConfigFile,IsPackageAware
if ($driver.MajorVersion -ne 3 -or [IO.Path]::GetFileName($driver.DataFile) -ne 'OpenRP.gpd' -or
    !$driver.IsPackageAware -or [IO.Path]::GetFileName($driver.ConfigFile) -ne 'UNIDRVUI.DLL' -or
    (Get-FileHash -LiteralPath $driver.DataFile).Hash -ne (Get-FileHash -LiteralPath (Join-Path $directory.FullName 'OpenRP.gpd')).Hash) {
    throw 'Check the registered print driver. Expected the OpenRP GPD with the Windows v3 Unidrv renderer.'
}
