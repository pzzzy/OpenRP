#requires -Version 5.1
# Exercise the installed GUI's controller against Windows TCPMON on the
# disposable worker. No test queue or printer setting is modified here.
[CmdletBinding()]
param()
Set-StrictMode -Version 3
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or
    $env:RUNNER_OS -ne 'Windows' -or $PSVersionTable.PSEdition -ne 'Desktop') {
    throw 'Use the hosted Windows field kit workflow.'
}
$root = Join-Path $env:ProgramFiles 'OpenRP Test'
$controller = Join-Path $root 'Control.ps1'
$shell = Join-Path $PSHOME 'powershell.exe'
. "$root\Queues.ps1"

function Read-Response([string]$Output) {
    $payload = @($Output -split '\r?\n' | Where-Object { $_ -cmatch '^OPENRP \{' })
    if ($payload.Count -ne 1 -or $payload[0] -match '127\.0\.0\.|OpenRP-[0-9a-f]{32}|\\\\|<psf:') {
        throw 'Expected a single response with no network addresses, private port names, paths or print XML.'
    }
    $payload[0].Substring(7) | ConvertFrom-Json
}

function Assert-ReceiptSnapshot {
    $lines = & $shell -NoLogo -NonInteractive -NoProfile -File $controller -Action Snapshot
    if ($LASTEXITCODE) { throw "Snapshot failed ($LASTEXITCODE)." }
    $snapshot = Read-Response ($lines -join [Environment]::NewLine)
    if (!$snapshot.windows -or $snapshot.spooler -ne 'Running' -or $snapshot.queues.Count -ne 3) {
        throw 'Missing Windows, Spooler or queue details.'
    }
    foreach ($slot in 'Preview','A','B') {
        $q = $snapshot.queues | Where-Object { $_.slot -eq $slot }
        $expected = if ($slot -eq 'Preview') { 'FILE' } else { 'TCP' }
        if (!$q.verified -or $q.port -ne $expected -or $q.jobs -ne 0 -or !$q.settings -or
            $q.settings.media -ne 'Roll80x100' -or $q.settings.feed -ne 'None' -or $q.settings.cut -ne 'None') {
            throw "Missing or unexpected default preferences for $slot. $($q | ConvertTo-Json -Compress)"
        }
    }
    Write-Host "Verified Windows build $($snapshot.windows), Spooler and preferences for three idle queues."
}

function Start-Receipt($Endpoint) {
    $q = Get-KitQueue -Slot $Endpoint.Slot
    $tcp = @(Get-CimInstance Win32_TCPIPPrinterPort -OperationTimeoutSec 5 | Where-Object { $_.Name -eq $q.PortName })
    if ($tcp.Count -ne 1 -or $tcp[0].HostAddress -ne $Endpoint.Address -or
        $tcp[0].Protocol -ne 1 -or $tcp[0].PortNumber -ne 9100 -or $q.JobCount) {
        throw 'Refused a destination other than an idle, owned loopback queue.'
    }
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = $shell
    $start.Arguments = '-NoLogo -NonInteractive -NoProfile -File "' + $controller + '" -Action ' + $Endpoint.Mode + ' -Slot ' + $Endpoint.Slot
    $start.UseShellExecute = $false
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $Endpoint.Child = [Diagnostics.Process]::Start($start)
    $Endpoint.Output = $Endpoint.Child.StandardOutput.ReadToEndAsync()
    $Endpoint.Errors = $Endpoint.Child.StandardError.ReadToEndAsync()
}

function Receive-Receipt($Endpoint, [byte[]]$Buffer) {
    # TCPMON can make extra connections for status checks. Only one
    # connection per endpoint may carry a receipt.
    if ($Endpoint.Listener.Pending()) {
        if ($Endpoint.Clients.Count -gt 8) { throw 'Unexpected number of status probes.' }
        $Endpoint.Clients.Add($Endpoint.Listener.AcceptTcpClient())
    }
    foreach ($client in $Endpoint.Clients.ToArray()) {
        if (!$client.Client.Poll(0, [Net.Sockets.SelectMode]::SelectRead)) { continue }
        $n = $client.GetStream().Read($Buffer, 0, $Buffer.Length)
        if (!$n) {
            $client.Close()
            [void]$Endpoint.Clients.Remove($client)
            continue
        }
        if ($Endpoint.Sender -and $Endpoint.Sender -ne $client) { throw 'More than one job received.' }
        if (($n + $Endpoint.Data.Length) -gt 65536) { throw 'Unexpected receipt length.' }
        $Endpoint.Sender = $client
        $Endpoint.Data.Write($Buffer, 0, $n)
        $Endpoint.Idle.Restart()
    }
}

function Assert-Receipt($Endpoint) {
    $result = Read-Response $Endpoint.Output.Result
    if ($result.slot -cne $Endpoint.Slot -or $result.mode -cne $Endpoint.Mode -or $result.run -cnotmatch '\A[0-9A-F]{6}\z') {
        throw 'Incorrect test receipt identification.'
    }
    # PrintDocument.Print() has no return value. Only RAW returns a job ID.
    if ($Endpoint.Mode -eq 'RAW') {
        if ([long]$result.job -le 0) { throw 'Missing RAW spool job ID.' }
        $expected = ' 384x276 dots .* feed 80 +cut none '
    } else {
        if ($null -ne $result.job) { throw 'Unexpected GDI job ID.' }
        $expected = ' 576x800 dots .* feed 0 +cut none '
    }
    $prn = Join-Path $work ($Endpoint.Slot + '.prn')
    $decoded = Join-Path $work $Endpoint.Slot
    [IO.File]::WriteAllBytes($prn, $Endpoint.Data.ToArray())
    $report = & "$root\rongta.exe" inspect -file $prn -out $decoded
    if ($LASTEXITCODE -or $report -notmatch $expected) { throw "Unexpected stream for $($Endpoint.Mode). $report" }
    $image = [Drawing.Bitmap]::new("$decoded\receipt.png")
    try {
        # White margins, black badge and the 40 mm ruler.
        foreach ($point in @(@(8,8,255),@(19,19,0),@(127,19,255),@(150,210,0),@(360,210,255))) {
            if ($image.GetPixel($point[0],$point[1]).R -ne $point[2]) { throw "Unexpected mark in $($Endpoint.Mode)." }
        }
    } finally { $image.Dispose() }
    Write-Host "$($result.slot) $($result.mode) $($result.run) $($result.job) verified. $report"
}

Add-Type -AssemblyName System.Drawing
Assert-ReceiptSnapshot
$work = Join-Path $env:RUNNER_TEMP ('OpenRP-Receipts-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -Path $work -ItemType Directory
$endpoints = @()
try {
    foreach ($slot in 'A','B') {
        $address = if ($slot -eq 'A') { '127.0.0.1' } else { '127.0.0.2' }
        $ep = [pscustomobject]@{
            Slot = $slot; Address = $address; Mode = if ($slot -eq 'A') { 'GDI' } else { 'RAW' }
            Listener = [Net.Sockets.TcpListener]::new([ipaddress]$address, 9100)
            Clients = [Collections.Generic.List[Net.Sockets.TcpClient]]::new()
            Data = [IO.MemoryStream]::new(); Sender = $null; Idle = [Diagnostics.Stopwatch]::new()
            Child = $null; Output = $null; Errors = $null; SentFin = $false
        }
        $endpoints += $ep
        $ep.Listener.ExclusiveAddressUse = $true
        $ep.Listener.Start()
    }
    foreach ($ep in $endpoints) { Start-Receipt $ep }
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $buffer = [byte[]]::new(16384)
    do {
        $complete = $true
        foreach ($ep in $endpoints) {
            Receive-Receipt $ep $buffer
            if (!$ep.Child.HasExited) { $complete = $false; continue }
            if ($ep.Child.ExitCode) { throw "$($ep.Mode) failed ($($ep.Child.ExitCode)). $($ep.Errors.Result)" }
            if (!$ep.Sender -or $ep.Idle.ElapsedMilliseconds -lt 750) { $complete = $false; continue }
            if ($ep.Clients.Contains($ep.Sender)) {
                if (!$ep.SentFin) {
                    $ep.Sender.Client.Shutdown([Net.Sockets.SocketShutdown]::Send)
                    $ep.SentFin = $true
                }
                $complete = $false
            }
        }
        if ($timer.Elapsed.TotalSeconds -gt 60) {
            throw "Loopback timeout. Received $($endpoints[0].Data.Length) and $($endpoints[1].Data.Length) bytes."
        }
        Start-Sleep -Milliseconds 30
    } until ($complete)
    foreach ($ep in $endpoints) { Assert-Receipt $ep }
    Assert-ReceiptSnapshot
} finally {
    foreach ($ep in $endpoints) {
        foreach ($client in $ep.Clients) { $client.Close() }
        $ep.Listener.Stop()
        $ep.Data.Dispose()
        if ($ep.Child) {
            if (!$ep.Child.HasExited) { $ep.Child.Kill() }
            $ep.Child.Dispose()
        }
    }
    Remove-Item -LiteralPath $work -Recurse -Force
}
