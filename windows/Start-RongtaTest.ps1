#requires -Version 5.1
# Interactive front end for the planner. All Windows changes stay in Set-RongtaQueues.ps1.
[CmdletBinding()]
param()

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$planner = Join-Path $PSScriptRoot 'Set-RongtaQueues.ps1'
$config = Join-Path $PSScriptRoot 'queues.local.json'

function Read-RongtaPairMember($Letter) {
    $choice = Read-Host "Printer $Letter - enter a port number, N for a new LAN address, or Enter to quit"
    if (!$choice) { return }
    $entry = [ordered]@{}
    $portName = $null
    if ($choice -eq 'N') {
        $entry.ip = Read-Host "Printer $Letter - enter its verified IPv4 address"
        if (!$entry.ip) { return }
        if ($options | Where-Object { $_.IP -eq $entry.ip }) {
            throw 'This IP already has a port. Rerun and choose the matching menu number.'
        }
    } else {
        $number = 0
        if (![int]::TryParse($choice, [ref]$number) -or $number -lt 1 -or $number -gt $options.Count) {
            throw 'Choose a listed port number or N.'
        }
        $selected = $options[$number - 1]
        $portName = $selected.Name
        if ($selected.IP) { $entry.ip = $selected.IP } else { $entry.usb = $portName }
    }
    $entry.name = Read-Host "Windows queue name for $Letter (Enter for Rongta $Letter)"
    if (!$entry.name) { $entry.name = "Rongta $Letter" }
    $owners = @($state.Queues | Where-Object { $_.PortName -eq $portName -and $_.Name -ne $entry.name })
    if ($portName -and $owners.Count -eq 1) {
        Write-Host "The existing queue '$($owners[0].Name)' uses $portName. Confirm it belongs to this printer and keep it idle."
        if ((Read-Host 'Type ALONGSIDE to keep the old queue and use its port, or Enter to stop') -cne 'ALONGSIDE') { return }
        $entry.alongside = $owners[0].Name
    }
    $entry
}

function Show-RongtaPair($Plan) {
    if ($Plan.Count -ne 2) { throw 'This test needs exactly two queues. Check queues.local.json.' }
    foreach ($row in $Plan) {
        if ($row.Queue.Contains('"')) { throw 'Choose queue names without double quotes for the command line.' }
    }
    $Plan | Format-List Queue, Port, Address, Alongside, Driver, DriverAction, PortAction, QueueAction | Out-Host
}

Write-Host 'Checking Windows printer ports. No jobs will be sent during setup.'
$report = & $planner -Inventory | ConvertFrom-Json
$state = $report.Printing
if ($report.RongtaUsbMonitorQueues.Count) {
    Write-Host "Rongta monitor queues found [$($report.RongtaUsbMonitorQueues -join ', ')]. Use separate standard ports for this test."
}
if (Test-Path -LiteralPath $config) {
    Write-Host "Existing configuration found at $config"
    if ((Read-Host 'Type USE to inspect this saved pair, or Enter to stop') -cne 'USE') { return }
    $plan = @(& $planner -Config $config)
    Show-RongtaPair $plan
} else {
    Write-Host 'Identify both physical printers before continuing. Listed ports can be stale.'
    $options = @(
        foreach ($port in ($state.Ports | Sort-Object Name)) {
            if ($port.Name -match '^USB[0-9]{3,}$' -and $port.PortMonitor -in 'USBMON.DLL','USB Monitor') {
                [pscustomobject]@{ Name = $port.Name; IP = $null }
            }
        }
        foreach ($tcp in ($state.Tcp | Sort-Object Name)) {
            if ($tcp.Protocol -eq 1 -and $tcp.PortNumber -eq 9100 -and $tcp.HostAddress -match '^[0-9.]+$') {
                [pscustomobject]@{ Name = $tcp.Name; IP = $tcp.HostAddress }
            }
        }
    )
    for ($i = 0; $i -lt $options.Count; $i++) {
        $port = $options[$i]
        $owners = @($state.Queues | Where-Object { $_.PortName -eq $port.Name } | ForEach-Object { $_.Name })
        Write-Host "[$($i + 1)] $($port.Name) $($port.IP)   Existing queues [$($owners -join ', ')]"
    }
    Write-Host '[N] New LAN address (RAW 9100)'
    $first = Read-RongtaPairMember 'A'
    if (!$first) { return }
    $second = Read-RongtaPairMember 'B'
    if (!$second) { return }

    # Validate before offering to save. File.Move fails if a config appeared meanwhile.
    $json = ConvertTo-Json -InputObject @{queues=@($first,$second)} -Depth 4
    $temporary = Join-Path $PSScriptRoot ("queues-" + [guid]::NewGuid().ToString('N') + '.tmp')
    $stream = [IO.File]::Open($temporary, 'CreateNew', 'Write')
    try {
        try {
            $bytes = [Text.Encoding]::UTF8.GetBytes($json)
            $stream.Write($bytes, 0, $bytes.Length)
        } finally { $stream.Dispose() }
        $plan = @(& $planner -Config $temporary)
        Show-RongtaPair $plan
        if ((Read-Host 'Type SAVE to create queues.local.json, or Enter to discard') -cne 'SAVE') { return }
        [IO.File]::Move($temporary, $config)
        Write-Host "Saved $config"
    } finally {
        if ([IO.File]::Exists($temporary)) { [IO.File]::Delete($temporary) }
    }
}

if ($plan | Where-Object { $_.QueueAction -ne 'Keep' }) {
    Write-Host "To create these queues, open administrator Windows PowerShell in $root and run"
    Write-Host '.\windows\Set-RongtaQueues.ps1 -Config .\windows\queues.local.json -Apply'
    Write-Host 'Then rerun .\windows\Start-RongtaTest.ps1 in normal PowerShell and type USE.'
    return
}

$exe = Join-Path $root 'rongta.exe'
if (!(Test-Path -LiteralPath $exe -PathType Leaf)) { $exe = Join-Path $root 'dist/rongta.exe' }
if (!(Test-Path -LiteralPath $exe -PathType Leaf)) {
    Write-Host 'Both queues are ready. Place rongta.exe at the kit root to run the A/B proof.'
    return
}
Write-Host "A goes to '$($plan[0].Queue)' and B goes to '$($plan[1].Queue)'. Confirm both are online 576-dot ESC/POS printers."
$action = Read-Host 'Type PREVIEW to save PNG/PRN files only, PRINT to also print one receipt on each, or Enter to stop'
if ($action -cnotin 'PREVIEW','PRINT') { return }
$fresh = @(& $planner -Config $config)
if ((ConvertTo-Json -InputObject $plan) -cne (ConvertTo-Json -InputObject $fresh)) {
    throw 'The configuration or Windows bindings changed. Start again to review the new plan.'
}
$output = Join-Path $PSScriptRoot ("proof-" + [guid]::NewGuid().ToString('N'))
$arguments = @('proof', '-a', $plan[0].Queue, '-b', $plan[1].Queue, '-out', $output)
if ($action -ceq 'PRINT') { $arguments += '-send' }
& $exe @arguments
if ($LASTEXITCODE -ne 0) { throw "Proof failed. Check both Windows queues before retrying. Output folder $output" }
Write-Host "Proof files saved in $output"
