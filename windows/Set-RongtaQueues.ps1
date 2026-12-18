#requires -Version 5.1
<#
.SYNOPSIS
    Inspect local printing, plan separate receipt queues, or provision missing pieces.
.EXAMPLE
    .\Set-RongtaQueues.ps1 -Inventory
.EXAMPLE
    .\Set-RongtaQueues.ps1 -Config .\queues.local.json
.EXAMPLE
    .\Set-RongtaQueues.ps1 -Config .\queues.local.json -Apply
#>
[CmdletBinding(DefaultParameterSetName='Inventory', SupportsShouldProcess=$true)]
param(
    [Parameter(ParameterSetName='Inventory')]
    [switch] $Inventory,

    [Parameter(ParameterSetName='Configure', Mandatory=$true)]
    [string] $Config,

    [Parameter(ParameterSetName='Configure')]
    [ValidateNotNullOrEmpty()]
    [string] $DriverName = 'Generic / Text Only',

    [Parameter(ParameterSetName='Configure')]
    [switch] $Apply
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
$generic = $DriverName -eq 'Generic / Text Only'
$useWinPrint = $generic -or $DriverName -eq 'OpenRP Receipt 203'

function Get-RongtaState {
    # Project only the fields we use. In particular do not export SNMP communities,
    # security descriptors, document names, or unfiltered PnP device instances.
    [pscustomobject]@{
        Queues = @(Get-Printer -Full -ErrorAction Stop | Select-Object Name, DriverName, PortName, PrintProcessor, Datatype, PrinterStatus, JobCount)
        Ports = @(Get-PrinterPort -ErrorAction Stop | Select-Object Name, PortMonitor, PrinterHostAddress)
        Tcp = @(Get-CimInstance -ClassName Win32_TCPIPPrinterPort -ErrorAction Stop | Select-Object Name, HostAddress, Protocol, PortNumber, SNMPEnabled)
        Drivers = @(Get-PrinterDriver -ErrorAction Stop | Select-Object Name, PrinterEnvironment, Manufacturer, MajorVersion, DriverVersion)
    }
}

function Get-RongtaUsbHints {
    # USBPRINT instance names sometimes end in the port name. Treat it only as a
    # clue, never as authority to select an endpoint or bind a queue.
    $filter = "Present = TRUE AND (Service = 'usbprint' OR DeviceID LIKE 'USBPRINT%')"
    foreach ($device in (Get-CimInstance -ClassName Win32_PnPEntity -Filter $filter -ErrorAction Stop)) {
        $parts = $device.DeviceID -split '\\'
        if ($parts.Length -lt 3) { continue }
        # Windows PowerShell 5.1 can serialize an empty statement result
        # as an object. Assign an explicit null for devices with no hint.
        $hint = $null
        if ($parts[2] -match '&(USB[0-9]{3,})$') { $hint = [string]$Matches[1] }
        [pscustomobject]@{
            Bus = $parts[0]
            ModelId = $parts[1]
            PortHint = $hint
            Status = $device.Status
            ProblemCode = $device.ConfigManagerErrorCode
        }
    }
}

function Read-RongtaConfig([string] $Path) {
    $raw = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
    $doc = ConvertFrom-Json -InputObject $raw
    if ($raw -notmatch '^\s*\{' -or $doc -isnot [pscustomobject] -or
        $null -eq $doc.PSObject.Properties['queues'] -or
        $doc.queues -isnot [array] -or $doc.queues.Count -eq 0) {
        throw 'Expected an object with a nonempty queues array. See queues.example.json.'
    }
    $names = @{}
    $targets = @{}
    $keyCount = 1
    foreach ($entry in $doc.queues) {
        if ($entry -isnot [pscustomobject]) { throw 'Each queue must be a JSON object.' }
        $fields = $entry.PSObject.Properties
        foreach ($field in $fields) {
            $keyCount++
            if ($field.Name -notin 'name','usb','ip','alongside') { throw "Unknown queue field '$($field.Name)'." }
            if ($field.Value -isnot [string] -or [string]::IsNullOrWhiteSpace($field.Value) -or
                $field.Value -ne $field.Value.Trim() -or $field.Value -match '\p{Cc}') {
                throw "Expected a nonempty string without padding or controls for '$($field.Name)'."
            }
        }
        if (!$fields['name'] -or $entry.name -match '[/\\,?*\[\]]' -or $entry.name.Length -gt 220) {
            throw 'Choose a queue name of 1-220 characters without slashes, commas, or wildcards.'
        }
        $name = $entry.name
        if ($names.ContainsKey($name)) { throw "Duplicate queue name '$name'." }
        $names[$name] = $true
        if ([bool]$fields['usb'] -eq [bool]$fields['ip']) { throw "'$name' needs exactly one of usb or ip." }
        $ip = $null
        if ($fields['usb']) {
            $port = $entry.usb.ToUpperInvariant()
            if ($port -notmatch '^USB[0-9]{3,}$') { throw "Expected an existing Windows port like USB001 for '$name'." }
        } else {
            $ip = $entry.ip
            $address = $null
            if ($ip -notmatch '^[0-9]+(\.[0-9]+){3}$' -or
                ![Net.IPAddress]::TryParse($ip, [ref]$address) -or $address.ToString() -ne $ip -or
                $address.GetAddressBytes()[0] -in 0,127 -or $address.GetAddressBytes()[0] -ge 224) {
                throw "Expected a dotted decimal unicast IPv4 address for '$name'."
            }
            if ($Apply -and $ip -match '^(192\.0\.2|198\.51\.100|203\.0\.113)\.') {
                throw "Replace the example address '$ip' with the printer's verified IPv4 address before applying."
            }
            $port = "Rongta_${ip}_9100"
        }
        if ($targets.ContainsKey($port)) { throw "Duplicate destination '$port'. Use a different endpoint for each printer." }
        $targets[$port] = $true
        $old = $null
        if ($fields['alongside']) { $old = $entry.alongside }
        [pscustomobject]@{ Name = $name; Port = $port; IP = $ip; Alongside = $old }
    }
    # ConvertFrom-Json silently discards earlier identical keys. In this flat schema
    # every colon outside a quoted string must correspond to one recognized field.
    $unquoted = $raw -replace '"(?:[^"\\]|\\.)*"', ''
    if ([regex]::Matches($unquoted, ':').Count -ne $keyCount) {
        throw 'Duplicate JSON key, unexpected nesting, or unknown top-level field.'
    }
}

function Resolve-RongtaTcpPort($Target, $State) {
    $ip = $Target.IP
    $matchesByHost = @($State.Tcp | Where-Object { $_.HostAddress -eq $ip })
    $ports = @($State.Ports | Where-Object { $_.PrinterHostAddress -eq $ip })
    if ($matchesByHost.Count -eq 0) {
        if ($ports.Count -or @($State.Ports + $State.Tcp | Where-Object { $_.Name -eq $Target.Port }).Count) {
            throw "Port conflict or inconsistent TCP inventory for '$ip'. Check -Inventory."
        }
        return $Target.Port
    }
    if ($matchesByHost.Count -ne 1 -or $ports.Count -gt 1) {
        throw "Multiple TCP ports for '$ip'. Resolve this ambiguity in Windows first."
    }
    $tcp = $matchesByHost[0]
    if ($tcp.Protocol -ne 1 -or $tcp.PortNumber -ne 9100) {
        throw "The port '$($tcp.Name)' for '$ip' is not RAW 9100. Verify the printer and Windows port."
    }
    $bound = @($State.Ports | Where-Object { $_.Name -eq $tcp.Name })
    if ($bound.Count -ne 1 -or $tcp.Name -match ',' -or
        $bound[0].PortMonitor -notin 'TCPMON.DLL','Standard TCP/IP Port' -or
        ($bound[0].PrinterHostAddress -and $bound[0].PrinterHostAddress -ne $ip) -or
        ($ports.Count -and $ports[0].Name -ne $tcp.Name)) {
        throw "Inconsistent Standard TCP/IP port '$($tcp.Name)' for '$ip'. Check -Inventory."
    }
    return $tcp.Name
}

function Get-RongtaPlan($Targets, $State) {
    $present = @($State.Drivers | Where-Object { $_.Name -eq $DriverName }).Count -gt 0
    if (!$present -and !$generic) { throw "Install '$DriverName' first or omit -DriverName." }
    $used = @{}
    foreach ($target in $Targets) {
        $name = $target.Name
        $port = $target.Port
        if ($target.IP) { $port = Resolve-RongtaTcpPort $target $State }
        if ($used.ContainsKey($port)) { throw "Multiple queues resolve to '$port'." }
        $used[$port] = $true
        $found = @($State.Ports | Where-Object { $_.Name -eq $port })
        if (!$target.IP -and ($found.Count -ne 1 -or $found[0].PortMonitor -notin 'USBMON.DLL','USB Monitor')) {
            throw "No unique USB Monitor port '$port'. Connect the printer in USB printing mode and run -Inventory."
        }

        $same = @($State.Queues | Where-Object { $_.Name -eq $name })
        if ($same.Count -gt 0) {
            $q = $same[0]
            if ($same.Count -ne 1 -or !$found.Count -or !$present -or $q.PortName -ne $port -or
                $q.DriverName -ne $DriverName -or
                ($useWinPrint -and ($q.PrintProcessor -ne 'winprint' -or $q.Datatype -ne 'RAW'))) {
                throw "Queue '$name' already exists with a different binding, driver, or RAW configuration. Choose a new name."
            }
        }
        $other = @($State.Queues | Where-Object {
            $_.Name -ne $name -and ($_.PortName -split '\s*,\s*') -contains $port
        })
        if ($other.Count -or $target.Alongside) {
            if ($other.Count -ne 1 -or $other[0].Name -ne $target.Alongside -or
                $other[0].PortName -ne $port -or !$found.Count) {
                $owners = @($other | ForEach-Object { $_.Name }) -join ', '
                throw "Port '$port' ownership conflict. Other queues [$owners]. Check the physical device and see 'alongside' in windows/README.md."
            }
            if ($other[0].JobCount -ne 0) { throw "Wait for '$($other[0].Name)' to finish its jobs before sharing '$port'." }
        }
        [pscustomobject]@{
            Queue = $name
            Port = $port
            Address = $target.IP
            Driver = $DriverName
            Alongside = $target.Alongside
            DriverAction = if ($present) { 'Keep' } else { 'Install' }
            PortAction = if ($found.Count) { 'Keep' } else { 'Create' }
            QueueAction = if ($same.Count) { 'Keep' } else { 'Create' }
        }
    }
}

if (!(Get-Command Get-Printer -ErrorAction SilentlyContinue)) {
    throw 'Run on Windows with Windows PowerShell 5.1 and the PrintManagement module.'
}
if ($PSCmdlet.ParameterSetName -eq 'Inventory') {
    $state = Get-RongtaState
    foreach ($queue in $state.Queues) { $queue.PrinterStatus = [string]$queue.PrinterStatus }
    # Store 64-bit driver versions as text to preserve all digits in JSON readers.
    foreach ($driver in $state.Drivers) { $driver.DriverVersion = [string]$driver.DriverVersion }
    $usb = try { @(Get-RongtaUsbHints) } catch { Write-Warning "USB inventory unavailable. $($_.Exception.Message)" }
    $vendorPorts = @('RongtaUSB PORT:')
    foreach ($port in $state.Ports) {
        if ($port.PortMonitor -eq 'RongtaUSB Printer Monitor') { $vendorPorts += $port.Name }
    }
    $vendorQueues = foreach ($queue in $state.Queues) {
        if (($queue.PortName -split '\s*,\s*') | Where-Object { $_ -in $vendorPorts }) { $queue.Name }
    }
    [pscustomobject]@{
        WindowsVersion = [Environment]::OSVersion.Version.ToString()
        PowerShellVersion = $PSVersionTable.PSVersion.ToString()
        UsbHints = @($usb | Where-Object { $null -ne $_ })
        RongtaUsbMonitorQueues = @($vendorQueues | Where-Object { $null -ne $_ })
        Printing = $state
    } | ConvertTo-Json -Depth 5
    return
}

$targets = @(Read-RongtaConfig $Config)
$plan = @(Get-RongtaPlan $targets (Get-RongtaState))
$plan
if (!$useWinPrint) { Write-Warning 'An installed rendering driver may still load vendor components. Check Printing Preferences separately on each queue.' }
foreach ($row in $plan) {
    if ($row.Alongside) { Write-Warning "Keep '$($row.Alongside)' idle while using '$($row.Queue)' on '$($row.Port)'." }
}
if (!$Apply) { return }
if (!$PSCmdlet.ShouldProcess(($plan.Queue -join ', '), 'Provision missing Windows print resources')) { return }

# Re-read Windows after each change. Never repair or delete a mismatched object.
function Read-CurrentPlan {
    $now = @(Get-RongtaPlan $targets (Get-RongtaState))
    for ($i = 0; $i -lt $plan.Count; $i++) {
        $expected = $plan[$i]
        $actual = $now[$i]
        if ($expected.Port -ne $actual.Port -or
            ($expected.DriverAction -eq 'Keep' -and $actual.DriverAction -ne 'Keep') -or
            ($expected.PortAction -eq 'Keep' -and $actual.PortAction -ne 'Keep') -or
            ($expected.QueueAction -eq 'Keep' -and $actual.QueueAction -ne 'Keep')) {
            throw "Windows configuration changed for '$($expected.Queue)'. Inspect the queues and retry."
        }
    }
    $now
}

try {
    $current = @(Read-CurrentPlan)
    if ($current[0].DriverAction -eq 'Install') {
        Add-PrinterDriver -Name $DriverName -ErrorAction Stop
        Write-Host "Installed driver '$DriverName'."
        $current = @(Read-CurrentPlan)
    }
    if ($current[0].DriverAction -ne 'Keep') { throw "Windows did not register '$DriverName'." }
    for ($i = 0; $i -lt $current.Count; $i++) {
        $row = $current[$i]
        if ($row.PortAction -eq 'Create') {
            Add-PrinterPort -Name $row.Port -PrinterHostAddress $row.Address -PortNumber 9100 -ErrorAction Stop
            Write-Host "Created TCP port '$($row.Port)'."
            $current = @(Read-CurrentPlan)
            if ($current[$i].PortAction -ne 'Keep') { throw "Missing port '$($row.Port)' after provisioning." }
        }
    }
    for ($i = 0; $i -lt $current.Count; $i++) {
        $row = $current[$i]
        if ($row.PortAction -ne 'Keep') { throw "Missing port '$($row.Port)' after provisioning." }
        if ($row.QueueAction -eq 'Create') {
            $settings = @{ Name = $row.Queue; PortName = $row.Port; DriverName = $DriverName }
            if ($useWinPrint) { $settings.PrintProcessor = 'winprint'; $settings.Datatype = 'RAW' }
            Add-Printer @settings -ErrorAction Stop
            Write-Host "Created queue '$($row.Queue)'."
            $current = @(Read-CurrentPlan)
            if ($current[$i].QueueAction -ne 'Keep') { throw "Missing queue '$($row.Queue)' after provisioning." }
        }
    }
    foreach ($row in $current) {
        if ($row.QueueAction -ne 'Keep') { throw "Missing queue '$($row.Queue)' after provisioning." }
    }
    Write-Host 'Verified Windows queue bindings. No test jobs submitted.'
} catch {
    throw "Provisioning stopped. Earlier additions may remain. Run -Inventory before retrying. $($_.Exception.Message)"
}
