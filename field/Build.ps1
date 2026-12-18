#requires -Version 5.1
# Build only on a fresh Windows worker. Use a new key for each individual kit.
[CmdletBinding()]
param()
Set-StrictMode -Version 3
$ErrorActionPreference = 'Stop'
if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:RUNNER_OS -ne 'Windows' -or
    $env:GITHUB_EVENT_NAME -notin 'push','workflow_dispatch') { throw 'Use the hosted test kit workflow.' }
$tag = $env:GITHUB_SHA.Substring(0,10)
$work = Join-Path $env:RUNNER_TEMP ('field-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $work
$null = New-Item -ItemType Directory -Path "$PWD\kit"
$sign = (Get-ChildItem "$([Environment]::GetFolderPath('ProgramFilesX86'))\Windows Kits\10\bin\10.*\x64\signtool.exe" |
    Sort-Object FullName -Descending | Select-Object -First 1).FullName
$csc = "$env:SystemRoot\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
$exe = "$PWD\kit\OpenRP-Test.exe"
$payload = [ordered]@{
    'Control.ps1' = "$PSScriptRoot\Control.ps1"
    'Lifecycle.ps1' = "$PSScriptRoot\Lifecycle.ps1"
    'Queues.ps1' = "$PSScriptRoot\Queues.ps1"
    'Probes.ps1' = "$PSScriptRoot\Probes.ps1"
    'driver\Install-Minidriver.ps1' = "$PWD\driver\Install-Minidriver.ps1"
    'driver\Capture-Probe.ps1' = "$PWD\driver\Capture-Probe.ps1"
    'driver\package\OpenRP.inf' = "$PWD\driver\package\OpenRP.inf"
    'driver\package\OpenRP.gpd' = "$PWD\driver\package\OpenRP.gpd"
    'signed\OpenRP.inf' = "$PWD\unsigned\OpenRP.inf"
    'signed\OpenRP.gpd' = "$PWD\unsigned\OpenRP.gpd"
    'signed\OpenRP.cat' = "$work\OpenRP.cat"
    'Test.cer' = "$work\Test.cer"
    'Build.txt' = "$work\Build.txt"
    'rongta.exe' = "$PWD\rongta.exe"
}
[IO.File]::WriteAllText("$work\Build.txt", $tag, [Text.Encoding]::ASCII)
Copy-Item -LiteralPath "$PWD\unsigned\OpenRP.cat" -Destination $work
[IO.File]::WriteAllLines("$work\payload.txt", [string[]]$payload.Keys, [Text.Encoding]::ASCII)
$payload['payload.txt'] = "$work\payload.txt"
$compile = @('/nologo','/target:winexe','/platform:x64','/optimize+','/r:System.Windows.Forms.dll','/r:System.Drawing.dll',
    '/r:System.IO.Compression.dll','/r:System.Web.Extensions.dll',"/out:$exe")
foreach ($name in $payload.Keys) { $compile += '/resource:' + $payload[$name] + ',kit.' + $name.Replace('\','+') }
$cert = New-SelfSignedCertificate -Type CodeSigningCert -CertStoreLocation 'Cert:\CurrentUser\My' -KeyExportPolicy NonExportable -HashAlgorithm SHA256 -Subject "CN=OpenRP Test $tag" -NotAfter (Get-Date).AddDays(90)
$id = $cert.Thumbprint
try {
    $null = Export-Certificate -Cert $cert -FilePath "$work\Test.cer"
    & $sign sign /fd SHA256 /sha1 $id "$work\OpenRP.cat"
    if ($LASTEXITCODE) { throw 'Test catalog signing failed.' }
    & $csc @compile "$PSScriptRoot\Kit.cs" "$PSScriptRoot\Dashboard.cs"
    if ($LASTEXITCODE) { throw 'Launcher compilation failed.' }
    & $sign sign /fd SHA256 /sha1 $id $exe
    if ($LASTEXITCODE) { throw 'Launcher signing failed.' }
} finally {
    Remove-Item -LiteralPath "Cert:\CurrentUser\My\$id" -DeleteKey -Force
}
foreach ($file in $exe,"$work\OpenRP.cat") {
    if ((Get-AuthenticodeSignature -LiteralPath $file).SignerCertificate.Thumbprint -ne $id) { throw 'Signing certificate mismatch.' }
}
$expiration = $cert.NotAfter.ToUniversalTime().ToString('yyyy-MM-dd HH:mm')
@("Revision $env:GITHUB_SHA","Test certificate $id","Install before $expiration UTC","OpenRP-Test.exe SHA256 $((Get-FileHash $exe).Hash)") |
    Set-Content -Path "$PWD\kit\BUILD.txt" -Encoding ASCII
Get-Content -LiteralPath "$PWD\kit\BUILD.txt"
Copy-Item -LiteralPath "$PSScriptRoot\START-HERE.txt","$PWD\LICENSE","$PWD\docs\GO-LICENSE.txt" -Destination "$PWD\kit"
Compress-Archive -LiteralPath $exe,"$PWD\kit\BUILD.txt","$PWD\kit\START-HERE.txt","$PWD\kit\LICENSE","$PWD\kit\GO-LICENSE.txt" -DestinationPath "$PWD\OpenRP-Test-x64-$tag.zip"
