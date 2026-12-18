# OpenRP Test for Windows x64

Start with the [tester instructions](START-HERE.txt). This kit is for a dedicated Windows test machine that permits classic v3 printing. It includes a portable desktop application, the original [OpenRP Receipt 203 driver](../driver/README.md), a one-build public test certificate and the ESC/POS tool. No Rongta software or network discovery is needed.

## Trust and installation

1. Check the ZIP digest against a value from the maintainer or the matching [workflow run](https://github.com/pzzzy/OpenRP/actions/workflows/field.yml). In Windows PowerShell, use `Get-FileHash .\OpenRP-Test-x64-*.zip`. A self-signature alone cannot establish who supplied the ZIP. See BUILD.txt for the exact revision, launcher hash, certificate thumbprint and expiration.
2. Run the extracted application normally. Administrator approval is requested for setup and removal. This is a local test signature. Stop if Windows blocks the program, script or driver. Leave protected print mode, Secure Boot and signature enforcement in place.
3. The launcher stages its embedded files in Program Files and checks them against its resources before running the controller. It uses Windows PowerShell 5.1. On an unconfigured client the child process requests [RemoteSigned for that session](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_execution_policies?view=powershell-5.1). Group Policy takes precedence. Setup makes no persistent execution policy changes.
4. With consent, setup verifies the catalog signer, journals ownership and temporarily adds the public code-signing certificate to the [machine Root and Trusted Publishers stores](https://learn.microsoft.com/en-us/windows-hardware/drivers/install/installing-a-test-certificate-on-a-test-computer). It refuses existing OpenRP packages and pre-existing trust. It removes both entries in a finally block before creating printers. After a power loss or interruption, use **Uninstall** immediately to clear any remaining trust and remove partial setup. The certificate file on disk is public data. Presence in a trust store is what matters.
5. The kit creates a FILE: preview and up to two unshared local queues. USB needs a Windows USB Monitor port. For Ethernet, enter the printer's IPv4 address. An unambiguous existing Standard TCP/IP port using RAW 9100 can be reused. Otherwise the app can create one. Windows may update the default printer as queues are used. Verify it afterwards.

## Recovery

Close print dialogs, stop new submissions and let jobs finish. Use **Uninstall** in the launcher, or **Settings → Apps → OpenRP Test** if the download was deleted. Recovery checks the recorded signer, queue comments, ports, original staged files and OEM package identity. A changed or shared queue, pending job, additional driver user or locked file can pause removal. Resolve the reported issue and retry. A reboot may release stale Windows printer handles. The kit never restarts the spooler, forces package removal or purges other jobs. Keep the original kit until removal has succeeded.

## Reports

**Save diagnostics ZIP** writes one local JSON file in a ZIP. Save it before closing the app, including after a failed operation. It records this session's UTC times, Windows build, app revision and hash, public certificate identity and trust status, action results and snapshots of the three kit slots. Snapshots include connection class, queue verification, spooler state, job counts and recognized media, feed and cut settings. A physical test records the receipt's short code and a RAW job ID where available. The paperless test records dimensions and the print stream digest. A spooler acceptance cannot prove that paper came out.

The export excludes job contents, images, raw Windows tickets, arbitrary exception text, usernames, endpoint addresses, port names and the rest of the printer inventory. Local setup records in Program Files include destinations for safe removal. Never share those records. Nothing uploads automatically.

Controller errors encode the phase times 100000 plus the source file number times 10000 plus the script line. Phases 1 through 9 are initialization, driver install, queue setup, verification, trust cleanup, queue cleanup, driver cleanup, file cleanup, and tests. Files 0 through 5 are Control, Lifecycle, Queues, Probes, Install-Minidriver and Capture-Probe respectively. Other Windows errors may be ordinary exit codes or HRESULTs. Match the line to the build revision.

## Building and testing

[The field workflow](../.github/workflows/field.yml) uses a fresh hosted Windows runner. It builds the catalog with the pinned WDK tools, compiles the launcher with .NET Framework, and signs only the catalog and launcher with a new non-exportable key. It deletes the private key before tests. The certificate expires after 90 days. Each build has its own digest and certificate.

[The installation test](../tests/Test-Kit.ps1) extracts the actual ZIP and exercises installation, duplicate refusal, paperless rendering, reporting, cleanup and recovery. [The receipt test](../tests/Test-KitReceipts.ps1) captures traffic from two local TCP listeners and checks the decoded page geometry and finishing commands. The Windows runner cannot verify physical USB enumeration, thermal output, cutting or a client PC's trust policy.
