#requires -Version 5.1
# Standalone checks. The script under test inherits these in-memory stand-ins
# even on Windows. No printer, driver store, or administrative rights needed.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3.0
$tool = Join-Path $PSScriptRoot 'Set-RongtaQueues.ps1'
$example = Join-Path $PSScriptRoot 'queues.example.json'
$configPath = [IO.Path]::GetTempFileName()
$sample = (Get-Content $example -Raw).Replace('192.0.2.42', '192.168.1.42')
$checks = 0
$nativeDriver = 'OpenRP Receipt 203'

function Reset-PrintFixture {
    $script:fixture = @{
        Queues = @()
        Ports = @([pscustomobject]@{ Name = 'USB001'; PortMonitor = 'USBMON.DLL' })
        Drivers = @()
        Tcp = @()
        Writes = @()
        Simulate = ''
    }
    Set-Content -LiteralPath $configPath -Value $sample -Encoding utf8
}
function Get-Printer([switch] $Full) { $fixture.Queues }
function Get-PrinterPort { $fixture.Ports }
function Get-PrinterDriver { $fixture.Drivers }
function Get-CimInstance($ClassName, $Filter) {
    switch ($ClassName) {
        'Win32_TCPIPPrinterPort' { $fixture.Tcp }
        'Win32_PnPEntity' {
            [pscustomobject]@{ DeviceID = 'USBPRINT\Receipt\private123&USB001'; Status = 'OK'; ConfigManagerErrorCode = 0 }
            [pscustomobject]@{ DeviceID = 'USB\VID_1234&PID_5678\private456'; Status = 'OK'; ConfigManagerErrorCode = 0 }
        }
        default { throw "Unexpected query $ClassName" }
    }
}
function Add-PrinterDriver($Name) {
    $fixture.Writes += 'driver'
    $fixture.Drivers += [pscustomobject]@{ Name = $Name }
}
function Add-PrinterPort($Name, $PrinterHostAddress, $PortNumber) {
    $fixture.Writes += 'port'
    $fixture.Ports += [pscustomobject]@{ Name = $Name; PortMonitor = 'TCPMON.DLL'; PrinterHostAddress = $PrinterHostAddress }
    $fixture.Tcp += [pscustomobject]@{
        Name = $Name; HostAddress = $PrinterHostAddress; Protocol = 1; PortNumber = $PortNumber
        SNMPEnabled = $false; SNMPCommunity = 'private789'
    }
    if ($fixture.Simulate -eq 'misconfigured') { $fixture.Tcp[-1].Protocol = 2 }
}
function Add-Printer($Name, $PortName, $DriverName, $PrintProcessor, $Datatype) {
    $fixture.Writes += "queue $Name"
    if ($fixture.Simulate -eq 'second fails' -and $Name -eq 'Rongta LAN') { throw 'test failure' }
    if ($fixture.Simulate -eq 'silent failure') { return }
    $fixture.Queues += [pscustomobject]@{
        Name = $Name; PortName = $PortName; DriverName = $DriverName
        PrintProcessor = $PrintProcessor; Datatype = $Datatype; JobCount = 0
    }
}
function Assert-Rongta($Condition, $Message) {
    if (!$Condition) { throw "Failed check - $Message" }
    $script:checks++
}
function Assert-RongtaReject($Pattern, [scriptblock] $Case, [switch] $Partial) {
    $before = $fixture.Writes.Count
    $failure = ''
    try { $null = & $Case } catch { $failure = $_.Exception.Message }
    Assert-Rongta ($failure -match $Pattern) "Expected '$Pattern', got '$failure'"
    if (!$Partial) { Assert-Rongta ($fixture.Writes.Count -eq $before) 'Preflight must complete before writing' }
}
function Invoke-RongtaApply { & $tool -Config $configPath -Apply }

function Test-RongtaWizard {
    # Copy only the scripts to an isolated kit. An empty placeholder and alias
    # capture the CLI arguments, so no real executable can receive a print job.
    $kit = Join-Path ([IO.Path]::GetTempPath()) ("Rongta mock " + [guid]::NewGuid())
    $folder = Join-Path $kit 'windows'
    $helper = Join-Path $folder 'Start-RongtaTest.ps1'
    $saved = Join-Path $folder 'queues.local.json'
    $nativeSaved = Join-Path $folder 'queues.native.local.json'
    $exe = Join-Path $kit 'rongta.exe'
    function Out-Host { process { } }
    function Read-Host($Prompt) {
        if (!$answers.Count) { throw "Unexpected question $Prompt" }
        if ($fixture.Simulate -eq 'driver disappears' -and $Prompt -like 'Type PREVIEW*') {
            $fixture.Drivers = @($fixture.Drivers | Where-Object { $_.Name -ne $nativeDriver })
        }
        $answers.Dequeue()
    }
    function Invoke-FakeRongta {
        $fixture.Proof = @($args)
        Set-Variable LASTEXITCODE -Value 0 -Scope 1
    }
    function Invoke-PairMenu {
        param([switch] $Native)
        $answers = [Collections.Queue]::new()
        foreach ($reply in $args) { $answers.Enqueue($reply) }
        $fixture.Proof = @()
        $messages = @(& $helper -Native:$Native 6>&1)
        $fixture.Menu = $messages -join [Environment]::NewLine
        Assert-Rongta ($answers.Count -eq 0) 'all menu answers consumed'
    }
    $null = New-Item -ItemType Directory -Path $folder
    try {
        Copy-Item -LiteralPath $tool -Destination $folder
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'Start-RongtaTest.ps1') -Destination $helper
        $null = New-Item -ItemType File -Path $exe
        Set-Alias -Name $exe -Value Invoke-FakeRongta
        Reset-PrintFixture
        Invoke-PairMenu ''
        Assert-RongtaReject 'Duplicate destination' { Invoke-PairMenu '1' '' '1' '' }
        Invoke-PairMenu '1' '' 'N' '192.168.1.42' '' ''
        Assert-Rongta (!(Test-Path -LiteralPath $saved)) 'discard plan without saving'
        Assert-Rongta (@(Get-ChildItem $folder -Filter '*.tmp').Count -eq 0) 'no leftovers'
        Invoke-PairMenu '1' '' 'N' '192.168.1.42' '' 'SAVE'
        $original = Get-Content -LiteralPath $saved -Raw
        $parsed = ConvertFrom-Json $original
        Assert-Rongta ($parsed.queues[0].usb -eq 'USB001' -and $parsed.queues[1].ip -eq '192.168.1.42') 'save chosen endpoints'
        Invoke-PairMenu ''
        Invoke-PairMenu 'USE'
        Assert-Rongta ($fixture.Writes.Count -eq 0 -and !$fixture.Proof.Count) 'menu never provisions or prints on setup'
        Assert-Rongta ($fixture.Menu.Contains('.\windows\Set-RongtaQueues.ps1 -Config .\windows\queues.local.json -Apply')) 'standard apply command unchanged'
        $null = & $tool -Config $saved -Apply
        Invoke-PairMenu 'USE' 'yes'
        Assert-Rongta (!$fixture.Proof.Count) 'no implicit print'
        Invoke-PairMenu 'USE' 'PREVIEW'
        $preview = $fixture.Proof
        Assert-Rongta ($preview.Count -eq 7 -and ($preview[0..5] -join '|') -eq 'proof|-a|Rongta A|-b|Rongta B|-out') 'exact queue names and no send in preview'
        Invoke-PairMenu 'USE' 'PRINT'
        Assert-Rongta ($fixture.Proof.Count -eq 8 -and $fixture.Proof[-1] -eq '-send' -and $fixture.Proof[6] -ne $preview[6]) 'opt-in send with unique directory'
        Assert-Rongta ((Get-Content -LiteralPath $saved -Raw) -ceq $original) 'existing config preserved'
        Remove-Item -LiteralPath $saved
        Invoke-PairMenu '2' 'Other' 'ALONGSIDE' '1' 'Rongta A' 'SAVE'
        $other = Get-Content -LiteralPath $saved -Raw | ConvertFrom-Json
        Assert-Rongta ($other.queues[0].ip -eq '192.168.1.42' -and $other.queues[0].alongside -eq 'Rongta B') 'explicit sharing of existing LAN port'

        # Model an upgrade while both old queues and the previous plan still exist.
        $standard = Get-Content -LiteralPath $saved -Raw
        $before = ConvertTo-Json -InputObject $fixture.Queues
        Assert-RongtaReject 'Install .*OpenRP.* first' { Invoke-PairMenu -Native }
        Assert-Rongta (!(Test-Path -LiteralPath $nativeSaved)) 'missing native driver blocks setup'
        Add-PrinterDriver $nativeDriver
        $count = $fixture.Writes.Count
        Invoke-PairMenu -Native '1' '' 'ALONGSIDE' '2' '' 'ALONGSIDE' 'SAVE'
        Assert-Rongta ($fixture.Menu.Contains(".\windows\Set-RongtaQueues.ps1 -Config .\windows\queues.native.local.json -DriverName 'OpenRP Receipt 203' -Apply")) 'native apply command'
        Assert-Rongta ($fixture.Menu.Contains('.\windows\Start-RongtaTest.ps1 -Native')) 'native resume command'
        $pair = Get-Content -LiteralPath $nativeSaved -Raw | ConvertFrom-Json
        Assert-Rongta (($pair.queues.name -join ',') -eq 'OpenRP A,OpenRP B' -and ($pair.queues.alongside -join ',') -eq 'Rongta A,Rongta B') 'native names and sharing consent'
        Assert-Rongta ((Get-Content -LiteralPath $saved -Raw) -ceq $standard) 'native wizard leaves standard plan alone'
        Invoke-PairMenu -Native 'USE'
        Assert-Rongta ($fixture.Writes.Count -eq $count -and !$fixture.Proof.Count) 'native menu only plans'
        $null = & $tool -Config $nativeSaved -DriverName $nativeDriver -Apply
        Assert-Rongta ((ConvertTo-Json -InputObject $fixture.Queues[0..1]) -ceq $before) 'native apply leaves existing queues alone'
        Invoke-PairMenu -Native 'USE' 'PREVIEW'
        Assert-Rongta ($fixture.Proof.Count -eq 7 -and ($fixture.Proof[0..5] -join '|') -eq 'proof|-a|OpenRP A|-b|OpenRP B|-out') 'native preview without send'
        Invoke-PairMenu -Native 'USE' 'PRINT'
        Assert-Rongta ($fixture.Menu.Contains('PRINT sends a RAW') -and $fixture.Proof[-1] -eq '-send') 'explicit native RAW proof'
        $fixture.Simulate = 'driver disappears'
        Assert-RongtaReject 'Install .*OpenRP.* first' { Invoke-PairMenu -Native 'USE' 'PRINT' }
        Assert-Rongta (!$fixture.Proof.Count) 'preflight loss of native driver blocks send'
    } finally {
        Remove-Item -LiteralPath $kit -Recurse -Force
    }
}

try {
    Reset-PrintFixture
    $plan = @(& $tool -Config $example)
    Assert-Rongta ($plan.Count -eq 2 -and $plan[1].PortAction -eq 'Create') 'plan the example'
    $null = & $tool -Config $configPath -Apply -WhatIf
    Assert-Rongta ($fixture.Writes.Count -eq 0) 'read-only planning and WhatIf'
    Assert-RongtaReject 'example address' { & $tool -Config $example -Apply }
    Assert-RongtaReject 'Install .* first' { & $tool -Config $configPath -DriverName 'Missing' -Apply }

    $null = Invoke-RongtaApply
    Assert-Rongta (($fixture.Writes -join ';') -eq 'driver;port;queue Rongta USB;queue Rongta LAN') 'one driver, two queues'
    Assert-Rongta ($fixture.Queues[0].PortName -eq 'USB001' -and $fixture.Queues[1].PortName -eq $fixture.Tcp[0].Name) 'distinct paths'
    Assert-Rongta ($fixture.Tcp[0].PortNumber -eq 9100 -and $fixture.Tcp[0].HostAddress -eq '192.168.1.42') 'TCP destination'
    Assert-Rongta ($fixture.Queues[0].PrintProcessor -eq 'winprint' -and $fixture.Queues[0].Datatype -eq 'RAW') 'byte stream defaults'
    $json = & $tool
    $inventory = ConvertFrom-Json $json
    Assert-Rongta ($json -notmatch 'private' -and $inventory.Printing.Queues.Count -eq 2) 'projected inventory'
    $hints = ConvertTo-Json -InputObject $inventory.UsbHints -Compress
    Assert-Rongta ($inventory.UsbHints[0].PortHint -eq 'USB001' -and $null -eq $inventory.UsbHints[1].PortHint) "port hint isolation ($hints)"
    $null = Invoke-RongtaApply
    Assert-Rongta ($fixture.Writes.Count -eq 4) 'idempotent second run'

    $fixture.Queues[0].Datatype = 'TEXT'
    Assert-RongtaReject 'already exists' { Invoke-RongtaApply }
    $fixture.Queues[0].Datatype = 'RAW'
    $fixture.Queues[1].PortName = 'USB099'
    Assert-RongtaReject 'already exists' { Invoke-RongtaApply }
    $fixture.Queues = @()
    $fixture.Tcp[0].Protocol = 2
    Assert-RongtaReject 'RAW 9100' { Invoke-RongtaApply }
    $fixture.Tcp[0].Protocol = 1
    $fixture.Tcp[0].PortNumber = 515
    Assert-RongtaReject 'RAW 9100' { Invoke-RongtaApply }
    $fixture.Tcp[0].PortNumber = 9100
    Add-PrinterPort 'second' '192.168.1.42' 9100
    Assert-RongtaReject 'Multiple TCP ports' { Invoke-RongtaApply }

    Reset-PrintFixture
    $fixture.Ports += [pscustomobject]@{ Name = 'SpecialPort'; PortMonitor = 'RongtaUSB Printer Monitor' }
    Add-Printer 'Stock A' 'RongtaUSB PORT:' 'Vendor'
    Add-Printer 'Stock B' 'SpecialPort' 'Vendor'
    Add-Printer 'Queue C' 'USB001' 'Vendor'
    $report = & $tool -Inventory | ConvertFrom-Json
    Assert-Rongta (($report.RongtaUsbMonitorQueues -join ',') -eq 'Stock A,Stock B') 'flag known vendor monitor and port'

    Reset-PrintFixture
    $fixture.Ports += [pscustomobject]@{ Name = 'USB002'; PortMonitor = 'USBMON.DLL' }
    Set-Content -LiteralPath $configPath -Value ($sample.Replace('"ip": "192.168.1.42"', '"usb": "USB002"'))
    $null = Invoke-RongtaApply
    Assert-Rongta (($fixture.Queues.PortName -join ',') -eq 'USB001,USB002') 'two USB printers'
    Reset-PrintFixture
    Set-Content -LiteralPath $configPath -Value ($sample.Replace('"usb": "USB001"', '"ip": "192.168.1.43"'))
    $null = Invoke-RongtaApply
    Assert-Rongta (($fixture.Queues.PortName -join ',') -eq 'Rongta_192.168.1.43_9100,Rongta_192.168.1.42_9100') 'two LAN printers'

    Reset-PrintFixture
    foreach ($bad in @(
        @($sample.Replace('Rongta LAN','rongta USB'), 'Duplicate queue'),
        @($sample.Replace('"ip": "192.168.1.42"','"usb": "usb001"'), 'Duplicate destination'),
        @($sample.Replace('"ip":','"usb":"USB003","ip":'), 'exactly one'),
        @($sample.Replace('"ip":','"ip":"192.168.1.8","ip":'), 'Duplicate JSON'),
        @($sample.Replace('"ip":','"typo":'), 'Unknown queue field'),
        @($sample.Replace('Rongta USB','*'), 'queue name'),
        @($sample.Replace('192.168.1.42','192.168.01.42'), 'IPv4'),
        @($sample.Replace('192.168.1.42','127.0.0.1'), 'IPv4'),
        @($sample.Replace('192.168.1.42','224.1.1.1'), 'IPv4'),
        @($sample.Replace('USB001','USB002'), 'USB Monitor'),
        @('{"queues":[]}', 'nonempty'),
        @('{"queues":[null]}', 'JSON object')
    )) {
        Set-Content -LiteralPath $configPath -Value $bad[0]
        Assert-RongtaReject $bad[1] { Invoke-RongtaApply }
    }

    Reset-PrintFixture
    $fixture.Ports[0].PortMonitor = 'vendor.dll'
    Assert-RongtaReject 'USB Monitor' { Invoke-RongtaApply }
    $fixture.Ports[0].PortMonitor = 'USB Monitor'
    $fixture.Ports += [pscustomobject]@{ Name = 'Rongta_192.168.1.42_9100'; PortMonitor = 'Local Port' }
    Assert-RongtaReject 'Port conflict' { Invoke-RongtaApply }

    Reset-PrintFixture
    Add-Printer 'Original' 'USB001' 'Vendor'
    Assert-RongtaReject 'ownership conflict' { Invoke-RongtaApply }
    Set-Content -LiteralPath $configPath -Value ($sample.Replace('"usb":','"alongside":"Original","usb":'))
    $fixture.Queues[0].PortName = 'USB002, USB001'
    Assert-RongtaReject 'ownership conflict' { Invoke-RongtaApply }
    $fixture.Queues[0].PortName = 'USB001'
    $fixture.Queues[0].JobCount = 1
    Assert-RongtaReject 'finish its jobs' { Invoke-RongtaApply }
    $fixture.Queues[0].JobCount = 0
    Add-PrinterDriver 'Renderer'
    Add-PrinterPort 'existingPort' '192.168.1.42' 9100
    $null = & $tool -Config $configPath -DriverName 'Renderer' -Apply
    Assert-Rongta ($fixture.Queues[0].DriverName -eq 'Vendor' -and $fixture.Queues[1].DriverName -eq 'Renderer') 'preserve original'
    Assert-Rongta ($fixture.Queues[2].PortName -eq 'existingPort' -and !$fixture.Queues[2].PrintProcessor) 'reuse compatible port and renderer defaults'

    Reset-PrintFixture
    $fixture.Simulate = 'misconfigured'
    Assert-RongtaReject 'RAW 9100' { Invoke-RongtaApply } -Partial
    Assert-Rongta ($fixture.Queues.Count -eq 0) 'verify new ports before binding'
    Reset-PrintFixture
    $fixture.Simulate = 'silent failure'
    Assert-RongtaReject 'Missing queue' { Invoke-RongtaApply } -Partial
    Reset-PrintFixture
    $fixture.Simulate = 'second fails'
    Assert-RongtaReject 'test failure' { Invoke-RongtaApply } -Partial
    $fixture.Simulate = ''
    $null = Invoke-RongtaApply
    Assert-Rongta ($fixture.Queues.Count -eq 2 -and $fixture.Writes.Count -eq 5) 'retry a partial application'
    Reset-PrintFixture
    Assert-RongtaReject 'Install .*OpenRP.* first' { & $tool -Config $configPath -DriverName $nativeDriver }
    Assert-RongtaReject 'Install .*OpenRP.* first' { & $tool -Config $configPath -DriverName $nativeDriver -Apply }
    Add-PrinterDriver $nativeDriver
    $plan = @(& $tool -Config $configPath -DriverName $nativeDriver)
    Assert-Rongta ($plan.Count -eq 2 -and !($plan | Where-Object { $_.Driver -ne $nativeDriver -or $_.DriverAction -ne 'Keep' })) 'plan native queues with installed driver'
    $null = & $tool -Config $configPath -DriverName $nativeDriver -Apply
    Assert-Rongta ($fixture.Queues.Count -eq 2 -and !($fixture.Queues | Where-Object {
        $_.DriverName -ne $nativeDriver -or $_.PrintProcessor -ne 'winprint' -or $_.Datatype -ne 'RAW'
    })) 'native queue processor and datatype'
    $null = & $tool -Config $configPath -DriverName $nativeDriver -Apply
    Assert-Rongta ($fixture.Writes.Count -eq 4) 'native apply idempotent'
    $fixture.Queues[0].Datatype = 'TEXT'
    Assert-RongtaReject 'already exists' { & $tool -Config $configPath -DriverName $nativeDriver -Apply }
    $fixture.Queues[0].Datatype = 'RAW'
    $fixture.Queues[1].PrintProcessor = 'Vendor'
    Assert-RongtaReject 'already exists' { & $tool -Config $configPath -DriverName $nativeDriver -Apply }
    Test-RongtaWizard
    Write-Host "Passed $checks queue checks using mocked Windows cmdlets."
} finally {
    Remove-Item -LiteralPath $configPath -ErrorAction SilentlyContinue
}
