#requires -Version 5.1
<#
.SYNOPSIS
    Capture native driver output from two disposable local OpenRP queues on FILE:.
.DESCRIPTION
    Run from Windows PowerShell in a disposable Windows lab. This test only
    uses FILE: queues. Keep queues unchanged throughout the test.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string] $QueueA,
    [Parameter(Mandatory)][string] $QueueB,
    [Parameter(Mandatory)][string] $OutputDirectory,
    [Parameter(Mandatory)][string] $Exe
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSEdition -ne 'Desktop') { throw 'Use Windows PowerShell 5.1.' }
if ($QueueA -eq $QueueB) { throw 'Use two different queues.' }
$program = (Get-Item -LiteralPath $Exe).FullName
if ($program -notmatch '\.exe$') { throw 'Expected rongta.exe' }
$dir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDirectory)
if ($dir -notmatch '^[A-Za-z]:\\' -or (Test-Path -LiteralPath $dir)) { throw 'Choose a new local output directory.' }
$null = New-Item -ItemType Directory -Path $dir
Add-Type -Path "$PSScriptRoot\Preferences.cs"
Add-Type -AssemblyName System.Printing, ReachFramework

function Assert-FileQueue([string]$Name) {
    if ($Name -match '[,\\/]' -or [string]::IsNullOrWhiteSpace($Name)) { throw 'Expected a local queue.' }
    $q = @(Get-Printer | Where-Object { $_.Name -ceq $Name })
    if ($q.Count -ne 1 -or $q[0].PortName -ne 'FILE:' -or $q[0].DriverName -ne 'OpenRP Receipt 203' -or
        $q[0].Type -ne 'Local' -or $q[0].Shared) { throw "Expected a local unshared OpenRP FILE: queue '$Name'." }
}

function Show-Features([xml]$Xml) {
    foreach ($f in $Xml.DocumentElement.SelectNodes("*[local-name()='Feature']")) {
        $options = foreach ($o in $f.SelectNodes("*[local-name()='Option']")) { $o.GetAttribute('name') }
        Write-Host ('  {0} = {1}' -f $f.GetAttribute('name'), ($options -join ', '))
    }
}

function Save-Capture($Name, $Tag, [byte[]]$DevMode = $null, $Pages = 1) {
    $prn = Join-Path $dir "$Tag.prn"
    if (Test-Path -LiteralPath $prn) { throw "Capture exists for $Tag" }
    Write-Host "Rendering $Tag"
    Assert-FileQueue $Name
    [OpenRP.Capture]::Render($Name, $prn, $DevMode, $Pages)
    $timer = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        try {
            if (([IO.File]::Exists($prn)) -and (Get-Printer -Name $Name).JobCount -eq 0) {
                $bytes = [IO.File]::ReadAllBytes($prn)
                if ($bytes.Length -gt 0) { break }
            }
        } catch [IO.IOException] {}
        if ($timer.Elapsed.TotalSeconds -gt 30) { throw "Timed out waiting for $Tag" }
        Start-Sleep -Milliseconds 150
    }
    $length = [Math]::Min($bytes.Length, 32)
    Write-Host "$Tag $($bytes.Length) bytes, first $([BitConverter]::ToString($bytes,0,$length)), last $([BitConverter]::ToString($bytes,($bytes.Length-$length),$length))"
    & $program inspect -file $prn -out (Join-Path $dir $Tag)
    if ($LASTEXITCODE -ne 0) { throw "Invalid output for $Tag" }
}

Assert-FileQueue $QueueA
Assert-FileQueue $QueueB
$server = [System.Printing.LocalPrintServer]::new()
try {
    foreach ($name in $QueueA,$QueueB) {
        $q = $server.GetPrintQueue($name)
        try {
            $cap = [xml]::new()
            $cap.Load($q.GetPrintCapabilitiesAsXml())
            Write-Host "Windows capabilities on $name"
            Show-Features $cap
            $cap.Save((Join-Path $dir "$name-capabilities.xml"))
            $defaults = [xml]::new()
            $defaults.Load($q.DefaultPrintTicket.GetXmlStream())
            Write-Host "Windows default ticket on $name"
            Show-Features $defaults
            $defaults.Save((Join-Path $dir "$name-default.xml"))
        } finally { $q.Dispose() }
    }
} finally { $server.Dispose() }

Save-Capture $QueueA 'default'
Save-Capture $QueueB 'two-pages' $null 2
