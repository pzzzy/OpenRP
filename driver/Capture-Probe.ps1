#requires -Version 5.1
<#
.SYNOPSIS
    Submit one marked GDI page only to an OpenRP queue on the FILE: port.
    Choose a new .prn file in the Windows output dialog.
#>
[CmdletBinding(SupportsShouldProcess=$true)]
param(
    [ValidateNotNullOrEmpty()]
    [string] $Queue = 'OpenRP Capture'
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
if ($Queue -match '[,\\]' -or [string]::IsNullOrWhiteSpace($Queue)) {
    throw 'Choose a single local queue by exact name.'
}

function Assert-CaptureQueue {
    $found = @(Get-Printer -ErrorAction Stop | Where-Object { $_.Name -ceq $Queue })
    if ($found.Count -ne 1 -or $found[0].PortName -ne 'FILE:' -or
        $found[0].DriverName -ne 'OpenRP Receipt 203' -or $found[0].Type -ne 'Local') {
        throw "Expected exactly one local '$Queue' using OpenRP Receipt 203 on FILE:."
    }
}

Assert-CaptureQueue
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
    Assert-CaptureQueue
    $doc.Print()
    Write-Output 'Submitted to FILE:. Verify the saved .prn before trying any hardware.'
}
finally { $doc.Dispose() }
