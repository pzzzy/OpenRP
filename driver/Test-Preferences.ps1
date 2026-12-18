#requires -Version 5.1
<#
.SYNOPSIS
    Capture native driver output from two disposable local OpenRP queues on FILE:.
.DESCRIPTION
    Run from Windows PowerShell in a disposable Windows lab. This test only
    uses unshared FILE: queues. Keep queues unchanged throughout the test.
    -TestUserDefaults also writes and restores each test queue's effective
    preferences for the current user. Use only on disposable queues.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string] $QueueA,
    [Parameter(Mandatory)][string] $QueueB,
    [Parameter(Mandatory)][string] $OutputDirectory,
    [Parameter(Mandatory)][string] $Exe,
    [switch] $TestUserDefaults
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
Add-Type -AssemblyName System.Printing, ReachFramework, System.Drawing

function Assert-FileQueue([string]$Name) {
    if ($Name -notmatch '^[A-Za-z0-9][A-Za-z0-9 ._-]{0,127}$') { throw 'Expected a local queue.' }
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

# Assemble a delta from the option names advertised by this driver's
# PrintCapabilities. Let Windows validate it and build its private DEVMODE.
function New-Settings($Queue, [xml]$Capabilities, $Options) {
    $delta = [xml]::new()
    $root = $Capabilities.DocumentElement
    $ticket = $delta.CreateElement($root.Prefix, 'PrintTicket', $root.NamespaceURI)
    $null = $delta.AppendChild($ticket)
    foreach ($a in $root.Attributes) {
        if ($a.Name -eq 'version' -or $a.Name -like 'xmlns*') {
            $null = $ticket.Attributes.Append($delta.ImportNode($a, $true))
        }
    }
    $features = $root.SelectNodes("*[local-name()='Feature']")
    foreach ($key in $Options.Keys) {
        $choice = $Options[$key]
        $f = @($features | Where-Object { $_.GetAttribute('name') -match ":(Job|Page|Document)?$key$" })
        if ($f.Count -ne 1) { throw "Expected exactly one $key feature." }
        $optionsInFeature = $f[0].SelectNodes("*[local-name()='Option']")
        $option = @($optionsInFeature | Where-Object { $_.GetAttribute('name') -match ":$choice$" })
        if ($option.Count -ne 1) { throw "Expected exactly one $key option named $choice." }
        $feature = $ticket.AppendChild($delta.ImportNode($f[0], $false))
        $selected = $feature.AppendChild($delta.ImportNode($option[0], $false))
        $selected.RemoveAttribute('constrained')
        foreach ($size in $option[0].SelectNodes("*[local-name()='ScoredProperty']")) {
            $null = $selected.AppendChild($delta.ImportNode($size, $true))
        }
    }
    $stream = [IO.MemoryStream]::new()
    try {
        $delta.Save($stream)
        $stream.Position = 0
        $requested = [System.Printing.PrintTicket]::new($stream)
    } finally { $stream.Dispose() }
    $validated = $Queue.MergeAndValidatePrintTicket($Queue.DefaultPrintTicket, $requested)
    $result = [xml]::new()
    $result.Load($validated.ValidatedPrintTicket.GetXmlStream())
    foreach ($key in $Options.Keys) {
        $actual = @($result.DocumentElement.SelectNodes("*[local-name()='Feature']") |
            Where-Object { $_.GetAttribute('name') -match ":(Job|Page|Document)?$key$" } |
            ForEach-Object { $_.SelectSingleNode("*[local-name()='Option']").GetAttribute('name') })
        if ($actual.Count -ne 1 -or $actual[0] -notmatch ":$($Options[$key])$") {
            Show-Features $result
            throw "Windows did not accept $key = $($Options[$key])"
        }
    }
    $validated.ValidatedPrintTicket
}

function Save-Capture($Name, $Tag, $Width, $Rows, $Feed, $Cut, [byte[]]$DevMode = $null, $Pages = 1) {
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
    $preview = Join-Path $dir $Tag
    $line = & $program inspect -file $prn -out $preview
    if ($LASTEXITCODE -ne 0) {
        $length = [Math]::Min($bytes.Length, 32)
        Write-Host "$Tag $($bytes.Length) bytes, first $([BitConverter]::ToString($bytes,0,$length)), last $([BitConverter]::ToString($bytes,($bytes.Length-$length),$length))"
        throw "Invalid output for $Tag"
    }
    Write-Host $line
    if ($line -notmatch " $($Width)x$($Rows * $Pages) dots .* feed $Feed +cut $Cut ") {
        throw "Expected $($Width)x$($Rows * $Pages), feed $Feed, cut $Cut on $Tag."
    }
    # Check bit order, page order, origins and polarity against the independent PNG.
    $image = [Drawing.Bitmap]::new((Join-Path $preview 'receipt.png'))
    try {
        for ($p = 0; $p -lt $Pages; $p++) {
            $y = $p * $Rows
            $x = 272 - 64 * $p
            foreach ($point in @(@(31,32,255),@(32,31,255),@(32,32,0),@(33,95,0),@(34,32,255),@(32,96,255),
                    @(128,32,0),@($x,288,0),@(($x+47),319,0),@(($x+48),319,255),@(0,($Rows-1),255))) {
                if ($image.GetPixel($point[0], $y + $point[1]).R -ne $point[2]) {
                    throw "Unexpected pixel on $Tag page $p at ($($point[0]), $($point[1]))."
                }
            }
        }
    } finally { $image.Dispose() }
    (Get-FileHash -LiteralPath (Join-Path $preview 'receipt.png')).Hash
}

function Invoke-Matrix($Queue, [xml]$Capabilities) {
    $converter = [System.Printing.Interop.PrintTicketConverter]::new($Queue.Name, 1)
    try {
        $num = 0
        Add-Type -Path "$PSScriptRoot\Dialog.cs" -ReferencedAssemblies System.Drawing
        $forms = [ordered]@{ Roll80x100 = 576,800; Roll80x50 = 576,400; Roll80x200 = 576,1600; Roll58x100 = 384,800 }
        $feeds = [ordered]@{ None = 0; Short = 80; Long = 160 }
        foreach ($form in $forms.Keys) {
            $width, $rows = $forms[$form]
            $images = @{}
            foreach ($ht in 'HT_PATSIZE_AUTO', 'HT_PATSIZE_4x4', 'HT_PATSIZE_8x8') {
                foreach ($feed in $feeds.Keys) {
                    foreach ($cut in 'None', 'Partial') {
                        $settings = @{ MediaSize = $form; TailFeed = $feed; Cutter = $cut }
                        $ticket = New-Settings $Queue $Capabilities $settings
                        $mode = $converter.ConvertPrintTicketToDevMode($ticket, [System.Printing.Interop.BaseDevModeType]::PrinterDefault)
                        if ($ht -ne 'HT_PATSIZE_AUTO') {
                            # Select the classic driver control against this
                            # job's DEVMODE, without changing queue defaults.
                            $mode = [OpenRP.Dialog]::SelectHalftone($Queue.Name, $mode, $ht)
                        }
                        $tag = "$form-$ht-$feed-$cut"
                        $hash = Save-Capture $Queue.Name $tag $width $rows $feeds[$feed] $cut $mode
                        if ($images.ContainsKey($ht) -and $images[$ht] -ne $hash) {
                            throw "Finishing choices changed the image on $tag."
                        }
                        $images[$ht] = $hash
                        $num++
                    }
                }
            }
            if ($images.HT_PATSIZE_4x4 -eq $images.HT_PATSIZE_8x8) {
                throw "No halftone difference visible for $form."
            }
        }
        Write-Host "Verified $num Windows print settings combinations on real GDI output."
    } finally { $converter.Dispose() }
}

function Test-QueueDefaults {
    $restore = @{}
    try {
        foreach ($name in $QueueA, $QueueB) {
            Assert-FileQueue $name
            $q = $server.GetPrintQueue($name)
            try {
                $old = $q.UserPrintTicket
                if (!$old) { $old = $q.DefaultPrintTicket }
                $options = if ($name -eq $QueueA) {
                    @{ MediaSize = 'Roll80x50'; TailFeed = 'Short'; Cutter = 'Partial' }
                } else {
                    @{ MediaSize = 'Roll58x100'; TailFeed = 'Long'; Cutter = 'None' }
                }
                $q.UserPrintTicket = New-Settings $q $caps[$name] $options
                $restore[$name] = $old
                $q.Commit()
            } finally { $q.Dispose() }
        }
        # Reopen only after both commits. Reading back in the opposite order
        # catches two queues inadvertently sharing a single preferences state.
        foreach ($name in $QueueB, $QueueA) {
            Assert-FileQueue $name
            $q = $server.GetPrintQueue($name)
            $converter = [System.Printing.Interop.PrintTicketConverter]::new($name, 1)
            try {
                $mode = $converter.ConvertPrintTicketToDevMode($q.UserPrintTicket, [System.Printing.Interop.BaseDevModeType]::PrinterDefault)
                # A separate application reads the user's defaults itself,
                # without receiving our PrintTicket or private DEVMODE.
                $side = if ($name -eq $QueueA) { 'A' } else { 'B' }
                $file = [IO.File]::Open("$dir\user-$side.xml", 'CreateNew')
                try { $q.UserPrintTicket.SaveTo($file) }
                finally { $file.Dispose() }
                & "$PSScriptRoot\Capture-Probe.ps1" -Queue $name -OutputFile "$dir\app-$side.prn"
                if ($name -eq $QueueA) {
                    $null = Save-Capture $name 'user-A-two-pages' 576 400 80 partial $mode 2
                } else {
                    $null = Save-Capture $name 'user-B' 384 800 160 none $mode
                }
            } finally { $converter.Dispose(); $q.Dispose() }
        }
    } finally {
        $errorsRestoring = @()
        foreach ($name in $restore.Keys) {
            try {
                Assert-FileQueue $name
                $q = $server.GetPrintQueue($name)
                try { $q.UserPrintTicket = $restore[$name]; $q.Commit() }
                finally { $q.Dispose() }
            } catch { $errorsRestoring += $_.Exception.Message }
        }
        if ($errorsRestoring.Count) { throw "Failed restoring preferences. $($errorsRestoring -join ' ')" }
    }
    Write-Host 'Both saved queue preferences produced their own expected receipts. Original selections restored.'
}

Assert-FileQueue $QueueA
Assert-FileQueue $QueueB
$null = Save-Capture $QueueA 'default' 576 800 0 none
$null = Save-Capture $QueueB 'two-pages' 576 800 0 none $null 2
$caps = @{}
$server = [System.Printing.LocalPrintServer]::new()
try {
    foreach ($name in $QueueA,$QueueB) {
        $q = $server.GetPrintQueue($name)
        try {
            $cap = [xml]::new()
            try { $cap.Load($q.GetPrintCapabilitiesAsXml()) }
            catch {
                Write-Warning 'Retrying PrintCapabilities with the default ticket.'
                $cap.Load($q.GetPrintCapabilitiesAsXml($q.DefaultPrintTicket))
            }
            Write-Host "Windows capabilities on $name"
            Show-Features $cap
            $caps[$name] = $cap
            $cap.Save((Join-Path $dir "$name-capabilities.xml"))
            $defaults = [xml]::new()
            $defaults.Load($q.DefaultPrintTicket.GetXmlStream())
            Write-Host "Windows default ticket on $name"
            Show-Features $defaults
            $defaults.Save((Join-Path $dir "$name-default.xml"))
        } finally { $q.Dispose() }
    }
    $primary = $server.GetPrintQueue($QueueA)
    try { Invoke-Matrix $primary $caps[$QueueA] }
    finally { $primary.Dispose() }
    if ($TestUserDefaults) { Test-QueueDefaults }
} finally { $server.Dispose() }
