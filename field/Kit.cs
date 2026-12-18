// Compiled with the in-box .NET Framework compiler. Only the two maintenance
// actions need UAC. Print settings, receipts and support export run as the user.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Net;
using System.Reflection;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Security.Principal;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using System.Windows.Forms;
using Microsoft.Win32;
[assembly: AssemblyTitle("OpenRP Test")]
[assembly: AssemblyCompany("OpenRP Contributors")]
[assembly: AssemblyVersion("0.2.0.0")]

static class Kit
{
    internal const string Title = "OpenRP Test";
    internal static readonly string Root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), Title);
    static readonly string PowerShell = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe");
    static readonly Assembly This = Assembly.GetExecutingAssembly();
    internal static readonly X509Certificate2 Cert = new X509Certificate2(Bytes("Test.cer"));
    internal static readonly string Build = Encoding.ASCII.GetString(Bytes("Build.txt")).Trim();
    internal static bool Lab;
    internal static readonly JavaScriptSerializer Json = new JavaScriptSerializer();
    internal static bool Installed { get { return Directory.Exists(Root); } }
    static readonly List<object> Events = new List<object>();
    internal static void Note(string action, int code, object details)
    {
        Events.Add(new { utc = DateTime.UtcNow.ToString("o"), action, code, details });
    }

    static byte[] Bytes(string name)
    {
        using (Stream s = This.GetManifestResourceStream("kit." + name.Replace('\\','+')))
        using (var buffer = new MemoryStream()) { s.CopyTo(buffer); return buffer.ToArray(); }
    }

    // Only use this executable's resources. Never accept an external setup
    // directory, certificate or helper. Publish all files in one atomic move.
    static void Stage()
    {
        if (Installed || Registry.GetValue(@"HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\OpenRP-Field", "DisplayName", null) != null)
            throw new InvalidOperationException("A previous kit exists. Use Uninstall before installing a new build.");
        string work = Root + "-" + Guid.NewGuid().ToString("N");
        Directory.CreateDirectory(work);
        try {
            foreach (string resource in This.GetManifestResourceNames().Where(n => n.StartsWith("kit."))) {
                string name = resource.Substring(4).Replace('+', '\\');
                string target = Path.Combine(work, name);
                Directory.CreateDirectory(Path.GetDirectoryName(target));
                File.WriteAllBytes(target, Bytes(name));
            }
            Directory.Move(work, Root);
        } finally {
            if (Directory.Exists(work)) Directory.Delete(work, true);
        }
    }

    // The shell can reject a script before it executes any setup code.
    // Only unwind files from this call, before any ownership record exists.
    static void UndoStage()
    {
        using (var registration = Registry.LocalMachine.OpenSubKey(@"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\OpenRP-Field")) {
            if (registration != null || !Installed) return;
        }
        Verify();
        foreach (string record in new [] { "driver.json","driver.json.new","queues.json","queues.json.new" })
            if (File.Exists(Path.Combine(Root, record))) return;
        foreach (string resource in This.GetManifestResourceNames().Where(n => n.StartsWith("kit.")))
            File.Delete(Path.Combine(Root, resource.Substring(4).Replace('+', '\\')));
        foreach (string dir in new [] { @"driver\package","driver","signed","" })
            Directory.Delete(Path.Combine(Root,dir), false);
    }

    static void Verify()
    {
        foreach (string path in new [] { "", "driver", @"driver\package", "signed" }) {
            if ((File.GetAttributes(Path.Combine(Root, path)) & FileAttributes.ReparsePoint) != 0)
                throw new IOException("Unexpected linked folder in the test kit.");
        }
        foreach (string resource in This.GetManifestResourceNames().Where(n => n.StartsWith("kit."))) {
            string name = resource.Substring(4).Replace('+', '\\');
            string path = Path.Combine(Root, name);
            if ((File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0 || !Bytes(name).SequenceEqual(File.ReadAllBytes(path)))
                throw new IOException("The installed files differ from this build. Use the original kit or Windows Installed apps.");
        }
    }

    internal static string Port(string input)
    {
        string p = input.Trim().ToUpperInvariant();
        if (p == "" || p == "-") return "-";
        if (Regex.IsMatch(p, @"\AUSB[0-9]{3,6}\z")) return p;
        IPAddress ip;
        if (Regex.IsMatch(p, @"\A[0-9]{1,3}(\.[0-9]{1,3}){3}\z") && IPAddress.TryParse(p, out ip) && ip.ToString() == p
            && ip.GetAddressBytes()[0] > 0 && ip.GetAddressBytes()[0] < 224 && (Lab || !IPAddress.IsLoopback(ip))) return p;
        throw new ArgumentException("Choose a Windows USB port or type the printer's IPv4 address. Leave unused slots blank.");
    }

    internal static string[] Usb()
    {
        string text, error;
        int rc = Run("-Command \"Get-PrinterPort | Where-Object { $_.PortMonitor -in 'USBMON.DLL','USB Monitor' } | Select-Object -ExpandProperty Name\"", out text, out error);
        return rc == 0 ? text.Split(new [] {'\r','\n'}).Where(p => Regex.IsMatch(p, @"^USB[0-9]{3,6}$")).ToArray() : new string[0];
    }

    static int Run(string args, out string stdout, out string stderr)
    {
        var start = new ProcessStartInfo(PowerShell, "-NoLogo -NonInteractive -NoProfile " + args) {
            UseShellExecute = false, WorkingDirectory = Environment.SystemDirectory, CreateNoWindow = true,
            RedirectStandardOutput = true, RedirectStandardError = true
        };
        // Do not resolve an elevated module or binary from a user profile.
        string sys = Environment.SystemDirectory;
        string modules = Path.Combine(Path.GetDirectoryName(PowerShell), "Modules");
        start.EnvironmentVariables["PSModulePath"] = modules;
        start.EnvironmentVariables["PATH"] = sys + ";" + Path.GetDirectoryName(sys) + ";" + Path.GetDirectoryName(PowerShell) + ";" + Path.Combine(sys,"wbem");
        using (Process p = Process.Start(start)) {
            var err = p.StandardError.ReadToEndAsync();
            stdout = p.StandardOutput.ReadToEnd();
            p.WaitForExit();
            stderr = err.Result;
            return p.ExitCode;
        }
    }

    static string LocalPolicy()
    {
        const string key = @"\SOFTWARE\Microsoft\PowerShell\1\ShellIds\Microsoft.PowerShell";
        foreach (var hive in new [] { "HKEY_LOCAL_MACHINE", "HKEY_CURRENT_USER" })
            if (Registry.GetValue(hive + key, "ExecutionPolicy", null) != null) return "";
        // Only the local child process on an unconfigured PC. Group Policy
        // takes precedence. No registry writes or permanent policy changes.
        return "-ExecutionPolicy RemoteSigned ";
    }

    internal static Dictionary<string,object> Invoke(string action, string slot, string a, string b)
    {
        Verify();
        string extras = action == "Install" ? " -A " + (a == "-" ? "None" : a) + " -B " + (b == "-" ? "None" : b) : " -Slot " + slot;
        string stdout, stderr;
        int code = Run(LocalPolicy() + "-File \"" + Path.Combine(Root, "Control.ps1") + "\" -Action " + action + extras, out stdout, out stderr);
        if (code != 0) throw new KitError(code, stderr.Trim().Length == 0 ? "Windows stopped the operation." : stderr.Trim());
        var line = stdout.Split('\n').LastOrDefault(l => l.StartsWith("OPENRP "));
        return line == null ? null : Json.Deserialize<Dictionary<string,object>>(line.Substring(7).Trim());
    }

    static bool Trusted(StoreName name)
    {
        using (var store = new X509Store(name, StoreLocation.LocalMachine)) {
            store.Open(OpenFlags.ReadOnly | OpenFlags.OpenExistingOnly);
            return store.Certificates.Find(X509FindType.FindByThumbprint, Cert.Thumbprint, false).Count != 0;
        }
    }

    internal static object Trust()
    {
        try { return new { root = Trusted(StoreName.Root), publisher = Trusted(StoreName.TrustedPublisher) }; }
        catch { return null; }
    }

    internal static void Snapshot()
    {
        if (!Installed) return;
        try { Note("Snapshot", 0, Invoke("Snapshot","Preview",null,null)); }
        catch (Exception e) { Note("Snapshot", ErrorCode(e), null); }
    }

    internal static void Export(string filename)
    {
        Snapshot();
        using (var sha = SHA256.Create())
        using (var f = File.OpenRead(This.Location))
        using (var file = new FileStream(filename, FileMode.CreateNew, FileAccess.Write, FileShare.None))
        using (var zip = new ZipArchive(file, ZipArchiveMode.Create))
        using (var writer = new StreamWriter(zip.CreateEntry("OpenRP.json").Open(), new UTF8Encoding(false))) {
            const string nt = @"HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows NT\CurrentVersion";
            var report = new { schema = 1, build = Build, windows = Convert.ToInt32(Registry.GetValue(nt,"CurrentBuildNumber","0")),
                revision = Convert.ToInt32(Registry.GetValue(nt,"UBR",0)), architecture = "x64",
                installerSHA256 = BitConverter.ToString(sha.ComputeHash(f)).Replace("-",""),
                certificate = Cert.Thumbprint, expiresUTC = Cert.NotAfter.ToUniversalTime().ToString("o"),
                trust = Trust(), installedFiles = Installed, events = Events };
            writer.WriteLine(Json.Serialize(report));
        }
    }

    internal static int Maintain(string action, string a, string b)
    {
        var start = new ProcessStartInfo(This.Location, "--admin " + action + " " + a + " " + b) {
            Verb = "runas", UseShellExecute = true, WorkingDirectory = Environment.SystemDirectory };
        using (var p = Process.Start(start)) { p.WaitForExit(); return p.ExitCode; }
    }

    internal static bool Confirm(string question)
    {
        return MessageBox.Show(question, Title, MessageBoxButtons.YesNo, MessageBoxIcon.Question, MessageBoxDefaultButton.Button2) == DialogResult.Yes;
    }
    internal static int ErrorCode(Exception e)
    {
        return e is KitError ? ((KitError)e).Code : e.HResult;
    }
    static int Admin(string action, string a, string b)
    {
        if (!new WindowsPrincipal(WindowsIdentity.GetCurrent()).IsInRole(WindowsBuiltInRole.Administrator))
            throw new InvalidOperationException("Administrator approval is required.");
        if (action != "Install" && action != "Remove") return 2;
        a = Port(a); b = Port(b);
        if (action == "Install") {
            if (a != "-" && a == b) throw new ArgumentException("Choose two different printers.");
            if (!Lab && !Confirm("Install the OpenRP preview on this test PC?\n\nPaperless preview plus the following printers\nA     " + a + "\nB     " + b +
                "\n\nKeep the old queues idle. Nothing will print during setup.\n\nThis temporarily trusts a self-signed test certificate in the machine Root and Trusted Publishers stores, then removes that trust after driver registration. Use a dedicated test PC.\n\nCertificate " + Cert.Thumbprint)) return 1223;
            Stage();
        } else {
            if (!Lab && !Confirm("Remove OpenRP test queues, unused test ports, driver, package and remaining test trust?\n\nClose print settings and wait for all test jobs to finish first.")) return 1223;
            if (!Installed) return 0;
        }
        try { Invoke(action,"Preview",a,b); }
        catch {
            if (action == "Install") UndoStage();
            throw;
        }
        return 0;
    }

    [STAThread]
    static int Main(string[] args)
    {
        Application.EnableVisualStyles();
        Application.SetCompatibleTextRenderingDefault(false);
        Lab = Environment.GetEnvironmentVariable("RUNNER_ENVIRONMENT") == "github-hosted"
            && Environment.GetEnvironmentVariable("GITHUB_ACTIONS") == "true" && args.FirstOrDefault() == "--lab";
        try {
            if (args.Length == 0) { Application.Run(new Dashboard()); return 0; }
            if (Lab) {
                if (args[1] == "Smoke") {
                    using (var form = new Dashboard()) { form.Show(); form.Refresh(); form.Close(); }
                    return 0;
                }
                if (args[1] == "Report") {
                    var preview = Invoke("Preview","Preview",null,null);
                    using (var img = Dashboard.Decode(preview)) {
                        if (img.Width != 576 || img.Height != 800 || Convert.ToInt32(preview["feed"]) != 0 || (string)preview["cut"] != "none") throw new IOException("Wrong geometry.");
                    }
                    Note("Preview",0,preview["sha256"]);
                    Export(Path.Combine(Path.GetDirectoryName(This.Location),"report.zip"));
                    return 0;
                }
            }
            if (args.Length == 4 && (Lab || args[0] == "--admin")) return Admin(args[1],args[2],args[3]);
            return 2;
        } catch (Exception e) {
            int code = ErrorCode(e);
            if (Lab) File.WriteAllText(Path.Combine(Path.GetDirectoryName(This.Location),"test-error.txt"), e.ToString());
            else MessageBox.Show(e.Message + "\n\nCode " + code + ". Save diagnostics from the main window.", Title, MessageBoxButtons.OK, MessageBoxIcon.Warning);
            return code;
        }
    }
}
sealed class KitError : Exception
{
    internal readonly int Code;
    internal KitError(int code, string text) : base(text) { Code = code; }
}
