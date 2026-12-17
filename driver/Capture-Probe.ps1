#requires -Version 5.1
<#
.SYNOPSIS
    Submit one marked GDI page only to an OpenRP queue on the FILE: port.
    Choose a new .prn file in the Windows output dialog or specify a new
    absolute .prn path on a local drive to capture without the dialog.
.EXAMPLE
    .\driver\Capture-Probe.ps1 -Queue 'OpenRP Capture' -OutputFile "$PWD\probe.prn"
#>
[CmdletBinding(SupportsShouldProcess=$true)]
param(
    [ValidateNotNullOrEmpty()]
    [string] $Queue = 'OpenRP Capture',
    [ValidateNotNullOrEmpty()]
    [string] $OutputFile
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
if ($Queue -match '[,\\/]' -or [string]::IsNullOrWhiteSpace($Queue)) {
    throw 'Choose a single local queue by exact name.'
}

function Assert-CaptureQueue {
    $found = @(Get-Printer -ErrorAction Stop | Where-Object { $_.Name -ceq $Queue })
    if ($found.Count -ne 1 -or $found[0].PortName -ne 'FILE:' -or
        $found[0].DriverName -ne 'OpenRP Receipt 203' -or $found[0].Type -ne 'Local' -or
        $found[0].Shared) {
        throw "Expected exactly one unshared local '$Queue' using OpenRP Receipt 203 on FILE:."
    }
    return $found[0]
}

$null = Assert-CaptureQueue
if ($OutputFile) {
    if ($OutputFile -notmatch '^[a-z]:[\\/][^:*?"<>|]+\.prn\z' -or
        [IO.Path]::GetFileName($OutputFile) -match '^(CON|PRN|AUX|NUL|COM\d|LPT\d) *\.') {
        throw 'Choose a new absolute .prn file path on a local Windows drive.'
    }
    $target = [IO.Path]::GetFullPath($OutputFile)
    $drive = [IO.DriveInfo]::new([IO.Path]::GetPathRoot($target))
    if ($drive.DriveType -notin 'Fixed','Removable' -or (Test-Path -LiteralPath $target)) {
        throw 'The output must be a new file on a local disk.'
    }
    $parent = [IO.Path]::GetDirectoryName($target)
    $directory = Get-Item -LiteralPath $parent -Force
    while ($directory) {
        if ($directory -isnot [IO.DirectoryInfo] -or ($directory.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'Choose an existing local directory without links or junctions.'
        }
        $directory = $directory.Parent
    }
    # Stage alongside the destination. File.Move cannot replace a target
    # created by another process while the spooler is writing.
    $temporary = Join-Path $parent ('openrp-' + [guid]::NewGuid().ToString('N') + '.prn')
}
if (-not $PSCmdlet.ShouldProcess($Queue, 'Submit one GDI test page to FILE:')) { return }
Add-Type -AssemblyName System.Drawing
$doc = New-Object System.Drawing.Printing.PrintDocument
try {
    $doc.PrinterSettings.PrinterName = $Queue
    if (-not $doc.PrinterSettings.IsValid -or $doc.PrinterSettings.PrinterName -cne $Queue) {
        throw 'Unable to open the exact capture queue.'
    }
    $doc.DefaultPageSettings = $doc.PrinterSettings.DefaultPageSettings
    $doc.PrintController = New-Object System.Drawing.Printing.StandardPrintController
    $doc.PrinterSettings.Copies = 1
    if ($OutputFile) {
        $doc.PrinterSettings.PrintToFile = $true
        $doc.PrinterSettings.PrintFileName = $temporary
    }
    $doc.OriginAtMargins = $false
    $doc.DocumentName = 'OpenRP GDI probe'
    $doc.add_PrintPage({
        param($sender, $eventArgs)
        $g = $eventArgs.Graphics
        $g.PageUnit = [System.Drawing.GraphicsUnit]::Pixel
        $g.PageScale = 1
        $black = [System.Drawing.Brushes]::Black
        # Asymmetric marks. The narrow stripe occupies bits 7 and 6 of a byte.
        $g.FillRectangle($black, 32, 32, 2, 64)
        $g.FillRectangle($black, 128, 32, 4, 40)
        $g.FillRectangle($black, 272, 288, 48, 32)
        # A stepped wedge exposes differences between halftone settings.
        for ($i = 0; $i -lt 8; $i++) {
            $v = 16 + 32 * $i
            $brush = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb($v, $v, $v))
            try { $g.FillRectangle($brush, (32 + 40 * $i), 128, 40, 96) }
            finally { $brush.Dispose() }
        }
        $eventArgs.HasMorePages = $false
    })
    $null = Assert-CaptureQueue
    $doc.Print()
}
finally { $doc.Dispose() }

if ($OutputFile) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        if ([IO.File]::Exists($temporary) -and (Assert-CaptureQueue).JobCount -eq 0) {
            try {
                $stream = [IO.File]::Open($temporary, 'Open', 'Read', 'None')
                try { if ($stream.Length -gt 0) { break } }
                finally { $stream.Dispose() }
            } catch [IO.IOException] { } # Spooler still has the file open.
        }
        if ($clock.Elapsed.TotalSeconds -ge 30) { throw "Timed out waiting for $temporary." }
        Start-Sleep -Milliseconds 150
    }
    [IO.File]::Move($temporary, $target)
    Write-Output "Saved $target"
} else {
    Write-Output 'Submitted to FILE:. Verify the saved .prn before trying any hardware.'
}
