# OpenRP Receipt 203

This x64 Windows minidriver gives **graphical** print jobs native paper, halftone, feed and cutter choices. The driver consists of two original text files. [OpenRP.inf](package/OpenRP.inf) uses Microsoft's inbox [Unidrv core](https://learn.microsoft.com/en-us/windows-hardware/drivers/print/package-aware-print-drivers-that-share-files). [OpenRP.gpd](package/OpenRP.gpd) describes the print head, options and commands. The package contains no vendor DLL, port monitor, USB device binding or configuration service.

**For Printer Bot's Thermal printer (ESC/POS) mode, use the [queue setup](../windows/README.md) directly.** RAW receipts already contain the bitmap and finishing commands. They bypass these settings. The minidriver is for an application's Windows driver/GDI print path.

![Windows Advanced Options showing the current paper, halftone, feed and cutter settings](advanced.png)

This screenshot comes from Windows opening the registered driver's native preferences on a local test queue. The classic dialog puts the controls under **Printing preferences → Advanced**. The top-level Paper/Quality tab contains the paper source. Some applications show their own reduced print dialog until you choose the system dialog.

## Scope and limits

- The unsigned preview needs a trusted catalog signature before installation. The separate [OpenRP Test app](../field/README.md) supplies a self-signed catalog and automatic cleanup for a dedicated test PC. Installation and rendering have been tested on a disposable Windows Server 2025 x64 worker with a lab-signed copy. Physical output and Windows client editions remain unverified. Windows protected print mode [blocks third-party drivers](https://learn.microsoft.com/en-us/windows/modern-print/windows-protected-print-mode/windows-protected-print-mode). Keep that protection in place on machines that require it.
- Target an x64 Windows 10 or 11 lab installation permitting legacy v3 printing. Microsoft is [phasing out servicing for v3 and v4](https://learn.microsoft.com/en-us/windows-hardware/drivers/print/end-of-servicing-plan-for-third-party-printer-drivers-on-windows). This is a path to test existing ESC/POS printers, with no IPP or Mopria claim.
- Reference hardware is the [Rongta RP332](https://www.rongtatech.com/rp332-3inch-thermal-receipt-printer_p15.html), 203 dpi, 576 or 384 dots per row. Verify the printer model, emulation and roll guides before choosing a size. The driver has no device readback. It never changes firmware or saved printer configuration.
- Portrait forms have fixed lengths, including trailing whitespace. Sizes are nominal at about 8 dots/mm. Pick a short form for short receipts. Use RAW printing for content-dependent lengths.

| Printing Preferences | Expected output |
|---|---|
| 80 × 50, **80 × 100** or 80 × 200 mm | 576 × 400, 800 or 1,600 dots |
| 58 × 100 mm | 384 × 800 dots, for printers already set up for narrow rolls |
| Halftone pattern | **Automatic**, 4 × 4 or 8 × 8 [GDI halftoning](https://learn.microsoft.com/en-us/windows-hardware/drivers/print/gdi-supplied-halftoning) for gray content |
| Extra feed at end of job | **None**, 80 or 160 vertical motion units via ESC J |
| Cutter at end of job | **No cut** or advance to the cutter and request a partial cut via GS V 66 0 |

Bold indicates defaults. Set preferences independently on each named queue under **Printing preferences → Advanced** in the classic printer UI. Applications may override or cache them. The cut shape depends on the mechanism. The cut includes its own advance and comes after any extra feed. The [RP80 command reference](https://forum.sambapos.com/uploads/default/original/3X/e/7/e72c4636329d5a4b4a81fcc0606a720029f6541e.pdf) is family guidance. A file capture establishes what Windows sent. Check physical results separately for each firmware version.

## What the automated lab checks

The [native Windows workflow](https://github.com/pzzzy/OpenRP/actions/workflows/driver.yml) builds the driver on a fresh VM, checks refusal of unsigned, modified and already installed packages and creates two unshared FILE: queues. It exercises the Windows [DocumentProperties](https://learn.microsoft.com/en-us/windows/win32/printdocs/documentproperties) dialog and reads the actual controls. Captures include the print capabilities and ticket XML, screenshots of just the driver dialogs, GDI print streams and decoded PNGs. Only synthetic jobs are saved in the diagnostic artifact. Nothing is sent to a physical printer.

The [GDI test](Test-Preferences.ps1) selects paper, extra feed and cut through Windows PrintTicket, then converts to the job's DEVMODE. The Windows provider omits Halftone from its capability XML on this system. The test therefore selects the 4 × 4 and 8 × 8 patterns through Advanced Options on the job itself. It writes different user preferences on the two disposable queues, reopens them in reverse order, renders their jobs and restores the original selections. A separate [PrintDocument probe](Capture-Probe.ps1) checks how a Windows application inherits the user's defaults. The [Go checks](capture_test.go) inspect every solid dot against the drawing instructions, compare gray coverage and check each feed and cut command, including two-page output.

The loopback test reuses the saved tickets on two new OpenRP queues backed by separate local Standard TCP/IP ports. It saves different user defaults, starts both GDI jobs concurrently and compares each received stream byte for byte with its FILE: reference. Next it sends pre-rendered RAW ESC/POS to the **same two queues** with feed and cutting disabled and compares the received bytes to the application files. It repeats the GDI jobs without reapplying settings and verifies removal of the test queues and ports. This covers the Windows network print path up to the local receiver. USB enumeration, actual LAN delivery, paper motion and cutting still require hardware.

| Job | What OpenRP should send |
|---|---|
| A, two 80 × 50 mm pages | Two 576 × 400 rasters in order, 80 units of extra feed and one partial cut after the second page |
| B, one 58 × 100 mm page | One 384 × 800 raster, 160 units of extra feed and no cut |

To review a run on another machine, download the **OpenRP-captures** artifact from the matching GitHub Actions run and extract it into an empty folder called `captures`. In the corresponding source tree with Go 1.23 or newer, run the following. No printer, Windows installation or WDK is needed for replay.

```powershell
$env:OPENRP_CAPTURE_DIR = "$PWD\captures"
go test -count=1 -run TestWindowsCaptures -v ./driver
```

## Build the package

On a successful run, the **OpenRP-…-driver-x64-unsigned.zip** artifact includes the catalog, setup scripts, guide and CLI. The smaller **OpenRP-unsigned-x64** artifact contains only the three files for signing. The [stable field kit](https://github.com/pzzzy/OpenRP/releases/tag/v0.1.0) does not install this driver.

To build locally from the repository root, use Windows PowerShell 5.1 on x64 Windows. Choose an output directory that does not exist.

```powershell
.\driver\Build-Minidriver.ps1 -FetchTools -Destination .\dist\unsigned
# Optional preview ZIP with Go and Python installed
python scripts/package.py --unsigned-driver dist/unsigned
```

This downloads [Microsoft WDK 10.0.26100.6584](https://www.nuget.org/packages/Microsoft.Windows.WDK.x64/10.0.26100.6584) to a scratch directory and checks the pinned SHA-256 digest before extraction. Omit `-FetchTools` to use GPDCheck, InfVerif and Inf2Cat from PATH. The build canonicalizes line endings, checks all six features, runs InfVerif /h and creates an **unsigned** catalog for the [listed x64 targets](Build-Minidriver.ps1). It never adds a printer or certificate. The build output must contain exactly `OpenRP.inf`, `OpenRP.gpd` and `OpenRP.cat`.

### Desktop driver requirements

- This is a classic v3 user-mode print package. [Microsoft's desktop signature checks](https://learn.microsoft.com/en-us/windows-hardware/drivers/devtest/infverif_h#current-requirements) expressly allow the [printer directory 66000](https://learn.microsoft.com/en-us/windows-hardware/drivers/print/printer-dirids). The separate strict `InfVerif /w` Windows Driver check reports 1322 because the package is outside DIRID 13. OpenRP does not claim DCH compatibility.
- `InfVerif /h` emits warning 2083 for the print-specific `PrinterPackageInstallation.amd64` section. Keep it for the [Unidrv core dependency](https://learn.microsoft.com/en-us/windows-hardware/drivers/print/using-core-drivers). Windows reported `IsPackageAware = True` on the installed test driver.
- GitHub Actions tests a temporary signed **copy** on a disposable hosted Windows VM. It deletes the ephemeral private key after signing and removes the test certificate from the VM after registration. The native driver workflow distributes only unsigned driver packages. This is independent of a production signature or Windows certification.

## Register an approved package

Have your lab or release signing service sign a copy of the catalog under its existing Windows signing policy. Do not change the INF or GPD afterwards. Never disable signature enforcement or install the CI certificate. The installer checks the package against the source, requires a trusted catalog and refuses to replace an existing OpenRP driver. Windows validates the signed files while staging them.

```powershell
# In the repository or extracted driver kit, point at the three signed-package files.
.\driver\Install-Minidriver.ps1 -Package .\signed
# After reviewing the signer, in an administrator Windows PowerShell window
.\driver\Install-Minidriver.ps1 -Package .\signed -Apply
```

Record the published `oemNN.inf` name printed by PnPUtil. The script stages the package, finds that exact INF in the driver store, registers the model and checks the installed GPD, package awareness and Windows UI module. It does not install ports, bind devices or create queues. A failure after staging can leave a package in the driver store.

## Capture before using paper

1. Only with a trusted package, use **Add printer → Add manually → Add a local printer with manual settings**. Choose the existing **FILE:** port and the already installed driver. Select **OpenRP Receipt 203**, name the unshared queue **OpenRP Capture**, and skip the wizard test page.
2. Check the default form and finishing choices. From an interactive Windows PowerShell window, run the probe below. Use a new local file path, or omit `-OutputFile` to get a Windows file prompt. The probe checks the exact queue name, local type, driver and FILE: port. Keep these unchanged during capture.
3. Use the CLI to inspect the capture offline. The example assumes `rongta.exe` in the current directory. Use `.\dist\rongta.exe` for a source build. Choose a fresh output directory for each run.

```powershell
.\driver\Capture-Probe.ps1 -OutputFile "$PWD\default.prn"
.\rongta.exe inspect -file .\default.prn -out .\default-preview
```

Expect **576 × 800 dots**, feed 0 and cut none. Open `default-preview\receipt.png`. The page should be white with two thin, uneven black bars near the top left, an eight-step dark-to-light gray wedge across the middle of the test pattern and a black block below on the right. At pixel scale, the first stripe should start at x=32, y=32 and be two dots wide.

4. Change one setting per run. For 80 × 50 expect 576 × 400. For 80 extra feed expect feed 80. For partial cut expect exactly one final `1D 56 42 00`. Compare the gray wedge using 4 × 4 and 8 × 8. Capture two pages from a GDI application and check that the raster height doubles while feed and cut occur just once. If bytes, geometry or markers differ, stop before hardware and retain the synthetic capture and preferences for diagnosis.
5. After successful captures, add **two new queues** with that installed driver on distinct verified Windows USB and Standard TCP/IP RAW 9100 ports. The [guided setup](../windows/README.md) supports `.\windows\Start-RongtaTest.ps1 -Native` after registration. Manual setup accepts `-DriverName 'OpenRP Receipt 203'`. Use different form lengths on A and B with cutting off, print distinct page labels, then swap lengths and repeat. Test cutter support separately. Restore prior preferences or remove only the new test queues after draining their jobs.

## Roll back a lab installation

Drain pending jobs first. Remove only test queues you created in **Printers & scanners**. Use **Print Management → Print Servers → Drivers** to remove the OpenRP driver and package only after confirming no remaining queue uses it. If staging failed before driver registration, inspect `pnputil /enum-drivers` for the exact published INF, provider, model and version from this installation. Use [PnPUtil's delete-driver command](https://learn.microsoft.com/en-us/windows-hardware/drivers/devtest/pnputil-command-syntax) only for that unused package. Leave existing vendor drivers and ports alone.

## Why these bytes

Unidrv provides the [standard width and height variables](https://learn.microsoft.com/en-us/windows-hardware/drivers/print/standard-variables) and [little-endian word formatting](https://learn.microsoft.com/en-us/windows-hardware/drivers/print/command-string-argument-types). Each [GS v 0](https://download4.epson.biz/sec_pubs/pos/reference_en/escpos/gs_lv_0.html) block uses stride in **bytes** and height in **rows**. [Raster attributes](https://learn.microsoft.com/en-us/windows-hardware/drivers/print/raster-data-emission-attributes) request full horizontal rows including blank areas, with a 1,728-byte block limit. The Windows captures held up to 23 wide rows or 35 narrow rows per block. The image command advances the paper. Cursor and form feed commands are empty. [JOB_FINISH ordering](https://learn.microsoft.com/en-us/windows-hardware/drivers/print/command-execution-order) places optional feed before the [cut request](https://download4.epson.biz/sec_pubs/pos/reference_en/escpos/gs_cv.html).
