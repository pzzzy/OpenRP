# OpenRP Receipt 203

This experimental x64 Windows minidriver gives **graphical** print jobs native paper, halftone, feed and cutter choices. The driver consists of two original text files. [OpenRP.inf](package/OpenRP.inf) uses Microsoft's inbox [Unidrv core](https://learn.microsoft.com/en-us/windows-hardware/drivers/print/package-aware-print-drivers-that-share-files). [OpenRP.gpd](package/OpenRP.gpd) describes the print head, options and commands. The package contains no vendor DLL, port monitor, USB device binding or configuration service.

**For Printer Bot's Thermal printer (ESC/POS) mode, use the [queue setup](../windows/README.md) directly.** RAW receipts already contain the bitmap and finishing commands. They bypass these settings. The minidriver is for an application's Windows driver/GDI print path.

## Scope and limits

- This is unsigned development source. There is no trusted catalog in this repository. Installation, UI behavior, rendered output and hardware behavior are unverified. Windows protected print mode [blocks third-party drivers](https://learn.microsoft.com/en-us/windows/modern-print/windows-protected-print-mode/windows-protected-print-mode). Keep that protection in place on machines that require it.
- Target an x64 Windows 10 or 11 lab installation permitting legacy v3 printing. Microsoft is [phasing out servicing for v3 and v4](https://learn.microsoft.com/en-us/windows-hardware/drivers/print/end-of-servicing-plan-for-third-party-printer-drivers-on-windows). This is a path to test existing ESC/POS printers, with no IPP or Mopria claim.
- Reference hardware is the [Rongta RP332](https://www.rongtatech.com/rp332-3inch-thermal-receipt-printer_p15.html), 203 dpi, 576 or 384 dots per row. Verify the printer model, emulation and roll guides before choosing a size. The driver has no device readback. It never changes firmware or saved printer configuration.
- Portrait forms have fixed lengths, including trailing whitespace. Sizes are nominal at about 8 dots/mm. Pick a short form for short receipts. Use RAW printing for content-dependent lengths.

| Printing Preferences | Effect to verify |
|---|---|
| 80 × 50, **80 × 100** or 80 × 200 mm | 576 × 400, 800 or 1,600 dots |
| 58 × 100 mm | 384 × 800 dots, for printers already set up for narrow rolls |
| Halftone pattern | **Automatic**, 4 × 4 or 8 × 8 [GDI halftoning](https://learn.microsoft.com/en-us/windows-hardware/drivers/print/gdi-supplied-halftoning) for gray content |
| Extra feed at end of job | **None**, 80 or 160 vertical motion units via ESC J |
| Cutter at end of job | **No cut** or advance to the cutter and request a partial cut via GS V 66 0 |

Bold indicates defaults. Set preferences independently on each named queue under **Printing preferences → Advanced** in the classic printer UI. Applications may override or cache them. The cut shape depends on the mechanism. The cut includes its own advance and comes after any extra feed. The [RP80 command reference](https://forum.sambapos.com/uploads/default/original/3X/e/7/e72c4636329d5a4b4a81fcc0606a720029f6541e.pdf) is family guidance. A file capture establishes what Windows sent. Check physical results separately for each firmware version.

## Validate the package

From the repository root, run the portable source and byte-stream tests with Go. On Windows run the second command with the x64 Windows Driver Kit tools on PATH or pass paths with `-GpdCheck` and `-InfVerif`. Neither step installs a printer.

```powershell
go test ./driver
.\driver\Test-Minidriver.ps1
```

The Go tests cover 24 form/feed/cut combinations using modeled raster data and the project's independent [decoder](../escpos/receipt.go). The WDK script uses absolute paths, checks for six visible features and displays the parser log. Inspect the log for diagnostics even on a zero exit code.

Observed with [WDK 10.0.26100.6584](https://www.nuget.org/packages/Microsoft.Windows.WDK.x64/10.0.26100.6584) tools under Wine on macOS:

- GPDCheck parsed the description. `-x -j -da` listed InputBin, Resolution, PaperSize, Halftone, TailFeed and Cutter with zero flags. `-x -dh` found no hidden features.
- [InfVerif](https://learn.microsoft.com/en-us/windows-hardware/drivers/devtest/infverif) `/h` returned valid, with warning 2083 that the print-specific `PrinterPackageInstallation.amd64` section is unreferenced. The section declares the [core dependency](https://learn.microsoft.com/en-us/windows-hardware/drivers/print/using-core-drivers).
- The separate `/w` Windows Driver check **fails with 1322**. The v3 package uses [printer directory 66000](https://learn.microsoft.com/en-us/windows-hardware/drivers/print/printer-dirids) and does not meet DIRID 13 package isolation. Passing `/h` alone confers no signature or Windows certification.

For a Windows lab build, stage only the INF and GPD in a fresh directory. This example targets Windows 11 24H2 x64. Check [Inf2Cat OS identifiers](https://learn.microsoft.com/en-us/windows-hardware/drivers/devtest/inf2cat) for other builds.

```powershell
$stage = Join-Path $env:TEMP ("OpenRP-" + [guid]::NewGuid())
New-Item -ItemType Directory -Path $stage -ErrorAction Stop
Copy-Item .\driver\package\OpenRP.inf, .\driver\package\OpenRP.gpd -Destination $stage -ErrorAction Stop
Inf2Cat.exe "/driver:$stage" /os:10_GE_X64 /verbose
if ($LASTEXITCODE -ne 0) { throw "Catalog build failed" }
```

The result is an **unsigned** catalog. Use the lab's approved driver-signing process and verify trust on the target before installation. Preserve the signed files byte-for-byte. Never disable signature enforcement. Catalog generation and signing have not been tested here.

## Capture before using paper

1. Only with a trusted package, use **Add printer → Add manually → Add a local printer with manual settings**. Choose the existing **FILE:** port, then **Have Disk** and the staged INF. Select **OpenRP Receipt 203**, name the unshared queue **OpenRP Capture**, and skip the wizard test page.
2. Check the default form and finishing choices. From an interactive Windows PowerShell window, run the probe below. Save the prompted file as `default.prn` in your working directory. The probe checks the exact queue name, local type, driver and FILE: port. Keep these unchanged during capture.
3. Use the CLI to inspect the capture offline. The example assumes `rongta.exe` in the current directory. Use `.\dist\rongta.exe` for a source build. Choose a fresh output directory for each run.

```powershell
.\driver\Capture-Probe.ps1
.\rongta.exe inspect -file .\default.prn -out .\default-preview
```

Expect **576 × 800 dots**, feed 0 and cut none. Open `default-preview\receipt.png`. The page should be white with two thin, uneven black bars near the top left, an eight-step dark-to-light gray wedge across the middle of the test pattern and a black block below on the right. At pixel scale, the first stripe should start at x=32, y=32 and be two dots wide.

4. Change one setting per run. For 80 × 50 expect 576 × 400. For 80 extra feed expect feed 80. For partial cut expect exactly one final `1D 56 42 00`. Compare the gray wedge using 4 × 4 and 8 × 8. Capture two pages from a GDI application and check that the raster height doubles while feed and cut occur just once. If bytes, geometry or markers differ, stop before hardware and retain the synthetic capture and preferences for diagnosis.
5. After successful captures, add **two new queues** with that installed driver on distinct verified Windows USB and Standard TCP/IP RAW 9100 ports. The [queue script](../windows/README.md) accepts `-DriverName 'OpenRP Receipt 203'`. Use different form lengths on A and B with cutting off, print distinct page labels, then swap lengths and repeat. Test cutter support separately. Restore prior preferences or remove only the new test queues after draining their jobs.

## Why these bytes

Unidrv provides the [standard width and height variables](https://learn.microsoft.com/en-us/windows-hardware/drivers/print/standard-variables) and [little-endian word formatting](https://learn.microsoft.com/en-us/windows-hardware/drivers/print/command-string-argument-types). Each [GS v 0](https://download4.epson.biz/sec_pubs/pos/reference_en/escpos/gs_lv_0.html) block uses stride in **bytes** and height in **rows**. [Raster attributes](https://learn.microsoft.com/en-us/windows-hardware/drivers/print/raster-data-emission-attributes) request full horizontal rows including blank areas, with a 1,728-byte payload limit equivalent to 24 wide or 36 narrow rows. The image command advances the paper. Cursor and form feed commands are empty. [JOB_FINISH ordering](https://learn.microsoft.com/en-us/windows-hardware/drivers/print/command-execution-order) places optional feed before the [cut request](https://download4.epson.biz/sec_pubs/pos/reference_en/escpos/gs_cv.html).
