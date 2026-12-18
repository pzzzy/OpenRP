#requires -Version 5.1
# All probes run as the interactive user so their print preferences apply.
# The controller verifies this kit's payload before loading these functions.

function Get-KitIdleQueue {
    param([Parameter(Mandatory)][ValidateSet('A','B','Preview')][string]$Slot)
    $queue = Get-KitQueue -Slot $Slot
    if ($queue.Name -cne "OpenRP Test $Slot" -or $queue.DriverName -ne 'OpenRP Receipt 203' -or
        $queue.Shared -or $queue.Type -ne 'Local' -or (($queue.PortName -eq 'FILE:') -ne ($Slot -eq 'Preview'))) {
        throw 'The test queue changed. Check the printer setup before testing.'
    }
    if ($queue.JobCount -ne 0) { throw 'There are pending jobs on the test queue. Check the queue first.' }
    return $queue
}

function Invoke-KitPreview {
    param([Parameter(Mandatory)][string]$Destination)
    $queue = Get-KitIdleQueue -Slot Preview
    if ($Destination -notmatch '^[A-Za-z]:\\' -or (Test-Path -LiteralPath $Destination)) {
        throw 'Preview needs a new folder on a local drive.'
    }
    $folder = [IO.Directory]::CreateDirectory($Destination)
    $capture = Join-Path $folder.FullName 'probe.prn'
    $decoded = Join-Path $folder.FullName 'decoded'
    $png = Join-Path $decoded 'receipt.png'
    $null = & "$PSScriptRoot\driver\Capture-Probe.ps1" -Queue $queue.Name -OutputFile $capture
    $summary = & "$PSScriptRoot\rongta.exe" inspect -file $capture -out $decoded
    if ($LASTEXITCODE -ne 0 -or ![IO.File]::Exists($png)) { throw 'Could not decode the Windows print stream.' }
    if ($summary -notmatch ' bands  feed ([0-9]+)  cut (none|partial|full) ') { throw 'Missing receipt finishing details.' }
    return [pscustomobject]@{ png = $png; feed = [int]$Matches[1]; cut = $Matches[2] }
}

# The same 384-dot-wide design fits both roll widths. Only the Windows
# drawing path exercises the driver's gray pattern and finishing options.
function Draw-KitSlip($Graphics, $Slot, $Mode, $Run) {
    $Graphics.PageUnit = [Drawing.GraphicsUnit]::Pixel
    $Graphics.PageScale = 1
    $black = [Drawing.Brushes]::Black
    $white = [Drawing.Brushes]::White
    $badge = [Drawing.Font]::new('Arial', 82, [Drawing.FontStyle]::Bold, [Drawing.GraphicsUnit]::Pixel)
    $text = [Drawing.Font]::new('Arial', 25, [Drawing.FontStyle]::Bold, [Drawing.GraphicsUnit]::Pixel)
    try {
        $Graphics.FillRectangle($black, 16, 16, 104, 104)
        $Graphics.DrawString($Slot, $badge, $white, 26, 21)
        $Graphics.DrawString('OpenRP', $text, $black, 134, 16)
        $label = if ($Mode -eq 'GDI') { 'Windows GDI' } else { 'ESC/POS RAW' }
        $Graphics.DrawString($label, $text, $black, 134, 53)
        $Graphics.DrawString("Run $Run", $text, $black, 134, 90)
        if ($Mode -eq 'GDI') {
            for ($i = 0; $i -lt 8; $i++) {
                $v = 16 + 32 * $i
                $brush = [Drawing.SolidBrush]::new([Drawing.Color]::FromArgb($v, $v, $v))
                try { $Graphics.FillRectangle($brush, (32 + 40 * $i), 144, 40, 44) }
                finally { $brush.Dispose() }
            }
        } else {
            for ($i = 0; $i -lt 40; $i++) {
                $Graphics.FillRectangle($black, (32 + 8 * $i), 144, (1 + $i % 7), 44)
            }
        }
        $Graphics.FillRectangle($black, 32, 210, 320, 2)
        for ($i = 0; $i -le 4; $i++) { $Graphics.FillRectangle($black, (31 + 80 * $i), 204, 2, 14) }
        $Graphics.DrawString('40 mm', $text, $black, 148, 221)
    } finally { $text.Dispose(); $badge.Dispose() }
}

function Invoke-KitPrint {
    param(
        [Parameter(Mandatory)][ValidateSet('A','B')][string]$Slot,
        [Parameter(Mandatory)][ValidateSet('GDI','RAW')][string]$Mode
    )
    $queue = Get-KitIdleQueue -Slot $Slot
    $run = [Guid]::NewGuid().ToString('N').Substring(0,6).ToUpperInvariant()
    $result = [pscustomobject]@{ slot = $Slot; mode = $Mode; run = $run; job = $null }
    Add-Type -AssemblyName System.Drawing
    if ($Mode -eq 'GDI') {
        $doc = [Drawing.Printing.PrintDocument]::new()
        try {
            $doc.PrinterSettings.PrinterName = $queue.Name
            if (!$doc.PrinterSettings.IsValid -or $doc.PrinterSettings.PrinterName -cne $queue.Name) {
                throw 'Could not open the selected queue.'
            }
            $doc.DefaultPageSettings = $doc.PrinterSettings.DefaultPageSettings
            $doc.PrintController = [Drawing.Printing.StandardPrintController]::new()
            $doc.PrinterSettings.Copies = 1
            $doc.PrinterSettings.PrintToFile = $false
            $doc.OriginAtMargins = $false
            $doc.DocumentName = "OpenRP $Slot GDI $run"
            $doc.add_PrintPage({
                param($sender, $eventArgs)
                Draw-KitSlip $eventArgs.Graphics $Slot 'GDI' $run
                $eventArgs.HasMorePages = $false
            })
            $null = Get-KitIdleQueue -Slot $Slot
            $doc.Print()
        } finally { $doc.Dispose() }
    } else {
        # 'proof -a' always prints an A. Draw the chosen slot, keep the
        # file locked against replacement and submit just that PNG.
        $path = Join-Path ([IO.Path]::GetTempPath()) ("openrp-" + [guid]::NewGuid().ToString('N') + '.png')
        $stream = [IO.File]::Open($path, 'CreateNew', 'ReadWrite', 'Read')
        try {
            $image = [Drawing.Bitmap]::new(384, 276)
            try {
                $g = [Drawing.Graphics]::FromImage($image)
                try {
                    $g.Clear([Drawing.Color]::White)
                    Draw-KitSlip $g $Slot 'RAW' $run
                } finally { $g.Dispose() }
                $image.Save($stream, [Drawing.Imaging.ImageFormat]::Png)
                $stream.Flush()
            } finally { $image.Dispose() }
            $null = Get-KitIdleQueue -Slot $Slot
            # CLI output contains local port names. Keep just the job ID.
            $lines = & "$PSScriptRoot\rongta.exe" print -queue $queue.Name -image $path -dots 384 -feed 80 -cut none -send
            if ($LASTEXITCODE -ne 0) { throw 'RAW submission failed. Check the queue and printer before retrying.' }
            foreach ($line in $lines) {
                if ($line -cmatch '^A accepted by Windows as job ([0-9]+)\.') { $result.job = [uint32]$Matches[1] }
            }
        } finally {
            $stream.Dispose()
            [IO.File]::Delete($path)
        }
    }
    return $result
}

# Never export the PrintTicket. Private fields can carry driver data and
# names. Only report literal options recognized by this build.
function Get-KitPreferences([xml]$Ticket) {
    $settings = [ordered]@{ media = $null; feed = $null; cut = $null }
    foreach ($feature in $Ticket.DocumentElement.SelectNodes("*[local-name()='Feature']")) {
        $option = $feature.SelectSingleNode("*[local-name()='Option']")
        if (!$option) { continue }
        $choice = $option.GetAttribute('name').Split(':')[-1]
        switch ($feature.GetAttribute('name').Split(':')[-1]) {
            'PageMediaSize' { if ($choice -cmatch '\ARoll(80x(50|100|200)|58x100)\z') { $settings.media = $choice } }
            'JobTailFeed'   { if ($choice -cmatch '\A(None|Short|Long)\z') { $settings.feed = $choice } }
            'JobCutter'     { if ($choice -cmatch '\A(None|Partial)\z') { $settings.cut = $choice } }
        }
    }
    return [pscustomobject]$settings
}

function Get-KitSnapshot {
    $windows = $null
    $spooler = 'Unknown'
    try {
        $nt = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -Name CurrentBuildNumber,UBR
        $windows = '{0}.{1}' -f [int]$nt.CurrentBuildNumber, [int]$nt.UBR
    } catch {}
    try { $spooler = (Get-Service -Name Spooler).Status.ToString() } catch {}
    $queues = foreach ($slot in 'Preview','A','B') {
        $summary = [ordered]@{
            slot = $slot; configured = $null; verified = $false; port = $null; status = $null; jobs = $null; settings = $null
        }
        $step = 'record'
        try {
            # Distinguish a deliberately empty slot from a disconnected
            # printer. Never copy addresses or Windows port names.
            $entry = Read-KitQueuePlan | Where-Object { $_.Slot -eq $slot }
            $summary.configured = [bool]$entry
            if (!$entry) {
                [pscustomobject]$summary
                continue
            }
            $summary.port = if ($slot -eq 'Preview') { 'FILE' } elseif ($entry.Address) { 'TCP' } else { 'USB' }
            $step = 'binding'
            $printer = Get-KitQueue -Slot $slot
            $summary.verified = $true
            $summary.jobs = [int]$printer.JobCount
            $step = 'status'
            Add-Type -AssemblyName System.Printing, ReachFramework
            $server = [System.Printing.LocalPrintServer]::new()
            try {
                $q = $server.GetPrintQueue($printer.Name)
                try {
                    $summary.status = $q.QueueStatus.ToString()
                    $step = 'preferences'
                    $ticket = $q.UserPrintTicket
                    if (!$ticket) { $ticket = $q.DefaultPrintTicket }
                    $stream = $ticket.GetXmlStream()
                    try {
                        $xml = [xml]::new()
                        $xml.XmlResolver = $null
                        $xml.Load($stream)
                        $summary.settings = Get-KitPreferences $xml
                    } finally { $stream.Dispose() }
                } finally { $q.Dispose() }
            } finally { $server.Dispose() }
        } catch {
            # An absent or changed queue must not prevent support export.
            $summary.failedAt = $step
            $summary.error = [int]$_.Exception.HResult
        }
        [pscustomobject]$summary
    }
    return [pscustomobject]@{ windows = $windows; spooler = $spooler; queues = $queues }
}
