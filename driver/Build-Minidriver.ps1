#requires -Version 5.1
<#
.SYNOPSIS
    Validate and build the unsigned OpenRP x64 package on Windows.
.DESCRIPTION
    Requires GPDCheck, InfVerif and Inf2Cat on PATH or explicit tool paths.
    With -FetchTools, download and verify the pinned Microsoft NuGet package
    instead. No installation, printer access or certificate changes.
    Destination must be a new folder. Existing files are never replaced.
.EXAMPLE
    .\driver\Build-Minidriver.ps1 -Destination .\dist\OpenRP-x64 -FetchTools
#>
[CmdletBinding(DefaultParameterSetName = 'Local')]
param(
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string] $Destination,
    [Parameter(ParameterSetName = 'Fetch', Mandatory)][switch] $FetchTools,
    [Parameter(ParameterSetName = 'Local')][string] $GpdCheck = 'gpdcheck.exe',
    [Parameter(ParameterSetName = 'Local')][string] $InfVerif = 'infverif.exe',
    [Parameter(ParameterSetName = 'Local')][string] $Inf2Cat = 'inf2cat.exe'
)
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

function Get-OpenRPBuildTools([string] $Directory) {
    $version = '10.0.26100.6584'
    $uri = "https://api.nuget.org/v3-flatcontainer/microsoft.windows.wdk.x64/$version/microsoft.windows.wdk.x64.$version.nupkg"
    $sha256 = 'c393d03dfb640b5c92f546b32f6770ef68cd3aaf691956e7d66d8e2c28a1b55e'
    $archive = Join-Path $Directory 'wdk.nupkg'
    Write-Host "Downloading Microsoft.Windows.WDK.x64 $version from NuGet."
    Add-Type -AssemblyName System.Net.Http
    $client = [Net.Http.HttpClient]::new()
    $client.Timeout = [TimeSpan]::FromSeconds(75)
    try {
        for ($attempt = 1; ; $attempt++) {
            try {
                $data = $client.GetByteArrayAsync($uri).GetAwaiter().GetResult()
                [IO.File]::WriteAllBytes($archive, $data)
                $data = $null
                break
            }
            catch {
                if ($attempt -ge 3) { throw }
                Write-Warning "WDK download attempt $attempt failed. Retrying."
                Start-Sleep -Seconds (2 * $attempt)
            }
        }
    } finally { $client.Dispose() }
    if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne $sha256) {
        throw 'Unexpected WDK archive digest. No tools were extracted.'
    }

    # These paths (including the double slash) match the pinned package.
    # Only extract the tools used below and the managed Inf2Cat dependencies.
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $bin = 'c/bin/10.0.26100.0/x86'
    $tools = 'c/tools//10.0.26100.0/x64'
    $zip = [IO.Compression.ZipFile]::OpenRead($archive)
    try {
        foreach ($member in @(
            "$tools/gpdcheck.exe", "$tools/infverif.exe", "$bin/Inf2Cat.exe", "$bin/WindowsProtectedFiles.xml",
            "$bin/Microsoft.UniversalStore.HardwareWorkflow.Cabinets.dll",
            "$bin/Microsoft.UniversalStore.HardwareWorkflow.Catalogs.dll",
            "$bin/Microsoft.UniversalStore.HardwareWorkflow.InfReader.dll",
            "$bin/Microsoft.UniversalStore.HardwareWorkflow.SubmissionBuilder.dll"
        )) {
            $entry = $zip.GetEntry($member)
            if (!$entry) { throw "WDK is missing $member." }
            [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, (Join-Path $Directory $entry.Name))
        }
    } finally { $zip.Dispose() }
}

$target = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Destination)
if (Test-Path -LiteralPath $target) { throw "Destination already exists: $target" }
$parent = Split-Path -Parent $target
$null = [IO.Directory]::CreateDirectory($parent)
$work = Join-Path $parent ('openrp-build-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -Path $work -ItemType Directory
try {
    if ($FetchTools) {
        Get-OpenRPBuildTools $work
        $GpdCheck = Join-Path $work 'gpdcheck.exe'
        $InfVerif = Join-Path $work 'infverif.exe'
        $Inf2Cat = Join-Path $work 'Inf2Cat.exe'
    }
    $catalogTool = (Get-Command $Inf2Cat -CommandType Application).Source
    $stage = Join-Path $work 'package'
    $null = New-Item -Path $stage -ItemType Directory
    foreach ($file in 'OpenRP.inf','OpenRP.gpd') {
        # GitHub source archives can use LF even where .gitattributes requests
        # CRLF. Canonicalize before hashing the exact bytes for installation.
        $source = [IO.File]::ReadAllText((Join-Path $PSScriptRoot "package/$file"))
        if ($source -match '[^\x00-\x7f]') { throw "Expected ASCII source for $file." }
        $canonical = $source.Replace("`r`n","`n").Replace("`n","`r`n")
        [IO.File]::WriteAllText((Join-Path $stage $file), $canonical, [Text.Encoding]::ASCII)
    }
    & (Join-Path $PSScriptRoot 'Test-Minidriver.ps1') -GpdCheck $GpdCheck -InfVerif $InfVerif -SourceDirectory $stage
    # https://learn.microsoft.com/windows-hardware/drivers/devtest/inf2cat
    $platforms = '10_VB_X64,10_CO_X64,10_NI_X64,10_GE_X64,10_25H2_X64,Server2025_X64'
    & $catalogTool "/driver:$stage" "/os:$platforms" /verbose
    if ($LASTEXITCODE -ne 0) { throw "Inf2Cat failed ($LASTEXITCODE)." }
    $files = @(Get-ChildItem -LiteralPath $stage -Force)
    if ($files.Count -ne 3) { throw 'Expected exactly three files in the driver package.' }
    foreach ($file in 'OpenRP.inf','OpenRP.gpd','OpenRP.cat') {
        $item = Get-Item -LiteralPath (Join-Path $stage $file)
        if ($item.PSIsContainer -or !$item.Length) { throw "Invalid package file $file." }
    }
    [IO.Directory]::Move($stage, $target)
    Write-Host "Unsigned x64 package built at $target"
} finally {
    Remove-Item -LiteralPath $work -Recurse -Force
}
