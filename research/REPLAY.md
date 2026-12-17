# Reproducing write errors without a printer

The [extraction instructions](README.md) produce the exact original files under `.local/verified`. Run the following on a development machine with Python 3.10+ in a disposable environment. The tests load a single routine at a time in Unicorn, with simulated external calls and bounded instruction counts. They do not install software into Windows or send printer commands.

```sh
python3 -m pip install unicorn==2.1.4
python3 research/check_selector.py .local/verified/tmp/RongTaDriverInstall/SETUP64/RongtaUSBMon.dll
python3 research/check_monitor.py .local/verified/tmp/RongTaDriverInstall/SETUP64/RongtaUSBMon.dll
python3 research/check_write_status.py .local/verified/2.59.0/PrinterTool.exe
```

| Case | Observation |
|---|---|
| Nine selector runs, including paths ending in 2 and 5 | Plain and (1) both choose 2 with this order. An unmatched (8) leaves the last eligible path |
| Monitor asked for 256 bytes, simulated device writes 256, 3 or 0 | USB WritePort reports success and 256 in all cases, including a failed call |
| Tool sends 17 bytes, simulated transport returns error 0x604 | Stock returns zero on Ethernet, USB and Windows queue paths |
| Identical inputs with experimental correction | The caller receives 0x604 |

The companion check performed 164 executions across five transport choices, seven lengths from 2 through 8209, success and each possible failing chunk. It checks return codes, the number of releases, buffer offsets and lengths. The test uses one representative nonzero code across simulated transports. The actual error numbers vary. Serial and parallel delegate to a separate routine and are controls. These results describe the isolated functions. They do not validate a complete running tool or a printer.

## Optional error-reporting correction for the bundled app

Skip this for the two-queue printing test. This research utility works only with the exact, unsigned **PrinterTool.exe** from the bundled **PrinterTool_V2.59.0** directory. Keep the entire original folder together in a lab copy. Point the script at that copy. First run verifies the input without writing. The second writes `PrinterTool-WriteStatus.exe` beside the original and refuses to replace any file.

```powershell
py -3 .\research\fix_printertool.py '.\PrinterTool_V2.59.0\PrinterTool.exe'
py -3 .\research\fix_printertool.py '.\PrinterTool_V2.59.0\PrinterTool.exe' --write-copy
```

The [source](fix_printertool.py) pins both input and output SHA-256. After the remainder call, a two-byte branch routes execution to the existing result-save and cleanup path at 0x40e75b. The PE checksum is updated. No DLL, driver, signing setting, firmware or original file changes. Undo by deleting only the new sibling.

**Limits.** The helper is shared by multiple actions. Previously hidden failures may change caller behavior, including retries. A full-chunk failure retains the original early exit without releasing the object. This tool does not establish successful delivery, fix short writes within the Ethernet wrapper, read back settings or disambiguate USB devices. It cannot make a firmware feature work. Use an isolated test environment with the selected device positively identified. Avoid changing persistent settings on live equipment. No modified vendor executable is included in the release.
