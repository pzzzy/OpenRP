#requires -Version 5.1
#requires -RunAsAdministrator
[CmdletBinding()]
param()
Set-StrictMode -Version 3
$ErrorActionPreference = 'Stop'
if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:RUNNER_OS -ne 'Windows' -or
    $env:GITHUB_EVENT_NAME -notin 'push','workflow_dispatch') { throw 'Use a fresh Windows test kit workflow.' }
$root = Join-Path $env:ProgramFiles 'OpenRP Test'
$reg = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\OpenRP-Field'
$folder = Join-Path $env:RUNNER_TEMP ('Test kit ' + [guid]::NewGuid().ToString('N'))
$zip = (Get-ChildItem .\OpenRP-Test-x64-*.zip).FullName
Get-FileHash $zip | Format-List
Expand-Archive -LiteralPath $zip -DestinationPath $folder
$exe = Join-Path $folder 'OpenRP-Test.exe'
$id = (Get-AuthenticodeSignature -LiteralPath $exe).SignerCertificate.Thumbprint
$failure = "$folder\test-error.txt"
function Invoke-Launcher([string]$Arguments, [switch]$Reject) {
    Write-Host "Launcher $Arguments"
    if (Test-Path $failure) { Remove-Item -LiteralPath $failure }
    $p = Start-Process -FilePath $exe -ArgumentList "--lab $Arguments" -Wait -PassThru
    if (Test-Path $failure) { Get-Content -LiteralPath $failure | Write-Host }
    if (($p.ExitCode -ne 0) -ne $Reject.IsPresent) {
        Get-PrinterDriver | Where-Object Name -like 'OpenRP*' | Format-List *
        Get-PrinterPort | Where-Object Name -like 'OpenRP*' | Format-List Name,PortMonitor
        Get-WinEvent -LogName Microsoft-Windows-PrintService/Admin -MaxEvents 12 -ErrorAction SilentlyContinue |
            Select-Object Id,Message | Format-List
        throw "Unexpected launcher result $($p.ExitCode)."
    }
    $global:LASTEXITCODE = 0
}
function Assert-NoTrust {
    foreach ($store in 'LocalMachine\Root','LocalMachine\TrustedPublisher','CurrentUser\My') {
        if (Test-Path "Cert:\$store\$id") { throw "Test certificate remains in $store." }
    }
    Write-Host 'No remaining test trust or personal signing certificate.'
}
function Assert-Clean {
    Assert-NoTrust
    if ((Test-Path -LiteralPath $root) -or (Test-Path -LiteralPath $reg) -or
        (Get-PrinterDriver | Where-Object Name -eq 'OpenRP Receipt 203') -or
        (Get-Printer | Where-Object Name -like 'OpenRP Test *') -or
        (Get-PrinterPort | Where-Object Name -like 'OpenRP-*-TCP') -or
        (Get-WindowsDriver -Online | Where-Object ProviderName -eq 'OpenRP Contributors')) { throw 'Incomplete cleanup.' }
    Write-Host 'No test queues, ports, registration, staged package, entry or install directory.'
}
Start-Service Spooler
Assert-Clean
Invoke-Launcher 'Smoke'
Invoke-Launcher 'Install 127.0.0.1 127.0.0.2'
Assert-NoTrust
if ((Get-ItemProperty -LiteralPath $reg).UninstallString -notlike '*Control.ps1" -Action Apps') { throw 'Missing uninstall registration.' }
Invoke-Launcher 'Install - -' -Reject
try {
    Invoke-Launcher 'Report'
    Expand-Archive -LiteralPath "$folder\report.zip" -DestinationPath "$folder\support"
    $raw = [IO.File]::ReadAllText("$folder\support\OpenRP.json")
    if ($raw -match '127\.0\.0\.|[a-z]:\\\\|OpenRP-[0-9a-f]{32}|<psf:' -or
        $raw.Contains($env:USERNAME) -or $raw.Contains($env:COMPUTERNAME)) { throw 'Unexpected private diagnostic content.' }
    $report = $raw | ConvertFrom-Json
    if ($report.trust.root -or $report.trust.publisher -or $report.certificate -ne $id -or
        $report.events[1].details.queues.Count -ne 3 -or $report.installerSHA256 -ne (Get-FileHash $exe).Hash) { throw 'Invalid diagnostic report.' }
    Write-Host "Decoded paperless preview and verified redacted diagnostic archive. $raw"
    & "$PSScriptRoot\Test-KitReceipts.ps1"
} finally {
    Invoke-Launcher 'Remove - -'
    Assert-Clean
}
# A name collision during queue setup must roll back the driver and keep
# the foreign queue intact. A change after installation must stop removal.
if (!(Get-PrinterDriver -Name 'Generic / Text Only' -ErrorAction SilentlyContinue)) { Add-PrinterDriver -Name 'Generic / Text Only' }
Add-Printer -Name 'OpenRP Test Preview' -PortName 'FILE:' -DriverName 'Generic / Text Only' -Comment 'other'
Invoke-Launcher 'Install - -' -Reject
if ((Get-Printer -Name 'OpenRP Test Preview').Comment -ne 'other') { throw 'Touched foreign queue.' }
Remove-Printer -Name 'OpenRP Test Preview' -Confirm:$false
Assert-Clean
Invoke-Launcher 'Install - -'
$tag = (Get-Printer -Name 'OpenRP Test Preview').Comment
Set-Printer -Name 'OpenRP Test Preview' -Comment 'changed'
Invoke-Launcher 'Remove - -' -Reject
Assert-NoTrust
Set-Printer -Name 'OpenRP Test Preview' -Comment $tag
Invoke-Launcher 'Remove - -'
Invoke-Launcher 'Remove - -'
Assert-Clean
