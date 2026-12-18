#requires -Version 5.1
<#
.SYNOPSIS
    Opt-in Windows RAW spooler test using two local TCP receivers.
.EXAMPLE
    .\tests\Test-SpoolerLoopback.ps1 -Run -Exe .\rongta.exe
.DESCRIPTION
    Use elevated Windows PowerShell on a disposable Windows worker with
    PrintManagement, a running Spooler, and Generic / Text Only installed.
    No printer, external address, driver installation, or queue name is needed.
    The test creates two uniquely named queues and Standard TCP/IP ports,
    compares each captured job to its own .prn, and cleans up in finally.
    The driver workflow can also pass -NativeCaptures to repeat its two
    verified GDI jobs using OpenRP Receipt 203 and compare them to FILE:.
    It submits RAW ESC/POS to those same queues between two GDI passes.
    This covers Windows queue routing and RAW bytes. USB and printer
    hardware need a separate physical test.
    Do not change printer configuration during the test. Terminating the host
    can leave temporary objects. A hung system print provider may block a
    Windows cmdlet, so also give the CI job an overall timeout.
#>
[CmdletBinding()]
param(
    [switch] $Run,
    [string] $Exe = "$PSScriptRoot\..\rongta.exe",
    [string] $NativeCaptures
)

if (!$Run) {
    Write-Host 'Skipped. Pass -Run on an elevated Windows test worker to create temporary loopback queues.'
    return
}
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
if ($env:OS -ne 'Windows_NT') { throw 'This test requires Windows.' }
$principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
if (!$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Use an elevated Windows PowerShell session.'
}
$driver = 'Generic / Text Only'
if ($NativeCaptures) {
    if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted') { throw 'Use the disposable native driver workflow.' }
    $driver = 'OpenRP Receipt 203'
    Add-Type -AssemblyName System.Printing, ReachFramework
    Add-Type -Path "$PSScriptRoot\..\driver\Preferences.cs"
}
if ((Get-Service -Name Spooler).Status -ne 'Running') { throw 'The Spooler service is stopped.' }
if (!(Get-PrinterDriver -Name $driver -ErrorAction SilentlyContinue)) { throw "Install $driver on the test worker first." }
$program = Get-Item -LiteralPath $Exe
if ($program.PSIsContainer -or $program.Extension -ne '.exe') { throw 'Expected the built rongta.exe.' }
$tag = 'RongtaProof-' + [guid]::NewGuid().ToString('N').Substring(0,16)
Write-Host "Temporary resources use prefix $tag"

function Assert-TestPort($Endpoint, [switch]$PassThru) {
    $port = Get-PrinterPort -Name $Endpoint.Port
    $tcp = @(Get-CimInstance -ClassName Win32_TCPIPPrinterPort -Filter "Name='$($Endpoint.Port)'" -OperationTimeoutSec 5)
    if ($tcp.Count -ne 1 -or $tcp[0].HostAddress -ne '127.0.0.1' -or
        $tcp[0].Protocol -ne 1 -or $tcp[0].PortNumber -ne $Endpoint.Number -or
        $port.PortMonitor -notin 'TCPMON.DLL', 'Standard TCP/IP Port') {
        throw "Unexpected binding for $($Endpoint.Port)."
    }
    if ($PassThru) { return $tcp[0] }
}

function Get-TestQueue($Endpoint, $ExpectedPort = $Endpoint.Port) {
    $q = Get-Printer -Full -Name $Endpoint.Queue
    if ($q.Comment -ne $tag -or $q.PortName -ne $ExpectedPort -or $q.DriverName -ne $driver) {
        throw "Ownership or binding changed for $($Endpoint.Queue)."
    }
    $q
}

function Get-LoopbackMode($Endpoint, [bool]$Initialize) {
    $lane = $Endpoint.Lane
    # Only set the test user's preferences once. The final GDI pass must
    # inherit the same settings after the intervening raw jobs.
    $server = [System.Printing.LocalPrintServer]::new()
    try {
        if ($Initialize) {
            $path = Join-Path $NativeCaptures "user-$lane.xml"
            $stream = [IO.File]::OpenRead($path)
            $q = $server.GetPrintQueue($Endpoint.Queue)
            try {
                $q.UserPrintTicket = [System.Printing.PrintTicket]::new($stream)
                $q.Commit()
            } finally { $stream.Dispose(); $q.Dispose() }
        }
        $q = $server.GetPrintQueue($Endpoint.Queue)
        try { $ticket = $q.UserPrintTicket }
        finally { $q.Dispose() }
    } finally { $server.Dispose() }
    $converter = [System.Printing.Interop.PrintTicketConverter]::new($Endpoint.Queue, 1)
    try {
        $mode = $converter.ConvertPrintTicketToDevMode($ticket, [System.Printing.Interop.BaseDevModeType]::PrinterDefault)
        return ,$mode
    } finally { $converter.Dispose() }
}

function Receive-TestBytes($Endpoint, [byte[]]$Buffer) {
    # Keep both listeners live at once. A status probe can open a socket
    # and close it without sending any data.
    if ($Endpoint.Listener.Pending()) {
        if ($Endpoint.Clients.Count -ge 16) { throw 'Too many loopback connections.' }
        $client = $Endpoint.Listener.AcceptTcpClient()
        $Endpoint.Clients.Add($client)
        $client.ReceiveTimeout = 1000
    }
    foreach ($client in $Endpoint.Clients.ToArray()) {
        # Available stays zero on EOF. Read a pending FIN as well as data
        # so TCPMON can finish the job and release the queue.
        if (!$client.Client.Poll(0, [Net.Sockets.SelectMode]::SelectRead)) { continue }
        $n = $client.GetStream().Read($Buffer, 0, $Buffer.Length)
        if ($n -eq 0) {
            $client.Close()
            [void]$Endpoint.Clients.Remove($client)
            continue
        }
        if ($Endpoint.Sender -and $Endpoint.Sender -ne $client) {
            throw "Multiple payload connections on $($Endpoint.Queue)."
        }
        $Endpoint.Sender = $client
        if ($Endpoint.Data.Length + $n -gt 65536) { throw 'Unexpectedly large loopback job.' }
        $Endpoint.Data.Write($Buffer, 0, $n)
    }
}

$endpoints = @()
$child = $null
$render = $null
$cleanupErrors = @()
$work = New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) $tag)
$output = Join-Path $work.FullName 'tickets'
try {
    foreach ($lane in 'A', 'B') {
        $ep = [pscustomobject]@{
            Lane = $lane
            Queue = "$tag-$lane"
            Port = "$tag-Port-$lane"
            PortCreated = $false
            QueueCreated = $false
            Listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
            Number = 0
            Clients = [Collections.Generic.List[Net.Sockets.TcpClient]]::new()
            Sender = $null
            FinishedSending = $false
            Data = [IO.MemoryStream]::new()
            Expected = $null
        }
        $endpoints += $ep
        $ep.Listener.ExclusiveAddressUse = $true
        $ep.Listener.Start()
        $ep.Number = $ep.Listener.LocalEndpoint.Port
        Add-PrinterPort -Name $ep.Port -PrinterHostAddress '127.0.0.1' -PortNumber $ep.Number -ErrorAction Stop
        $ep.PortCreated = $true
        Assert-TestPort $ep
        Add-Printer -Name $ep.Queue -PortName $ep.Port -DriverName $driver -Comment $tag -PrintProcessor winprint -Datatype RAW -ErrorAction Stop
        $ep.QueueCreated = $true
    }
    $passes = if ($NativeCaptures) { 'GDI','RAW','GDI-again' } else { 'RAW' }
    foreach ($pass in $passes) {
        Write-Host "Testing $pass using $driver on the same two queues."
        $render = $null
        foreach ($ep in $endpoints) {
            $ep.Data.SetLength(0)
            $ep.Data.Position = 0
            $ep.Expected = $null
            $ep.Sender = $null
            $ep.FinishedSending = $false
            Assert-TestPort $ep
            $q = Get-TestQueue $ep
            if ($q.PrintProcessor -ne 'winprint' -or $q.Datatype -ne 'RAW' -or $q.JobCount -ne 0) {
                throw "Expected an idle RAW queue for $($ep.Lane)."
            }
        }
        if ($pass -ne 'RAW') {
            $a, $b = $endpoints
            $a.Expected = [IO.File]::ReadAllBytes((Join-Path $NativeCaptures 'user-A-two-pages.prn'))
            $b.Expected = [IO.File]::ReadAllBytes((Join-Path $NativeCaptures 'user-B.prn'))
            $modeA = Get-LoopbackMode $a ($pass -eq 'GDI')
            $modeB = Get-LoopbackMode $b ($pass -eq 'GDI')
            foreach ($ep in $endpoints) {
                Assert-TestPort $ep
                $null = Get-TestQueue $ep
            }
            $render = [OpenRP.Capture]::RenderPair($a.Queue, $modeA, $b.Queue, $modeB)
        } else {
            $start = [Diagnostics.ProcessStartInfo]::new()
            $start.FileName = $program.FullName
            $start.WorkingDirectory = $work.FullName
            $start.UseShellExecute = $false
            $start.Arguments = "proof -a $($endpoints[0].Queue) -b $($endpoints[1].Queue) -send -out tickets"
            if ($NativeCaptures) {
                # Both queues have nonzero feed settings. A also has a cutter.
                # No finishing at all must be added to these application bytes.
                $start.Arguments += ' -feed 0 -cut none'
            }
            $child = [Diagnostics.Process]::Start($start)
        }
        $clock = [Diagnostics.Stopwatch]::StartNew()
        $buffer = [byte[]]::new(16384)
        $settled = $null
        $passed = $false
        while ($clock.Elapsed.TotalSeconds -lt 45) {
            foreach ($ep in $endpoints) { Receive-TestBytes $ep $buffer }
            if (($child -and $child.HasExited) -or ($render -and $render.IsCompleted)) {
                if ($render) { [void]$render.GetAwaiter().GetResult() }
                if ($child -and $child.ExitCode -ne 0) { throw "Proof exited with code $($child.ExitCode)." }
                $complete = $true
                foreach ($ep in $endpoints) {
                    if ($null -eq $ep.Expected) {
                        $ep.Expected = [IO.File]::ReadAllBytes((Join-Path $output "$($ep.Lane).prn"))
                        if (!$ep.Expected.Length) { throw 'Empty reference job.' }
                    }
                    if ($ep.Data.Length -gt $ep.Expected.Length) { throw "Extra bytes on $($ep.Queue)." }
                    if ($ep.Data.Length -lt $ep.Expected.Length) { $complete = $false }
                }
                if ($complete) {
                    if ($null -eq $settled) { $settled = $clock.ElapsedMilliseconds }
                    # Drain delayed bytes before declaring the streams equal.
                    if ($clock.ElapsedMilliseconds - $settled -ge 750) {
                        foreach ($ep in $endpoints) {
                            # Signal that the receiver has no status reply. Keep
                            # reading until the spooler closes its end too.
                            if (!$ep.FinishedSending -and $ep.Clients.Contains($ep.Sender)) {
                                $ep.Sender.Client.Shutdown([Net.Sockets.SocketShutdown]::Send)
                                $ep.FinishedSending = $true
                            }
                        }
                        $busy = @($endpoints | Where-Object { (Get-TestQueue $_).JobCount -ne 0 })
                        $open = @($endpoints | Where-Object { $_.Clients.Contains($_.Sender) })
                        if (!$busy.Count -and !$open.Count) { $passed = $true; break }
                    }
                }
            }
            Start-Sleep -Milliseconds 30
        }
        if (!$passed) { throw "Timed out. Bytes received: A=$($endpoints[0].Data.Length), B=$($endpoints[1].Data.Length)." }
        if ([Convert]::ToBase64String($endpoints[0].Expected) -ceq [Convert]::ToBase64String($endpoints[1].Expected)) {
            throw 'The proof did not generate distinct lane payloads.'
        }
        foreach ($ep in $endpoints) {
            Receive-TestBytes $ep $buffer
            if ([Convert]::ToBase64String($ep.Expected) -cne [Convert]::ToBase64String($ep.Data.ToArray())) {
                throw "Byte mismatch on $($ep.Queue)."
            }
            Write-Host "$pass $($ep.Lane) matched all $($ep.Data.Length) bytes on loopback port $($ep.Number)."
        }
        if ($child) { $child.Dispose(); $child = $null }
    }
} finally {
    if ($child) {
        try {
            if (!$child.HasExited) { $child.Kill(); [void]$child.WaitForExit(3000) }
        } catch { $cleanupErrors += $_.Exception.Message }
        $child.Dispose()
    }
    # Detach each idle test printer before removing its TCP port. Removing
    # the queue first can leave a pending deletion inside the port monitor.
    # Never change other queues or remove a port with an owner.
    $restarted = $false
    foreach ($ep in $endpoints) {
        foreach ($client in $ep.Clients) { $client.Close() }
        $ep.Listener.Stop()
        $ep.Data.Dispose()
        $expectedPort = $ep.Port
        try {
            if ($ep.QueueCreated) {
                $q = Get-TestQueue $ep
                if ($q.JobCount -eq 0) {
                    Set-Printer -Name $ep.Queue -PortName 'FILE:' -ErrorAction Stop
                    $expectedPort = 'FILE:'
                    $null = Get-TestQueue $ep $expectedPort
                } else {
                    # A failed test can still have an outstanding job.
                    Remove-Printer -Name $ep.Queue -Confirm:$false -ErrorAction Stop
                    $ep.QueueCreated = $false
                }
            }
            if ($ep.PortCreated) {
                $wait = [Diagnostics.Stopwatch]::StartNew()
                while ($true) {
                    $tcp = Assert-TestPort $ep -PassThru
                    $owners = @(Get-Printer -ErrorAction Stop | Where-Object {
                        ($_.PortName -split '\s*,\s*') -contains $ep.Port
                    })
                    if ($owners.Count) { throw "Port $($ep.Port) is still assigned. Leaving it alone." }
                    try {
                        if ($wait.Elapsed.TotalSeconds -lt 3) {
                            Remove-PrinterPort -Name $ep.Port -Confirm:$false -ErrorAction Stop
                        } else {
                            Remove-CimInstance -InputObject $tcp -OperationTimeoutSec 5 -Confirm:$false -ErrorAction Stop
                        }
                        break
                    } catch {
                        if ($wait.Elapsed.TotalSeconds -ge 20) { throw }
                        # Only refresh a dedicated GitHub VM's idle spooler,
                        # never the print service on a local test machine.
                        if (!$restarted -and $wait.Elapsed.TotalSeconds -gt 5 -and
                            $env:GITHUB_ACTIONS -eq 'true' -and $env:RUNNER_ENVIRONMENT -eq 'github-hosted' -and
                            !(Get-Printer | Where-Object { $_.JobCount -ne 0 })) {
                            Write-Host "Refreshing idle hosted spooler after $($_.Exception.Message)"
                            Restart-Service -Name Spooler -ErrorAction Stop
                            $restarted = $true
                        }
                        Start-Sleep -Milliseconds 750
                    }
                }
            }
        } catch { $cleanupErrors += "Line $($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" }
        try {
            if ($ep.QueueCreated) {
                $null = Get-TestQueue $ep $expectedPort
                Remove-Printer -Name $ep.Queue -Confirm:$false -ErrorAction Stop
            }
            if ((Get-Printer -ErrorAction Stop | Where-Object { $_.Name -eq $ep.Queue }) -or
                (Get-PrinterPort -ErrorAction Stop | Where-Object { $_.Name -eq $ep.Port })) {
                throw "Temporary queue or port still present for $($ep.Lane)."
            }
            Write-Host "Verified cleanup for $($ep.Lane)."
        } catch { $cleanupErrors += "Line $($_.InvocationInfo.ScriptLineNumber) $($_.Exception.Message)" }
    }
    try {
        if ([IO.Directory]::Exists($output)) {
            foreach ($file in 'A.prn', 'B.prn', 'A.png', 'B.png') { [IO.File]::Delete((Join-Path $output $file)) }
            [IO.Directory]::Delete($output)
        }
        [IO.Directory]::Delete($work.FullName)
    } catch { $cleanupErrors += $_.Exception.Message }
    if ($cleanupErrors.Count) { Write-Warning ("Check resources under $tag. " + ($cleanupErrors -join ' | ')) }
}
if ($cleanupErrors.Count) { throw 'Loopback cleanup failed.' }
