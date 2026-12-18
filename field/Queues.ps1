#requires -Version 5.1
# Dot-sourced by the kit. Never export queues.json. It records local port
# names and addresses so a later cleanup can verify exactly what it owns.

function Get-KitUsbPorts {
    Get-PrinterPort -ErrorAction Stop | Where-Object {
        $_.Name -match '\AUSB[0-9]{3,}\z' -and $_.PortMonitor -in 'USBMON.DLL','USB Monitor'
    } | ForEach-Object { $_.Name } | Sort-Object -Unique
}

function Assert-KitIPv4([string]$Address) {
    $ip = $null
    if ($Address -notmatch '\A[0-9]+(\.[0-9]+){3}\z' -or
        ![Net.IPAddress]::TryParse($Address, [ref]$ip) -or $ip.ToString() -ne $Address -or
        $ip.GetAddressBytes()[0] -eq 0 -or $ip.GetAddressBytes()[0] -ge 224) {
        throw 'Enter a USB port such as USB001 or the verified IPv4 address of the printer.'
    }
}

function Get-KitPortOwners($Entry) {
    Get-Printer -ErrorAction Stop | Where-Object {
        $_.Name -ne "OpenRP Test $($Entry.Slot)" -and
        ($_.PortName -split '\s*,\s*') -contains $Entry.Port
    }
}

# Never interpolate names of existing ports into a WQL expression or wildcard.
function Get-KitTcpBinding($Entry, [switch]$AllowAbsent) {
    $port = @(Get-PrinterPort -ErrorAction Stop | Where-Object { $_.Name -eq $Entry.Port })
    $tcp = @(Get-CimInstance -ClassName Win32_TCPIPPrinterPort -OperationTimeoutSec 5 -ErrorAction Stop |
        Where-Object { $_.Name -eq $Entry.Port })
    if ($AllowAbsent -and !$port.Count -and !$tcp.Count) { return }
    if ($port.Count -ne 1 -or $port[0].PortMonitor -notin 'TCPMON.DLL','Standard TCP/IP Port' -or
        $tcp.Count -ne 1 -or $tcp[0].Protocol -ne 1 -or $tcp[0].PortNumber -ne 9100 -or
        $tcp[0].HostAddress -ne $Entry.Address) {
        throw 'Check the printer address and Standard TCP/IP port. The kit needs RAW on port 9100.'
    }
    $tcp[0]
}

function Assert-KitPort($Entry) {
    if ($Entry.Slot -eq 'Preview') { return }
    if ($Entry.Address) {
        $null = Get-KitTcpBinding $Entry
    } elseif (@(Get-KitUsbPorts) -notcontains $Entry.Port) {
        throw 'The selected USB Monitor port is missing. Connect the printer and verify its Windows port.'
    }
    # Windows often adds its own queue on USB connection. Allow one idle
    # neighbor on an existing, non-pooled port. Never change that queue.
    $others = @(Get-KitPortOwners $Entry)
    if ($others.Count -and ($Entry.NewPort -or $others.Count -ne 1 -or
        $others[0].PortName -ne $Entry.Port -or $others[0].JobCount -ne 0)) {
        throw 'Check for busy queues, pooled ports or multiple queues using the same printer.'
    }
}

function Read-KitQueuePlan {
    $file = Join-Path $PSScriptRoot 'queues.json'
    $plan = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($file))
    $seen = @{}
    foreach ($e in $plan) {
        if ($e.Slot -notin 'A','B','Preview' -or $seen[$e.Slot] -or
            $e.Tag -cnotmatch '\AOpenRP-[0-9a-f]{32}\z' -or $e.NewPort -isnot [bool] -or
            !$e.Port -or $e.Port -match '[,?*\[\]\p{Cc}]' -or
            ($e.NewPort -and (!$e.Address -or $e.Port -cne "$($e.Tag)-TCP")) -or
            ($e.Slot -eq 'Preview' -and ($e.Address -or $e.Port -ne 'FILE:')) -or
            ($e.Slot -ne 'Preview' -and !$e.Address -and $e.Port -notmatch '\AUSB[0-9]{3,}\z')) {
            throw 'The queue installation record is inconsistent. Check the kit before retrying.'
        }
        if ($e.Address) { Assert-KitIPv4 $e.Address }
        $seen[$e.Slot] = $true
    }
    if (!$seen.Preview) { throw 'The queue installation record is incomplete.' }
    $plan
}

function Get-KitOwnedPrinter($Entry, [switch]$Cleanup) {
    $name = "OpenRP Test $($Entry.Slot)"
    $found = @(Get-Printer -Full -ErrorAction Stop | Where-Object { $_.Name -eq $name })
    if ($Cleanup -and !$found.Count) { return }
    if ($found.Count -ne 1) { throw 'A test printer is missing. Check Windows Printers & scanners.' }
    $q = $found[0]
    $bound = $q.Comment -ceq $Entry.Tag -and $q.PortName -eq $Entry.Port
    $detached = $Cleanup -and $Entry.NewPort -and
        $q.Comment -ceq "$($Entry.Tag)-detached" -and $q.PortName -eq 'FILE:'
    if ((!$bound -and !$detached) -or $q.Type -ne 'Local' -or $q.DriverName -ne 'OpenRP Receipt 203' -or
        $q.PrintProcessor -ne 'winprint' -or $q.Datatype -ne 'RAW' -or $q.Shared) {
        throw 'A test queue was changed or shared. Restore its original binding and ownership before retrying.'
    }
    if ($Cleanup -and $q.JobCount -ne 0) {
        throw 'A test queue still has jobs. Finish or cancel them in Windows, then retry removal.'
    }
    $q
}

function Get-KitQueue([ValidateSet('A','B','Preview')][string]$Slot) {
    $entry = Read-KitQueuePlan | Where-Object { $_.Slot -eq $Slot }
    if (!$entry) { throw 'This printer slot was not configured during setup.' }
    Assert-KitPort $entry
    Get-KitOwnedPrinter $entry
}

function Install-KitQueues([string]$A = '', [string]$B = '') {
    $file = Join-Path $PSScriptRoot 'queues.json'
    if (Test-Path -LiteralPath $file) { throw 'Remove the previous test queues first.' }
    if ($A -and $A -eq $B) { throw 'Choose separate destinations for A and B.' }
    $targets = [ordered]@{ Preview = 'FILE:'; A = $A; B = $B }
    $plan = @()
    foreach ($slot in $targets.Keys) {
        $target = $targets[$slot]
        if (!$target) { continue }
        if (Get-Printer -ErrorAction Stop | Where-Object { $_.Name -eq "OpenRP Test $slot" }) {
            throw 'A test queue name is already in use. Existing queues will be left alone.'
        }
        $e = [pscustomobject]@{
            Slot = $slot
            Tag = 'OpenRP-' + [guid]::NewGuid().ToString('N')
            Port = $target.ToUpperInvariant()
            Address = ''
            NewPort = $false
        }
        if ($slot -ne 'Preview' -and $target -notmatch '\AUSB[0-9]{3,}\z') {
            Assert-KitIPv4 $target
            $e.Address = $target
            $existing = @(Get-CimInstance -ClassName Win32_TCPIPPrinterPort -OperationTimeoutSec 5 -ErrorAction Stop |
                Where-Object { $_.HostAddress -eq $target })
            if (!$existing.Count) {
                $e.NewPort = $true
                $e.Port = "$($e.Tag)-TCP"
                if (Get-KitTcpBinding $e -AllowAbsent) { throw 'Generated port name is in use. Retry setup.' }
            } elseif ($existing.Count -eq 1 -and $existing[0].Name -notmatch '[,?*\[\]\p{Cc}]') {
                $e.Port = $existing[0].Name
            } else {
                throw 'Ambiguous TCP printer ports. Verify the printer address and existing Windows ports.'
            }
        }
        if ($plan | Where-Object { $_.Port -eq $e.Port }) { throw 'Choose separate Windows ports.' }
        if (!$e.NewPort) { Assert-KitPort $e }
        $plan += $e
    }

    # Journal all intentions before the first change. Per-resource random
    # tags distinguish an interrupted installation from a name collision.
    $data = [Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $plan -Compress))
    $stream = [IO.File]::Open("$file.new", [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try { $stream.Write($data, 0, $data.Length); $stream.Flush($true) } finally { $stream.Dispose() }
    [IO.File]::Move("$file.new", $file)
    foreach ($e in (Read-KitQueuePlan)) {
        if ($e.NewPort) {
            Add-PrinterPort -Name $e.Port -PrinterHostAddress $e.Address -PortNumber 9100 -ErrorAction Stop
        }
        Assert-KitPort $e
        Add-Printer -Name "OpenRP Test $($e.Slot)" -PortName $e.Port -DriverName 'OpenRP Receipt 203' `
            -PrintProcessor winprint -Datatype RAW -Comment $e.Tag -ErrorAction Stop
        $null = Get-KitQueue -Slot $e.Slot
    }
}

function Remove-KitTcpPort($Entry) {
    $timer = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        $tcp = Get-KitTcpBinding $Entry -AllowAbsent
        if (!$tcp) { return }
        if (Get-Printer -ErrorAction Stop | Where-Object { ($_.PortName -split '\s*,\s*') -contains $Entry.Port }) {
            throw 'The test port is still assigned to a queue. Check its owners before retrying.'
        }
        if ($timer.Elapsed.TotalSeconds -ge 12) {
            throw 'Windows still holds the test port. Close printer windows and retry cleanup after a reboot.'
        }
        try {
            if ($timer.Elapsed.TotalSeconds -lt 3) {
                Remove-PrinterPort -Name $Entry.Port -Confirm:$false -ErrorAction Stop
            } else {
                Remove-CimInstance -InputObject $tcp -OperationTimeoutSec 5 -Confirm:$false -ErrorAction Stop
            }
        } catch {
            # TCPMON can retain a port briefly. Recheck ownership each time.
        }
        Start-Sleep -Milliseconds 400
    }
}

function Remove-KitQueues {
    $file = Join-Path $PSScriptRoot 'queues.json'
    # A write interrupted before the atomic rename cannot own any queues.
    [IO.File]::Delete("$file.new")
    if (!(Test-Path -LiteralPath $file)) { return }
    $plan = @(Read-KitQueuePlan)
    foreach ($e in $plan) {
        $null = Get-KitOwnedPrinter $e -Cleanup
        if ($e.NewPort) {
            $null = Get-KitTcpBinding $e -AllowAbsent
            if (Get-KitPortOwners $e) { throw 'Another queue uses the test port. Restore its original port first.' }
        }
    }
    foreach ($e in $plan) {
        $q = Get-KitOwnedPrinter $e -Cleanup
        if ($e.NewPort) {
            # A queue pending deletion can keep TCPMON busy indefinitely.
            # Record the detached state in the same operation for safe retries.
            if ($q -and $q.PortName -eq $e.Port) {
                Set-Printer -Name $q.Name -PortName 'FILE:' -Comment "$($e.Tag)-detached" -ErrorAction Stop
                $null = Get-KitOwnedPrinter $e -Cleanup
            }
            Remove-KitTcpPort $e
        }
        $q = Get-KitOwnedPrinter $e -Cleanup
        if ($q) { Remove-Printer -Name $q.Name -Confirm:$false -ErrorAction Stop }
        if (Get-KitOwnedPrinter $e -Cleanup) {
            throw 'Windows still holds a test printer. Close printer windows and retry removal.'
        }
    }
    [IO.File]::Delete($file)
}
