# Why two receipt printers can get in each other's way

Static review and isolated CPU emulation of selected functions, 17 December 2026. No vendor program was launched or installed. No real device was contacted. **The monitor can select the wrong USB printer and can hide a failed write.** Both the bundled utility and the standalone utility can hide errors from a settings write. The paths below do not establish a blanket limit of one Rongta printer or prove the cause on a particular PC.

## Reproduce the investigation

1. Compare your installed versions with the [official driver list](https://www.rongtatech.com/download/) and [thermal tool list](https://www.rongtatech.com/tool-download/). Save the [Windows thermal driver](https://file.globalso.com/file_manage/4365/20261112/thermal-printer-driver-windows.zip) as `driver.zip` and [standalone 2.63.0 utility](https://file.globalso.com/file_manage/4365/20251114/rongtaprintertool_v2-63-0.zip) as `tool.zip` in an ignored `.local` folder.
2. From the project root, run `python3 research/extract.py .local/driver.zip .local/tool.zip .local/verified` with Python 3 and innoextract 1.9. It checks the [pinned archive and extracted SHA-256 values](extract.py), extracts the selected files into a **new** directory and stops on a different build. Hashes identify these exact bytes only. No vendor package is needed to build or use OpenRP.
3. Import the PEs using their preferred image bases in Ghidra. [The evidence index](evidence.csv) pairs each key below with a file, a lookup inside the relevant function and the original REA record ID. Addresses below are virtual addresses before relocation. The analysis used REA 6.10.1 and Ghidra 12.2, with independent disassembly checks using MinGW objdump. Follow the pointers and calling convention when Ghidra infers a void return or loses a C++ receiver.

The driver ZIP contains an Inno Setup installer named `RongTaDriverInstall V2.66.exe`, a separate Arm64 installer and a bundled **2.59.0** utility. The target model is the RP332. The primary findings cover the x86 installer payload, **SETUP64** USB monitor and English RP80 renderer, and **PrinterTool.exe 2.59.0 from that same ZIP**. We also checked the x86 USB monitor and compared the separately downloadable **RongtaPrinterTool.exe 2.63.0** with its own helper DLL. Other GPDs, Arm64 and the additional similarly named EXE inside the standalone ZIP remain unverified. Compare actual installed file hashes before assuming identical builds.

## Queue creation

**Observed, high confidence** · `pick`, `setup`, `makeport`, `add2`, `add`, `namecheck`.

- Installer function `0x407860` builds the port picker and uses `RongtaUSB PORT:` on its initial path. The monitor registration path uses `RongtaUSB Printer Monitor`. At `0x4038b0`, driver and monitor setup precede the attempt to add the queue. Failure in these earlier stages can prevent queue creation.
- At `0x401b10`, a failed AddPrinterW with [error 1802](https://learn.microsoft.com/en-us/windows/win32/debug/system-error-codes--1700-3999-) reaches `0x4019d0`. It enumerates names, starts at 1 and tries a free suffix such as `(1)`. The retry changes the name field of [PRINTER_INFO_2](https://learn.microsoft.com/en-us/windows/win32/printdocs/printer-info-2) while retaining the selected port. A second name can still share a device.

**Implication.** Record whether the second queue exists *and* which monitor owns each port. An installer error, a shared custom port and an application choosing the first printer need different fixes. Reuse the installed driver by name on separate standard ports for comparison, or skip all vendor components for printer-ready receipts.

## The x64 monitor

**Observed, high confidence** · `init`, `opport`, `start`, `openUSB`, `usb`, `write`.

The successful InitializePrintMonitor2 path returns the function table at `0x180006630` (see `0x180003184`). Its OpenPort, StartDocPort and WritePort slots point to `0x180002770`, `0x1800028e4` and `0x180002acc`. This identifies their arguments independently of guessed function names.

- OpenPort looks up a shared record by port name. StartDocPort keeps an in-use bit, printer handle, job ID and output handle on the record. The USB open path receives [StartDocPort's second argument, the printer name](https://learn.microsoft.com/en-us/previous-versions/ff562710%28v%3Dvs.85%29). The open helper at `0x180002310` initializes a path buffer to zero, asks `0x180001e50` to populate it, then opens that path.
- The selector parses a number inside the first parentheses, enumerates present USB printer interfaces and checks seven vendor/product pairs. For **each** accepted path it copies the path to the output **before** evaluating the suffix. Zero or no parsed number ends the search on the first accepted device. For a nonzero number n, it checks a single character before `#{` in the path for the decimal value n + 1. If none match, the last path copied can remain selected. No match at all leaves the buffer empty. This is a name and enumeration heuristic, with no durable instance binding in that function.
- In the non-IR branch of WritePort the requested length is stored through the caller's count pointer at `0x180002b2c` and the success value is set at `0x180002b2e`. WriteFile at `0x180002b64` writes its count elsewhere. Its result is overwritten by a timing call. At `0x180002b9c` the return register receives the earlier success value. [Windows uses that Boolean for write success](https://learn.microsoft.com/en-us/windows-hardware/drivers/ddi/winsplp/nf-winsplp-writeport). Opening the device can still fail separately.

**Cross-checks.** In a [bounded CPU replay](check_monitor.py) with WriteFile returning success and 256 bytes, success and 3 bytes, or failure and 0 bytes, all three runs returned success and 256 bytes to the caller. A separate static MinGW disassembly of the x86 monitor found the same behavior. Its table at `0x100060f0` leads to StartDocPort `0x1000283a`, opener `0x1000238b` and selector `0x10001f7a`. It copies the path at `0x100022b9` before testing the index at `0x100022cd` and `0x1000233d`. WritePort `0x100029d6` sets count and status at `0x10002a27` and `0x10002a29`, calls WriteFile at `0x10002a5c` and restores success at `0x10002a79`.

**Reproduced with synthetic paths.** In [nine emulated runs](check_selector.py) we included USB paths ending in `…2#{…}` and `…5#{…}`, in that order. An unsuffixed queue takes the first. A second name ending in `(1)` also takes the first. Two different names alone cannot repair this. A failed write after a successful open may appear to finish normally. The USB selection result is specific to this monitor and the supplied synthetic paths. **A real Standard TCP/IP port is outside that USB path.** For USB plus Ethernet, verify the LAN queue survived installation, its address, printer pooling, and application-level routing before attributing a symptom to the USB selector.

## Windows rendering

**Observed, high confidence** · RP80ENG.GPD, `getdata`, `rjob`, `renderblock`, `dots`, `cutpath`, `cut`.

The English RP80 description specifies 203 dpi, a 576-dot width on standard forms, 24-pin bands and an OEM block-data callback. It declares PaperCut as a **printer property** with per-document, per-page and disabled choices. Check the stock queue's **Printer properties → Device Settings** as well as Printing Preferences. Actual exposure depends on the installed build and UI plug-in.

The renderer reads `TTY DeviceConfig` using GetPrinterDataW at `0x70002494`. The paths at `0x70002bec` and `0x70002964` construct ESC * mode 33 with three bytes per column. At `0x70001adc` a separate helper prepares line feeds and cut bytes but passes **1** as the length of the buffer starting with a line feed (R9D at `0x70001b40`). That call alone cannot send the entire constructed sequence. The GPD has independent cut commands, so this does **not** establish that cutting always fails.

OpenRP uses the simpler GS v 0 raster stream already used by the target receipt workflow. Its [original driver description](../driver/package/OpenRP.gpd) relies on Windows Unidrv without an OEM plug-in. [RAW jobs supply their own printer commands](https://learn.microsoft.com/en-us/windows/win32/printdocs/writeprinter). Changing the graphical driver's settings cannot retrofit preferences into a pre-rendered Printer Bot receipt.

## Why the utility can say success

### Bundled PrinterTool 2.59.0

**Observed, high confidence** · `bselect`, `bselect2`, `busb`, `bfactory`, `buwrite`, `benet`, `bspool`, `blabels`, `bcontrols`, `bbuild`, `bassemble`, `bsend`, `bstatus`.

The initial discovery call at `0x402397` and device-change calls at `0x4023e9` and `0x402414` ask for one Rongta USB device. The bundled helper DLL at `0x10003d57` stops after the first accepted interface. Changing USB connections can change the target. The factory at `0x10005898` selects Ethernet (3), USB (4) or Windows printer (5), as well as serial (1) and parallel (2).

The Set button (ID 0x400) at `0x406118` calls `0x416130`. Receiver offsets in the label and control initialization at `0x415a30` and `0x415dc0`, selection tables at `0x445de0`, and packet assembly at `0x416050` match the layout below. The send call at `0x4161c3` hands over 11 + 6 bytes. At `0x40e6b0` the code checks whole 4096-byte writes. On types 3–5, it drops the status from the final short write at `0x40e734`, destroys the device object and returns a zero initialized earlier. At `0x4161cf` that result reaches `0x40e910`, where zero triggers the success dialog. For example, a nonzero error from the USB wrapper at `0x10005e2a`, Ethernet wrapper at `0x1000595d`, or printer wrapper at `0x10005ce2` can disappear. Positive short TCP writes already look successful to the Ethernet wrapper.

An [isolated replay and a narrowly scoped experimental correction](REPLAY.md) confirm this return-value error with a simulated device. The correction only propagates reported failures. It cannot fix automatic USB selection, a downstream monitor that lies about delivery, or an unsupported setting.

### Separate RongtaPrinterTool 2.63.0

**Observed, high confidence** · `appusb`, `toolusb`, `factory`, `toolspool`, `setbase`, `appwrite`, `success`, `showok`.

- The call at `0x40260e` uses the single-result getRongTaUSBPrinter export. In ToolUseDll at `0x10003d57` it exits after copying the first accepted interface. The DLL also has an all-devices export. This finding covers the traced discovery path only.
- DeviceFactory at `0x10005ab7` maps types 1/2 to COM/LPT, 3 to Ethernet, 4 to USB and 5 to a Windows printer. The printer writer at `0x10005f1c` attempts to surface spooler errors, including a short write.
- In the EXE, the Set button at ID `0x400` reaches `0x4330e0` via `0x40c83d`. It hands a 17-byte request to `0x41ab90`. For types 3–5, full 4096-byte writes are checked, but the remainder write at `0x41ac96` is saved to a different local from the returned one. Compare `[ebp-0x10]` at `0x41ac98` with `[ebp-4]` initialized to zero at `0x41abd4` and returned at `0x41aca8`. For 17 bytes, that remainder is the entire request. The result goes straight to `0x41af80`, where zero selects the success text. A second example is the four-byte command path at `0x424a40`.

**Implication.** Even a transport error can appear successful here. A successful transfer also cannot tell us whether an RP332 firmware revision implements or persisted each field. Other request/response handlers have different logic.

### Interpreting a saved base-settings request

**Observed UI encoding** · `base`, `controls`, `check`, `buildcmd`, `setbase`. Control lookups at `0x432ba0`, receiver offsets in `0x432f50` and `0x4330e0`, and selection tables starting at `0x48cc60` give the following zero-based layout. Combo reads use message 0x147 at `0x409c6b`. Labels reflect the UI, with firmware behavior unverified.

| Offset | Field |
|---|---|
| 0–1 | Group marker 1F 73 |
| 2 | Baud selection index |
| 3, 4, 5 | Cutter, buzzer, drawer. Checked encodes as 0 |
| 6, 7 | Columns (48 or 42) and density (Light or Dark), by index |
| 8 | Code page table value |
| 9, 10 | Parity and font indices |
| 11–13 | Group 1F 72 and auto-reprint, checked encodes as 1 |
| 14–16 | Group 1F 74 and buzzer after print, checked encodes as 1 |

Use `rongta settings -file before.bin -compare after.bin` with two isolated binary payloads to see changed fields. To collect them without touching a printer, use a disposable local **FILE:** test queue with a RAW-capable driver on an isolated Windows test machine. Only if this utility offers the Windows printer transport, select that exact file queue and verify no physical device is targeted. Save the baseline and a one-option change to separate files. Some builds or spoolers may not prompt for a filename. Stop if uncertain. The decoder rejects spool wrappers, other commands and different lengths. It never sends a packet. Changing one visible field can resend unrelated persistent settings, including communication parameters.

## Questions still open

| Question | Status |
|---|---|
| Does this installer prohibit all duplicates? | Numbered retry observed. Other install errors and other versions remain open. |
| Can the monitor route two queues to one USB printer or hide failed writes? | Yes in the paths above. Physical reproduction pending. |
| Can the utility falsely report success? | Yes for the traced short-send path. Specific firmware effects unknown. |
| Can users print to separate USB and Ethernet devices through Windows? | Separate standard-port implementation and tests provided. Real Windows and hardware acceptance pending. |
| Can native preferences replace the whole utility? | Job settings modeled in the prototype. Persistent device settings and readback are outside its scope. |
