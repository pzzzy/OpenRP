# Two Windows queues for receipt printing

Use this path when the application already generates ESC/POS, as Printer Bot does in **Thermal printer (ESC/POS)** mode. Give each printer a distinct Windows queue and a distinct standard port. The default plan uses **Generic / Text Only** with WinPrint and RAW. It skips the Rongta installer, rendering driver and custom port monitor.

**Printing Preferences.** For [RAW jobs](https://learn.microsoft.com/en-us/windows/win32/printdocs/writeprinter), the application must supply the print commands, including width, feed and cut. Generic / Text Only won't render a graphical Windows receipt. To try a Windows rendering driver, supply `-DriverName 'Exact installed driver name'` in both plan and apply. OpenRP Receipt 203 uses WinPrint and RAW to support both job types. Other rendering drivers keep their own defaults. Check each queue's Printing Preferences and use the application's Windows driver mode. Vendor components may still affect those jobs.

## Guided setup for two printers

Open Windows PowerShell in the extracted kit or repository root and run `.\windows\Start-RongtaTest.ps1`.

1. Choose a numbered port for A and a different one for B. Use **N** to enter a verified LAN address if its port is missing. The default queue names are **Rongta A** and **Rongta B**. If a port already has one verified idle queue, **ALONGSIDE** lets the new queue use that port too.
2. Check the plan and type **SAVE**. The helper writes `windows\queues.local.json` only if it does not exist. For a new pair later, move the existing file aside first.
3. If the queues need creating, run the displayed `-Apply` command in administrator Windows PowerShell. Rerun the helper in normal PowerShell and type **USE** to review the saved pair.
4. With both queues ready, type **PREVIEW** to save A and B as PNG and PRN files. On a separate run, **PRINT** submits one 576-dot ESC/POS receipt to each queue and saves that run's files. Check the printed letters and matching run ID. Both options use fresh folders under `windows\proof-*`. Enter alone skips the proof.

The helper uses `rongta.exe` in the kit root or `dist\rongta.exe` in a source build. For narrower printers, skip its print step and use the CLI with `-dots 384`.

## One OpenRP queue per printer for both job types

With a signed [OpenRP Receipt 203](../driver/README.md) driver already installed, use the preview helper in Windows PowerShell.

```powershell
.\windows\Start-RongtaTest.ps1 -Native
```

This selects the installed OpenRP driver, suggests **OpenRP A** and **OpenRP B**, and keeps its own plan in `windows\queues.native.local.json`. Use the displayed apply command and rerun with `-Native` each time. The default helper and the v0.1.0 kit use Generic / Text Only. Existing queues are never repointed.

- In a graphical application, choose the named Windows queue. The driver converts the page to ESC/POS and applies the selected Printing preferences.
- In Printer Bot's thermal mode, select the same queue by name. Use the correct width for that device. The application sends its own ESC/POS as a **RAW** job. Neither the form nor extra feed nor cutter setting from the driver changes it. The helper's A/B proof uses this path too.
- A Windows spooler queue is involved in both cases. A program writing straight to TCP 9100 or a USB interface skips the queue and its settings. Avoid concurrent direct writes to a device that is receiving queued jobs.

## Manual setup and device identification

Use Windows PowerShell 5.1 with PrintManagement from the repository root. No administrative privileges are usually needed for the inventory or plan. This workflow targets classic spooler queues. Respect [Windows protected print mode](https://learn.microsoft.com/en-us/windows/modern-print/windows-protected-print-mode/windows-protected-print-mode) and local policy if classic drivers are unavailable.

```powershell
.\windows\Set-RongtaQueues.ps1 -Inventory
Copy-Item .\windows\queues.example.json .\windows\queues.local.json
notepad .\windows\queues.local.json
```

- **USB** — Connect one printer at a time. Use the existing [USB Monitor](https://learn.microsoft.com/en-us/windows-hardware/drivers/print/usb-printing) port, such as `USB003`. Cross-check the Windows printer's **Ports** tab. A USB hint is a possible port suffix from a present USB device, and a listed port can be stale. Never guess. If Windows exposes only one USB port for two identical devices, this tool cannot split it. Use Ethernet for one printer if available.
- **Ethernet** — Use a stable IPv4 address verified on the printer, on a trusted LAN with RAW 9100 enabled. Replace the example `192.0.2.42` before applying. The script reuses one matching [Standard TCP/IP port](https://learn.microsoft.com/en-us/windows/win32/cimwin32prov/win32-tcpipprinterport) or requests a new one called `Rongta_<IP>_9100`. It checks protocol 1 (RAW) and port 9100. It does not check reachability or resolve DNS aliases. Two different ports can still lead to the same physical unit.

Each JSON entry needs a unique `name` and exactly one of `usb` or `ip`. For an existing Windows port already in use by **one** idle queue on exactly that port, you can explicitly allow coexistence. For example, replace the USB entry with the following after verifying the old queue belongs to that printer.

```json
{ "name": "Rongta USB", "usb": "USB003", "alongside": "RP80 Printer" }
```

Keep the old queue idle and close any utility that holds the device. Multiple owners, pooled ports and duplicate destinations block setup. Unrelated custom ports may reach the same hardware without Windows exposing the connection.

## Inspect the plan and apply

```powershell
.\windows\Set-RongtaQueues.ps1 -Config .\windows\queues.local.json
```

Review every queue, port and driver. Save the output for rollback. Then run this from an **administrator** Windows PowerShell in the same folder.

```powershell
.\windows\Set-RongtaQueues.ps1 -Config .\windows\queues.local.json -Apply
```

The script only adds missing resources with [Add-PrinterDriver](https://learn.microsoft.com/en-us/powershell/module/printmanagement/add-printerdriver), [Add-PrinterPort](https://learn.microsoft.com/en-us/powershell/module/printmanagement/add-printerport) and [Add-Printer](https://learn.microsoft.com/en-us/powershell/module/printmanagement/add-printer). If Windows lacks the English generic driver, install the appropriate localized driver through Windows and pass its exact installed name. The script never changes existing queues, restarts the spooler or sends a test page. Avoid concurrent changes during setup. Partial additions can remain after an error. Inspect the inventory, fix the reported cause and rerun the plan. A successful repeat should show only `Keep`.

## Prove the routing

1. With both printers online, select **Rongta USB** by exact name in Printer Bot and print one short test. Then select **Rongta LAN** and print a different sample. Check which printer actually produced each receipt. Avoid Auto-detect. One selected queue at a time is normal for a single-output application.
2. With the USB printer off, send one sample **only to LAN**. Reverse the test. Check for delayed jobs before powering a printer back on. Queue acceptance cannot prove paper output.
3. Repeat after reconnecting USB and after a reboot. If the address or USB binding changed, stop and reconcile the inventory before sending live receipts.
4. For troubleshooting, run `.\windows\Set-RongtaQueues.ps1 -Inventory | Set-Content -Encoding UTF8 .\windows\inventory.json`. Review it before sharing. It includes local printer and port names, network addresses and driver details. Strip unrelated devices and replace private names or addresses with consistent labels.

`RongtaUsbMonitorQueues` flags queues bound to `RongtaUSB PORT:` or a port whose reported monitor is `RongtaUSB Printer Monitor`. These names identify candidates for comparison with the new queues. Different driver releases or Windows monitor names may escape this check.

## Rollback and tests

After jobs have drained, remove only the queues marked `Create` in the original plan using **Printers & scanners**. Remove a newly created TCP port in **Print server properties → Ports** only after verifying no queue uses it. Leave USB ports, preexisting queues, drivers and ports intact. Restore your application's original queue selection.

Run `pwsh -NoProfile -File windows/Test-RongtaQueues.ps1` to test the planner, inventory, setup menu and proof command with simulated Windows commands and a fake CLI. These checks do not exercise Windows or a physical printer.
