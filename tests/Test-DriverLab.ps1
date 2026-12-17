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
$cert = $null
$stores = 'Root','TrustedPublisher'
try {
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
    .\driver\Install-Minidriver.ps1 -Package $package -Apply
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
    try {
        .\driver\Test-Preferences.ps1 -QueueA $queues[0] -QueueB $queues[1] -OutputDirectory "$PWD\captures" -Exe "$PWD\rongta.exe"
    } finally {
        .\driver\Test-Dialog.ps1 -Queue $queues[0] -OutputDirectory "$PWD\captures"
    }
} finally {
    foreach ($name in $queues) {
        $q = Get-Printer -Name $name
        if ($q.Comment -ne $tag -or $q.PortName -ne 'FILE:' -or $q.DriverName -ne $model) {
            throw "Unexpected queue $name."
        }
        Remove-Printer -Name $name -Confirm:$false
    }
}
