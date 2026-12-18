#requires -Version 5.1
# Dot-sourced from the verified, protected kit directory. The controller
# serializes changes and removes this kit's queues before Remove-KitDriver.
$kitModel = 'OpenRP Receipt 203'
$kitDriverState = Join-Path $PSScriptRoot 'driver.json'
$kitCertFile = Join-Path $PSScriptRoot 'Test.cer'

function Get-KitDriverState {
    if (!(Test-Path -LiteralPath $kitDriverState)) { return }
    $state = [IO.File]::ReadAllText($kitDriverState) | ConvertFrom-Json
    $cert = [Security.Cryptography.X509Certificates.X509Certificate2]::new($kitCertFile)
    if ($state.thumbprint -isnot [string] -or $state.thumbprint -cne $cert.Thumbprint -or
        $state.oem -isnot [string] -or $state.oem -notmatch '\A(oem[0-9]+\.inf)?\z') {
        throw 'The driver record does not match this test kit.'
    }
    return $state
}

function Save-KitDriverState([string]$Thumbprint, [string]$Oem = '') {
    # Write ahead of the first trust change. On interruption between staging
    # and registration, recovery still requires this build's exact signed CAT.
    $json = @{thumbprint=$Thumbprint; oem=$Oem} | ConvertTo-Json -Compress
    $temp = "$kitDriverState.new"
    $bytes = [Text.Encoding]::UTF8.GetBytes($json)
    $stream = [IO.File]::Open($temp, 'CreateNew', 'Write', 'None')
    try { $stream.Write($bytes, 0, $bytes.Length); $stream.Flush($true) }
    finally { $stream.Dispose() }
    if ($Oem) {
        [IO.File]::Replace($temp, $kitDriverState, [NullString]::Value)
    } else {
        [IO.File]::Move($temp, $kitDriverState)
    }
}

function Clear-KitTrust {
    $state = Get-KitDriverState
    if (!$state) { return }
    $cert = [Security.Cryptography.X509Certificates.X509Certificate2]::new($kitCertFile)
    $failed = $false
    foreach ($store in 'Root','TrustedPublisher') {
        # Try both stores even if the first cleanup fails.
        try {
            $path = "Cert:\LocalMachine\$store\$($state.thumbprint)"
            if (Test-Path -LiteralPath $path) {
                $item = Get-Item -LiteralPath $path
                if ($item.HasPrivateKey -or $item.GetRawCertDataString() -cne $cert.GetRawCertDataString()) {
                    throw 'Unexpected certificate entry.'
                }
                Remove-Item -LiteralPath $path -Force -ErrorAction Stop
                if (Test-Path -LiteralPath $path) { $failed = $true }
            }
        } catch { $failed = $true }
    }
    if ($failed) { throw 'Could not remove temporary certificate trust. Retry Uninstall as administrator now.' }
}

function Get-KitRegistrations {
    Get-PrinterDriver -ErrorAction Stop | Where-Object { $_.Name -eq $kitModel }
}

function Get-KitPackages {
    Get-WindowsDriver -Online -ErrorAction Stop | Where-Object {
        $_.ProviderName -eq 'OpenRP Contributors' -or [IO.Path]::GetFileName($_.OriginalFileName) -eq 'OpenRP.inf'
    }
}

function Assert-KitPackageFiles([string]$InfPath) {
    $dir = [IO.Path]::GetDirectoryName($InfPath)
    $repository = Join-Path ([Environment]::SystemDirectory) 'DriverStore\FileRepository'
    if ([IO.Path]::GetDirectoryName($dir) -ne $repository -or
        [IO.Path]::GetFileName($dir) -notmatch '^openrp\.inf_amd64_[0-9a-f]+$' -or
        [IO.Path]::GetFileName($InfPath) -ne 'OpenRP.inf') {
        throw 'Unexpected OpenRP driver location.'
    }
    foreach ($name in 'OpenRP.inf','OpenRP.gpd','OpenRP.cat') {
        if ((Get-FileHash -LiteralPath "$dir\$name").Hash -ne (Get-FileHash -LiteralPath "$PSScriptRoot\signed\$name").Hash) {
            throw 'The stored driver differs from this test kit. Stopping to protect the other driver.'
        }
    }
}

function Get-KitOwnedPackage($State) {
    $packages = @(Get-KitPackages)
    if (!$packages.Count) { return }
    $pkg = $packages[0]
    if ($packages.Count -ne 1 -or $pkg.ClassName -ne 'Printer' -or $pkg.ProviderName -ne 'OpenRP Contributors' -or
        $pkg.Driver -notmatch '^oem[0-9]+\.inf$' -or ($State.oem -and $State.oem -ne $pkg.Driver)) {
        throw 'Cannot uniquely identify the staged OpenRP package. No package removed.'
    }
    Assert-KitPackageFiles $pkg.OriginalFileName
    return $pkg
}

function Assert-KitRegistration($Driver) {
    if ($Driver.PrinterEnvironment -ne 'Windows x64' -or $Driver.MajorVersion -ne 3 -or !$Driver.IsPackageAware -or
        [IO.Path]::GetFileName($Driver.ConfigFile) -ne 'UNIDRVUI.DLL' -or [IO.Path]::GetFileName($Driver.DataFile) -ne 'OpenRP.gpd' -or
        (Get-FileHash -LiteralPath $Driver.DataFile).Hash -ne (Get-FileHash -LiteralPath "$PSScriptRoot\signed\OpenRP.gpd").Hash) {
        throw 'The registered printer driver differs from this test kit.'
    }
}

function Assert-KitDriver {
    # Also usable from a non-elevated print test. DISM needs elevation.
    $state = Get-KitDriverState
    $registered = @(Get-KitRegistrations)
    if (!$state -or !$state.oem -or $registered.Count -ne 1) { throw 'Install this test kit before printing.' }
    Assert-KitRegistration $registered[0]
    Assert-KitPackageFiles $registered[0].InfPath
}

function Install-KitDriver {
    if ((Test-Path -LiteralPath $kitDriverState) -or (Get-KitRegistrations) -or (Get-KitPackages)) {
        throw 'An OpenRP driver or test installation already exists. Uninstall it before continuing.'
    }
    $cert = [Security.Cryptography.X509Certificates.X509Certificate2]::new($kitCertFile)
    $now = Get-Date
    if ($now -lt $cert.NotBefore -or $now -gt $cert.NotAfter) { throw 'Check your clock or request a fresh test kit.' }
    $eku = @($cert.Extensions | Where-Object { $_.Oid.Value -eq '2.5.29.37' })
    $ca = @($cert.Extensions | Where-Object { $_.Oid.Value -eq '2.5.29.19' -and $_.CertificateAuthority })
    if ($cert.HasPrivateKey -or $cert.Subject -cne $cert.Issuer -or $ca.Count -or $eku.Count -ne 1 -or
        $eku[0].EnhancedKeyUsages.Count -ne 1 -or $eku[0].EnhancedKeyUsages[0].Value -ne '1.3.6.1.5.5.7.3.3') {
        throw 'Expected a self-signed, code-signing-only test certificate.'
    }
    Add-Type -AssemblyName System.Security
    $cms = [Security.Cryptography.Pkcs.SignedCms]::new()
    $cms.Decode([IO.File]::ReadAllBytes("$PSScriptRoot\signed\OpenRP.cat"))
    $cms.CheckSignature($true)
    if ($cms.SignerInfos.Count -ne 1 -or $cms.SignerInfos[0].Certificate.GetRawCertDataString() -cne $cert.GetRawCertDataString()) {
        throw 'The catalog signer differs from this test kit.'
    }
    $stores = 'Root','TrustedPublisher'
    foreach ($store in $stores) {
        if (Test-Path -LiteralPath "Cert:\LocalMachine\$store\$($cert.Thumbprint)") {
            throw 'The test certificate was already trusted on this PC. No trust changes made.'
        }
    }

    Save-KitDriverState $cert.Thumbprint
    try {
        foreach ($store in $stores) {
            $null = Import-Certificate -FilePath $kitCertFile -CertStoreLocation "Cert:\LocalMachine\$store" -ErrorAction Stop
        }
        # The shared installer checks Windows trust, canonical package bytes,
        # and the registered GPD. Windows checks catalog membership at staging.
        & "$PSScriptRoot\driver\Install-Minidriver.ps1" -Package "$PSScriptRoot\signed" -Apply -Confirm:$false *> $null
    } finally {
        Clear-KitTrust
    }
    $pkg = Get-KitOwnedPackage (Get-KitDriverState)
    if (!$pkg) { throw 'Windows did not stage the OpenRP driver.' }
    Save-KitDriverState $cert.Thumbprint $pkg.Driver
    Assert-KitDriver
}

# Remove-PrinterDriver can fail when Unidrv files are shared with other
# drivers. Ask the spooler to discard only files it no longer needs.
function Remove-KitRegistration {
    if (!('OpenRP.Spooler' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace OpenRP {
    public static class Spooler {
        [DllImport("winspool.drv", CharSet=CharSet.Unicode, SetLastError=true)]
        private static extern bool DeletePrinterDriverEx(string server, string environment,
            string driver, uint flags, uint version);
        public static int Remove() {
            const uint DPD_DELETE_UNUSED_FILES = 1;
            return DeletePrinterDriverEx(null, "Windows x64", "OpenRP Receipt 203",
                DPD_DELETE_UNUSED_FILES, 0) ? 0 : Marshal.GetLastWin32Error();
        }
    }
}
'@
    }
    return [OpenRP.Spooler]::Remove()
}

function Remove-KitDriver {
    $state = Get-KitDriverState
    # A power interruption can leave the uncommitted update alongside
    # the last intact journal. This path is reserved for our atomic save.
    [IO.File]::Delete("$kitDriverState.new")
    if (!$state) { return }
    Clear-KitTrust
    # The spooler can retain a handle briefly after queue deletion. Never
    # restart it or force another device off a package still in use.
    $reason = 'checking registration'
    for ($attempt = 0; $attempt -le 8; $attempt++) {
        if ($attempt) { Start-Sleep -Milliseconds 750 }
        if (Get-Printer -ErrorAction Stop | Where-Object { $_.DriverName -eq $kitModel }) {
            throw 'Another queue still uses OpenRP. Remove or reassign it before retrying Uninstall.'
        }
        $registered = @(Get-KitRegistrations)
        $pkg = Get-KitOwnedPackage $state
        if (!$registered.Count -and !$pkg) {
            Remove-Item -LiteralPath $kitDriverState -ErrorAction Stop
            return
        }
        if ($attempt -eq 8) { break }
        if ($registered.Count) {
            if ($registered.Count -ne 1 -or !$pkg -or $registered[0].InfPath -ne $pkg.OriginalFileName) {
                throw 'The registered driver does not match the staged package. No driver removed.'
            }
            Assert-KitRegistration $registered[0]
            try {
                Remove-PrinterDriver -Name $kitModel -RemoveFromDriverStore -Confirm:$false -ErrorAction Stop
                $reason = 'waiting for the print provider'
            } catch {
                $provider = $_.FullyQualifiedErrorId
                $status = Remove-KitRegistration
                $reason = "Remove-PrinterDriver $provider. Spooler code $status."
            }
        } else {
            $out = & "$([Environment]::SystemDirectory)\pnputil.exe" /delete-driver $pkg.Driver
            $reason = "PnPUtil $LASTEXITCODE. $out"
            # Re-enumerate even on success to verify cleanup before forgetting
            # ownership. A retry must match both the OEM number and all bytes.
        }
    }
    throw "Windows still holds the driver. Close print dialogs and applications, then retry Uninstall. $reason"
}
