#requires -Version 5.1
#requires -RunAsAdministrator
# Only for a fresh, disposable hosted VM. The three unsigned release files
# stay unchanged. Only a temporary copy of the catalog is ever test-signed.
[CmdletBinding()]
param()
Set-StrictMode -Version 3
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or
    $env:RUNNER_OS -ne 'Windows' -or $env:GITHUB_EVENT_NAME -notin 'push','workflow_dispatch') {
    throw 'Run only on a disposable GitHub-hosted Windows test VM.'
}
$tag = 'OpenRPLab-' + [Guid]::NewGuid().ToString('N').Substring(0,10)
$model = 'OpenRP Receipt 203'
$package = Join-Path $env:RUNNER_TEMP $tag
$signTool = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin\10.*\x64\signtool.exe" |
    Sort-Object FullName -Descending | Select-Object -First 1
if (!$signTool) { throw 'Windows SDK SignTool missing.' }
Start-Service Spooler
$null = New-Item -ItemType Directory -Path $package
foreach ($file in 'OpenRP.inf','OpenRP.gpd','OpenRP.cat') {
    Copy-Item -LiteralPath "$PWD\unsigned\$file" -Destination $package
}
$cat = Join-Path $package 'OpenRP.cat'
function Assert-PackageRejected($Expected) {
    try {
        .\driver\Install-Minidriver.ps1 -Package $package
    } catch {
        if ($_.Exception.Message -notlike $Expected) { throw }
        Write-Host "Rejected as expected. $($_.Exception.Message)"
        return
    }
    throw "Failed to reject the invalid package."
}

$cert = $null
$stores = 'Root','TrustedPublisher'
try {
    Assert-PackageRejected '*trusted signed catalog*'
    $cert = New-SelfSignedCertificate -Type CodeSigningCert -CertStoreLocation 'Cert:\CurrentUser\My' -KeyExportPolicy NonExportable -HashAlgorithm SHA256 -Subject "CN=$tag" -NotAfter (Get-Date).AddHours(1)
    $id = $cert.Thumbprint
    & $signTool.FullName sign /fd SHA256 /sha1 $id $cat
    if ($LASTEXITCODE) { throw 'Test signing failed.' }
    # Export only the public certificate. Delete the signing key now.
    $public = Join-Path $env:RUNNER_TEMP "$tag.cer"
    $null = Export-Certificate -Cert $cert -FilePath $public
    Remove-Item -LiteralPath "Cert:\CurrentUser\My\$id" -DeleteKey -Force
    foreach ($store in $stores) {
        $null = Import-Certificate -FilePath $public -CertStoreLocation "Cert:\LocalMachine\$store"
    }
    foreach ($file in 'OpenRP.inf','OpenRP.gpd') {
        & $signTool.FullName verify /pa /c $cat (Join-Path $package $file)
        if ($LASTEXITCODE) { throw "Catalog verification failed for $file." }
    }
    # Prove the preflight rejects even a one-byte edit next to a valid CAT.
    $gpd = Join-Path $package 'OpenRP.gpd'
    [IO.File]::AppendAllText($gpd, ' ')
    Assert-PackageRejected '*OpenRP.gpd differs*'
    Copy-Item -LiteralPath "$PWD\unsigned\OpenRP.gpd" -Destination $gpd -Force
    .\driver\Install-Minidriver.ps1 -Package $package
    .\driver\Install-Minidriver.ps1 -Package $package -Apply
    Assert-PackageRejected '*already installed*'
} finally {
    if ($cert) {
        foreach ($store in $stores) {
            $path = "Cert:\LocalMachine\$store\$($cert.Thumbprint)"
            if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
        }
        $key = "Cert:\CurrentUser\My\$($cert.Thumbprint)"
        if (Test-Path -LiteralPath $key) { Remove-Item -LiteralPath $key -DeleteKey -Force }
    }
    Remove-Item -LiteralPath $package -Recurse -Force
}
$queues = @()
try {
    foreach ($name in "$tag-A","$tag-B") {
        Add-Printer -Name $name -DriverName $model -PortName 'FILE:' -Comment $tag
        $queues += $name
    }
    # Keep each diagnostic independent so a rendering failure doesn't hide
    # a Windows UI failure or prevent an inspection of the other print API.
    $output = Join-Path $PWD 'captures'
    $null = New-Item -Path $output -ItemType Directory
    $failed = @()
    try {
        .\driver\Test-Preferences.ps1 -QueueA $queues[0] -QueueB $queues[1] -OutputDirectory "$output\gdi" -Exe "$PWD\rongta.exe" -TestUserDefaults
    } catch {
        $failed += 'GDI preferences'
        Write-Warning "$($_.Exception) $($_.ScriptStackTrace)"
    }
    try {
        .\driver\Test-Dialog.ps1 -Queue $queues[0] -OutputDirectory $output
    } catch {
        $failed += 'Printing Preferences UI'
        Write-Warning "$($_.Exception) $($_.ScriptStackTrace)"
    }
    try {
        .\driver\Capture-Probe.ps1 -Queue $queues[1] -OutputFile "$output\probe.prn"
        .\rongta.exe inspect -file "$output\probe.prn" -out "$output\probe"
        if ($LASTEXITCODE) { throw 'Capture-Probe output was invalid.' }
    } catch {
        $failed += 'PrintDocument'
        Write-Warning "$($_.Exception) $($_.ScriptStackTrace)"
    }
    if ($failed.Count) { throw "Failed checks [$($failed -join ', ')]." }
} finally {
    foreach ($name in $queues) {
        $q = Get-Printer -Name $name
        if ($q.Comment -ne $tag -or $q.PortName -ne 'FILE:' -or $q.DriverName -ne $model) {
            throw "Unexpected queue $name."
        }
        Remove-Printer -Name $name -Confirm:$false
    }
}
