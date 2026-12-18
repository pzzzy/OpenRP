#requires -Version 5.1
# The desktop application passes only action names, slots and validated port tokens.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Install','Remove','Apps','Snapshot','Preview','GDI','RAW','Preferences')][string] $Action,
    [string] $A = '-',
    [string] $B = '-',
    [ValidateSet('A','B','Preview')][string] $Slot = 'Preview'
)
Set-StrictMode -Version 3
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$system = [Environment]::SystemDirectory
$env:PSModulePath = "$PSHOME\Modules"
$env:Path = "$system;$([Environment]::GetFolderPath('Windows'));$PSHOME;$system\wbem"
Set-Location -LiteralPath $system
[Environment]::CurrentDirectory = $system
$root = Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'OpenRP Test'
if ($PSScriptRoot -ne $root -or (Get-Item -LiteralPath $root -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) {
    throw 'Invalid kit directory.'
}
$reg = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\OpenRP-Field'
$ps = Join-Path $PSHOME 'powershell.exe'
$appsArgs = '-NoLogo -NoProfile'
# Windows client defaults to Restricted in the absence of any configured
# policy. Use RemoteSigned for this local process only. Respect explicit policy.
$policies = @(Get-ExecutionPolicy -List | Where-Object {
    $_.Scope -ne 'Process' -and $_.ExecutionPolicy -ne 'Undefined'
})
if (!$policies.Count) { $appsArgs += ' -ExecutionPolicy RemoteSigned' }
$appsArgs += ' -File "' + $PSCommandPath + '" -Action Apps'
if ($Action -eq 'Apps') {
    Add-Type -AssemblyName System.Windows.Forms
    $who = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
    if (!$who.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        $proc = Start-Process -FilePath $ps -Verb RunAs -ArgumentList $appsArgs -WorkingDirectory $PSHOME -Wait -PassThru
        exit $proc.ExitCode
    }
    if ([Windows.Forms.MessageBox]::Show('Remove the OpenRP test queues, unused test ports, driver, package and any remaining test trust? Close printer settings and let jobs finish first.', 'Uninstall OpenRP Test', 'YesNo', 'Question', 'Button2') -ne 'Yes') { exit 1 }
}

function Register-Kit {
    if (Test-Path -LiteralPath $reg) { throw 'An OpenRP Test uninstall entry already exists.' }
    $null = New-Item -Path $reg
    $script:registered = $true
    $values = [ordered]@{
        InstallLocation = $root
        DisplayName = 'OpenRP Test'
        Publisher = 'OpenRP Contributors'
        DisplayVersion = '0.2.0-preview'
        UninstallString = '"' + $ps + '" ' + $appsArgs
    }
    foreach ($key in $values.Keys) { Set-ItemProperty -LiteralPath $reg -Name $key -Value $values[$key] }
    foreach ($key in 'NoModify','NoRepair') { $null = New-ItemProperty -LiteralPath $reg -Name $key -PropertyType DWord -Value 1 }
}

function Remove-KitFiles {
    if ((Test-Path "$root\driver.json") -or (Test-Path "$root\queues.json")) { throw 'Installation records remain. Retry Uninstall.' }
    # Delete only the files distributed by the kit. Do not follow a link or
    # delete a directory recursively, even under the protected install path.
    $paths = @(Get-Content -LiteralPath "$root\payload.txt")
    foreach ($item in $paths) {
        if ($item -notmatch '^(?:(?:driver\\(?:package\\)?|signed\\))?[a-z0-9-]+\.[a-z0-9]+$') { throw 'Unexpected kit file name.' }
    }
    foreach ($dir in 'driver','driver\package','signed') {
        if ((Test-Path "$root\$dir") -and ((Get-Item -LiteralPath "$root\$dir" -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'Linked kit directory.'
        }
    }
    if (Test-Path -LiteralPath $reg) {
        if ((Get-ItemProperty -LiteralPath $reg).InstallLocation -ne $root) { throw 'Unexpected uninstall entry.' }
    }
    # Detect locks before dismantling the uninstaller. Keep the Apps entry,
    # manifest and controller through all the other file removals.
    $ordered = @($paths | Where-Object { $_ -ne 'Control.ps1' }) + @('payload.txt','Control.ps1')
    foreach ($item in $ordered) {
        if ([IO.File]::Exists("$root\$item")) {
            $test = [IO.File]::Open("$root\$item",'Open','Read','None')
            $test.Dispose()
        }
    }
    foreach ($item in $ordered) { [IO.File]::Delete("$root\$item") }
    foreach ($dir in 'driver\package','driver','signed','') {
        $path = [IO.Path]::Combine($root,$dir)
        if ([IO.Directory]::Exists($path) -and ![IO.Directory]::GetFileSystemEntries($path).Length) { [IO.Directory]::Delete($path) }
    }
    if (Test-Path -LiteralPath $reg) { Remove-Item -LiteralPath $reg }
}
function Uninstall-Kit {
    $script:phase = 5
    Clear-KitTrust
    $script:phase = 6
    Remove-KitQueues
    $script:phase = 7
    Remove-KitDriver
    $script:phase = 8
    Remove-KitFiles
}

# Only constants and numeric codes cross into the diagnostic log.
function Write-Failure($Record) {
    $frame = $Record.InvocationInfo
    $file = switch ([IO.Path]::GetFileName([string]$frame.ScriptName)) {
        'Lifecycle.ps1' { 1 }
        'Queues.ps1' { 2 }
        'Probes.ps1' { 3 }
        'Install-Minidriver.ps1' { 4 }
        'Capture-Probe.ps1' { 5 }
        default { 0 }
    }
    $code = $phase * 100000 + $file * 10000 + [Math]::Min(9999,[int]$frame.ScriptLineNumber)
    # Full exception text is for local display only.
    [Console]::Error.WriteLine($Record.Exception.Message)
    return $code
}
$phase = 1
$registered = $false
# Protect installer state against other instances, including Installed apps.
# Independent actions on A and B may run at the same time.
$locks = @()
try {
    $slots = if ($Action -in 'Install','Remove','Apps','Snapshot') { 'A','B','Preview' } else { $Slot }
    foreach ($scope in $slots) {
        $lock = [Threading.Mutex]::new($false,"Global\OpenRP-Test-$scope")
        try { $held = $lock.WaitOne(0) } catch [Threading.AbandonedMutexException] { $held = $true }
        if (!$held) {
            $lock.Dispose()
            throw 'Another OpenRP action is running. Close printer dialogs and wait before retrying.'
        }
        $locks += $lock
    }
    if ($Action -in 'Remove','Apps' -and !(Test-Path "$root\driver.json") -and !(Test-Path "$root\queues.json") -and
        !(Test-Path "$root\driver.json.new") -and !(Test-Path "$root\queues.json.new")) {
        # No attempt at changing trust or printers, or a retry of file cleanup.
        Remove-KitFiles
        if ($Action -eq 'Apps') { $null = [Windows.Forms.MessageBox]::Show('OpenRP Test removed.', 'OpenRP Test') }
        exit 0
    }
    . "$root\Lifecycle.ps1"
    . "$root\Queues.ps1"
    . "$root\Probes.ps1"
    switch ($Action) {
        Install {
            Register-Kit
            $phase = 2
            Install-KitDriver
            $phase = 3
            if ($A -in '-','None') { $A = '' }
            if ($B -in '-','None') { $B = '' }
            Install-KitQueues -A $A -B $B
            $phase = 4
            Assert-KitDriver
            $null = Get-KitQueue -Slot Preview
            if ($A) { $null = Get-KitQueue -Slot A }
            if ($B) { $null = Get-KitQueue -Slot B }
        }
        { $_ -in 'Remove','Apps' } {
            Uninstall-Kit
            if ($Action -eq 'Apps') { $null = [Windows.Forms.MessageBox]::Show('OpenRP Test removed.', 'OpenRP Test') }
        }
        Snapshot { $result = Get-KitSnapshot }
        Preview {
            $phase = 9
            Assert-KitDriver
            $dest = Join-Path ([IO.Path]::GetTempPath()) ('OpenRP-' + [guid]::NewGuid().ToString('N'))
            try {
                $capture = Invoke-KitPreview -Destination $dest
                $result = [pscustomobject]@{
                    image = [Convert]::ToBase64String([IO.File]::ReadAllBytes($capture.png))
                    sha256 = (Get-FileHash -LiteralPath "$dest\probe.prn").Hash
                    feed = $capture.feed
                    cut = $capture.cut
                }
            } finally {
                if (Test-Path -LiteralPath $dest) { Remove-Item -LiteralPath $dest -Recurse -Force }
            }
        }
        Preferences {
            $phase = 9
            Assert-KitDriver
            $q = Get-KitQueue -Slot $Slot
            $ui = Join-Path ([Environment]::SystemDirectory) 'rundll32.exe'
            $p = Start-Process $ui -ArgumentList ('printui.dll,PrintUIEntry /e /n "' + $q.Name + '"') -Wait -PassThru
            if ($p.ExitCode) { throw 'Windows could not open printer preferences.' }
        }
        { $_ -in 'GDI','RAW' } {
            $phase = 9
            Assert-KitDriver
            $result = Invoke-KitPrint -Mode $Action -Slot $Slot
        }
    }
    if ($Action -in 'Snapshot','Preview','GDI','RAW') {
        Write-Output ('OPENRP ' + ($result | ConvertTo-Json -Depth 8 -Compress))
    }
    exit 0
} catch {
    $code = Write-Failure $_
    if ($Action -eq 'Install' -and $registered) {
        try { Uninstall-Kit } catch {
            $code = Write-Failure $_
            [Console]::Error.WriteLine('Cleanup incomplete. Close printer settings, drain jobs and retry Uninstall.')
        }
    }
    if ($Action -eq 'Apps') {
        $null = [Windows.Forms.MessageBox]::Show("Cleanup paused ($code). $($_.Exception.Message) Close printer settings, drain jobs and retry.", 'OpenRP Test')
    }
    exit $code
} finally {
    foreach ($lock in $locks) { $lock.ReleaseMutex(); $lock.Dispose() }
}
