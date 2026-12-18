# OpenRP

Independent receipt printing for a pair of **Rongta RP332** printers on Windows. The first test uses one standard USB printing port and one Standard TCP/IP port. Both printers stay available as named Windows queues. The setup tool also accepts separate USB ports or distinct Ethernet addresses.

**[Download the Windows x64 kit](https://github.com/pzzzy/OpenRP/releases/download/v0.1.0/OpenRP-0.1.0-windows-x64.zip)** · [Setup guide](docs/START-HERE.txt) · [Release notes and checksums](https://github.com/pzzzy/OpenRP/releases/tag/v0.1.0)

Extract the ZIP and open `START-HERE.txt`. The kit is an unsigned field test for 80 mm ESC/POS receipt printers. The first preview needs no printer or administrator rights. Physical RP332 output still needs confirmation. [Report a test result](https://github.com/pzzzy/OpenRP/issues/new?template=printer-test.md) without sharing your full printer inventory.

| Goal | Path | What controls the job |
|---|---|---|
| Use Printer Bot on two printers | [Guided setup](windows/README.md) with the Windows Generic / Text Only driver | Printer Bot sends its own ESC/POS bytes. Set width, feed and cut on each printer card. |
| Send an image or diagnose misrouting | `rongta.exe` from the Windows kit | The CLI constructs the bitmap and finishing commands. Preview works without a printer. |
| Use graphical Windows Printing Preferences | [OpenRP Receipt 203](driver/README.md), an x64 Unidrv driver preview | Paper size, halftoning, end feed and partial cut on GDI jobs. Requires a trusted catalog before installation. |
| Understand the vendor software | [Findings and reproduction](research/README.md) · [Isolated tests and optional 2.59.0 correction](research/REPLAY.md) | Compare settings captures offline. Use the correction only in a lab. |

## Windows Printing Preferences

The [driver preview](driver/README.md) gives each Windows queue its own settings under **Printing preferences → Advanced**. These apply to jobs rendered through the Windows driver. Printer Bot’s **Thermal printer (ESC/POS)** mode sends pre-rendered bytes and keeps its own controls. After the signed driver is installed, `.\windows\Start-RongtaTest.ps1 -Native` plans a single queue per printer for **both** types of jobs. WinPrint passes application-supplied RAW ESC/POS through unchanged. The v0.1.0 field kit linked above works independently of the preview.

For a dedicated Windows test PC, the [self-signed OpenRP Test app](field/README.md) packages the driver, setup, paperless preview, Windows and RAW receipt tests, diagnostic export and uninstaller together. The [quick start](field/START-HERE.txt) explains how to try two devices without changing their existing queues.

![OpenRP Receipt 203 Advanced Options on Windows](driver/advanced.png)

## What we found

The [vendor's Windows installer](https://www.rongtatech.com/driver-download/) has a numbered-name retry for duplicate printers. Its custom USB monitor then interprets numbers in the **queue name** to choose a USB interface. In isolated runs of the original x64 function, `RP332` and `RP332 (1)` both chose the first of two synthetic devices. Its write callback also claimed all 256 bytes even when the simulated device wrote zero. The bundled **PrinterTool 2.59.0** can discard a transport error for an entire settings request.

This explains plausible wrong-device and false-success symptoms. A separate Windows Standard TCP/IP port takes a different path. The exact mixed USB/Ethernet failure remains open until both bindings, application routing and physical tickets are checked. See the [version-specific evidence](research/README.md) for offsets, checksums and limits.

## First run

Extract the Windows kit before launching PowerShell. To make it from source, use Go 1.23 or newer and Python 3.10 or newer with `python scripts/package.py`. The package script builds `dist/rongta.exe` on macOS, Linux or Windows. The following commands assume an extracted kit. From the source tree use `.\dist\rongta.exe`.

```powershell
.\rongta.exe proof -out preview
.\windows\Set-RongtaQueues.ps1 -Inventory
.\windows\Start-RongtaTest.ps1
```

The first command produces two PNGs from the actual A/B print bytes, plus matching PRN files. No printer is opened. The second lists queue bindings and USB hints. The third guides you through choosing and saving the two ports. Queue creation requires a separate, explicit `-Apply` step. Review the plan, especially if another queue already owns a port. The wizard will not repoint or remove a printer.

| A on the first printer | B on the second printer |
|---|---|
| ![Sample A ticket](docs/A.png) | ![Sample B ticket](docs/B.png) |

Compare the **run ID** on the physical tickets. The diagonal lines should meet at the arrows where the raster crosses row 256. The edge marks expose clipping. Keep live events paused until both printers pass.

### Separating Windows from Printer Bot routing

With confirmed local 576-dot ESC/POS queues, run each test once and check the paper before continuing. Change the names to the actual ones. These commands **print**. The default is no cut and 80 extra feed units.

```powershell
.\rongta.exe proof -a "Rongta A" -b "Rongta B" -out pair-01 -send
.\rongta.exe proof -a "Rongta B" -b "Rongta A" -out pair-02 -send
```

The letters should swap printers. If they do, test the same two named queues in Printer Bot. Use **Add another printer**, **Thermal printer (ESC/POS)** and the correct paper width. In the multi-printer dock, test with **Follow the rules** off. For live events intended to go to both, check matching rules and **Do not stop at first match**. Avoid Auto-detect. On a single-card version, test one queue at a time.

| Result | Next check |
|---|---|
| Windows never creates a second queue | Save the exact installer or planner error. Confirm distinct standard USB/TCP ports exist and the selected driver is available. |
| Both letters come out on one device | Stop. Confirm the actual endpoint of each port. Different Windows port names can be aliases. Check whether USB and LAN reach the same unit. |
| Only one queue works | Check that job's Windows status, port monitor, address or USB assignment, and which printer is online. Avoid retrying while work is pending. |
| CLI works but Printer Bot sends only one job | Check card names, rule order, holds, per-printer modes and rate limits. |
| Windows preferences make no difference | [RAW jobs contain their own settings](https://learn.microsoft.com/en-us/windows/win32/printdocs/writeprinter). Use a graphical queue and Windows driver mode for preference tests. |

### CLI reference

```powershell
.\rongta.exe proof -a "Rongta A" -dots 384 -out narrow
.\rongta.exe print -queue "Rongta B" -image receipt.png -threshold 144 -feed 120 -cut partial -out sample
.\rongta.exe inspect -file .\sample\A.prn -out decoded
.\rongta.exe settings -file before.bin -compare after.bin
```

- Only `proof` and `print` with **-send** contact a named queue. Omitting B while naming A makes a single ticket. Output directories must be new. No discovery, default fallback, automatic resend, or persistent printer writes.
- Images are 1:1 PNG/JPEG, 576 or 384 dots wide at most and up to 16,000 rows. Narrower images are centered. Transparency composites over white. Feed accepts 0–400, and cut accepts none, partial or full. Check the printer's cutter mechanism. Halftone effects and receipt layout should be prepared in the source image.
- `inspect` accepts the project's single-job ESC @, normal GS v 0 raster, optional ESC J and optional GS V A/B 0 dialect. PNG previews exclude finishing motion. This cannot decode arbitrary print streams or the vendor's ESC * raster format.
- `settings` accepts one or two **17-byte base-settings requests** from the traced tools. It reports captured UI values or changed values. There is no command to write device configuration or infer successful persistence.
- Preflight checks both port bindings before submission. The sender uses independent handles, checks the port again before starting, reports both outcomes and aborts on short writes. A pair is not atomic. Spooler calls can block. A completed submission cannot confirm physical output.

## Build and check

```sh
go test -race ./...
go vet ./...
pwsh -NoProfile -File windows/Test-RongtaQueues.ps1
python3 scripts/package.py
```

Go tests cover wire bytes, invalid streams, settings, concurrency, partial writes, cleanup, and 24 modeled minidriver combinations. PowerShell tests use mocked Windows commands. The [opt-in loopback test](tests/Test-SpoolerLoopback.ps1) checks exact spool output on a disposable Windows worker through two local TCP receivers. The [native Windows workflow](.github/workflows/driver.yml) builds a catalog with the WDK, installs a test-signed copy on a disposable Windows Server 2025 worker and checks the Windows preferences dialog and rendered jobs on two FILE: queues. See the [driver guide](driver/README.md) for test scope, signing requirements and the separate strict isolation check. Physical RP332 output remains unverified.

## Source and distribution

OpenRP's original code and documentation are [MIT licensed](LICENSE). The Windows executable includes the Go runtime and standard library under the [Go license](docs/GO-LICENSE.txt). The source archive includes the independent driver description, implementation, reproduction scripts and evidence index. No vendor executables, vendor GPDs, decompiler listings, user captures, or local queue configurations are distributed. This project is independent of Rongta and Printer Bot.
