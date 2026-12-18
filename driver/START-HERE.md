# OpenRP Receipt 203 • Windows x64 driver preview

This package is for testing native Windows **Printing preferences** with Rongta RP332 receipt printers. It targets Windows applications that use a printing driver. Applications that send RAW ESC/POS, including Printer Bot's thermal mode, still choose their own width, feed and cut.

**The catalog in `unsigned/` needs a trusted signature.** The preview cannot be installed as downloaded. Do not install a test certificate on your PC or change Windows print protections. If you only want to try two physical printers with Printer Bot, use the [Windows test kit](https://github.com/pzzzy/OpenRP/releases/tag/v0.1.0). It works independently of this package.

## For a Windows driver lab

1. Read the driver guide in `driver/README.md`. Inspect `driver/advanced.png` for a capture of Windows Advanced Options.
2. Make a copy of `unsigned` named `signed`. Have the lab sign the catalog using its approved process. Keep the INF and GPD unchanged and the signing keys outside this directory.
3. From the extracted directory in Windows PowerShell, run `.\driver\Install-Minidriver.ps1 -Package .\signed` to check the package. Use `-Apply` in an elevated session only after review.
4. Add an unshared printer called **OpenRP Capture** on the existing **FILE:** port with the installed **OpenRP Receipt 203** driver. Skip the test page. Open **Printing preferences → Advanced**. Start with the default 80 × 100 mm paper and no cut.
5. In a normal Windows PowerShell window in the same directory, run the following with new output names.

```powershell
.\driver\Capture-Probe.ps1 -OutputFile "$PWD\probe.prn"
.\rongta.exe inspect -file .\probe.prn -out .\probe
```

The default preview should be 576 × 800 dots, with two narrow vertical bars, eight gray steps, a black rectangle, no extra feed and no cut. Open `probe\receipt.png`. Change one setting at a time and compare captures before using paper. The probe accepts only an unshared local FILE: queue.

After checking the file captures, run `.\windows\Start-RongtaTest.ps1 -Native` to plan queues for two physical printers. Each queue supports both Windows-rendered pages and application-provided ESC/POS. The helper's PRINT test sends RAW data and bypasses graphical preferences.

Use `driver/README.md` for the full lab procedure and rollback. No vendor files, signing keys or trusted certificates are included.
