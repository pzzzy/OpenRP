#requires -Version 5.1
<#
.SYNOPSIS
    Inspect and cancel the native preferences dialog of an OpenRP FILE: test queue.
.DESCRIPTION
    Use Windows PowerShell on an English Windows test machine. This checks
    the actual Windows dialog, including its Advanced button and feature tree.
    Only windows on a dedicated DocumentProperties thread are inspected.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9][A-Za-z0-9 ._-]{0,127}$')][string] $Queue,
    [Parameter(Mandatory)][string] $OutputDirectory,
    [switch] $Child
)
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSEdition -ne 'Desktop') { throw 'Use Windows PowerShell 5.1.' }
$folder = Get-Item -LiteralPath $OutputDirectory
if (!$folder.PSIsContainer -or $folder.FullName -notmatch '^[A-Za-z]:\\') { throw 'Expected a local folder.' }
if (!$Child) {
    # Native dialogs and PrintWindow are synchronous and can block indefinitely.
    $argsList = @('-NoProfile','-NonInteractive','-STA','-File', ('"{0}"' -f $PSCommandPath),
        '-Queue', ('"{0}"' -f $Queue), '-OutputDirectory', ('"{0}"' -f (Join-Path $folder.FullName '.')), '-Child')
    # Retain the process handle so Windows PowerShell 5.1 exposes its exit code.
    $start = [Diagnostics.ProcessStartInfo]::new("$PSHOME\powershell.exe", ($argsList -join ' '))
    $start.UseShellExecute = $false
    $p = [Diagnostics.Process]::Start($start)
    try {
        if (!$p.WaitForExit(45000)) {
            $p.Kill()
            [void]$p.WaitForExit(5000)
            throw 'OpenRP dialog probe timed out.'
        }
        if ($p.ExitCode -ne 0) { throw "OpenRP dialog probe failed ($($p.ExitCode))." }
    } finally { $p.Dispose() }
    return
}

$q = @(Get-Printer | Where-Object { $_.Name -ceq $Queue })
if ($q.Count -ne 1 -or $q[0].DriverName -ne 'OpenRP Receipt 203' -or $q[0].PortName -ne 'FILE:' -or
    $q[0].Type -ne 'Local' -or $q[0].Shared) { throw 'Expected an unshared local OpenRP queue on FILE:.' }
Add-Type -Path "$PSScriptRoot\Dialog.cs" -ReferencedAssemblies System.Drawing
[OpenRP.Dialog]::Check($Queue, $folder.FullName)
