using System;
using System.Collections.Generic;
using System.Drawing;
using System.IO;
using System.Threading.Tasks;
using System.Windows.Forms;

sealed class Dashboard : Form
{
    readonly ComboBox a, b;
    readonly Label status, headline;
    readonly Button install, remove, export;
    readonly Dictionary<Button,string> tests = new Dictionary<Button,string>();
    readonly ListBox history;
    bool busy;

    Label Caption(string text, int x, int y, int w, int h, float size, bool bold)
    {
        var c = new Label { Text = text, Left = x, Top = y, Width = w, Height = h,
            Font = new Font("Segoe UI",size,bold ? FontStyle.Bold : FontStyle.Regular),
            ForeColor = Color.FromArgb(31,54,72) };
        Controls.Add(c);
        return c;
    }

    Button ButtonAt(string text, int x, int y, int width, Action click)
    {
        var c = new Button { Text = text, Left = x, Top = y, Width = width, Height = 35,
            BackColor = Color.FromArgb(233,240,244), ForeColor = Color.FromArgb(18,53,76),
            FlatStyle = FlatStyle.Flat, Cursor = Cursors.Hand };
        c.FlatAppearance.BorderSize = 0;
        c.Click += (s,e) => click();
        Controls.Add(c);
        return c;
    }

    ComboBox Destination(string slot, int x)
    {
        Caption(slot, x, 142, 28, 30, 11, true);
        var c = new ComboBox { Top = 141, Left = x+27, Width = 176, MaxLength = 64 };
        Controls.Add(c);
        return c;
    }

    internal Dashboard()
    {
        Text = "OpenRP Test   /   RP332";
        Font = new Font("Segoe UI",10);
        AutoScaleMode = AutoScaleMode.Dpi;
        ClientSize = new Size(708,584);
        FormBorderStyle = FormBorderStyle.FixedSingle;
        MaximizeBox = false;
        StartPosition = FormStartPosition.CenterScreen;
        BackColor = Color.White;
        AutoScroll = true;
        AutoScrollMinSize = ClientSize;
        var area = Screen.FromControl(this).WorkingArea;
        Size = new Size(Math.Min(Width, area.Width), Math.Min(Height, area.Height));
        headline = Caption("OpenRP    /    RP332", 24,16,450,40,19,true);
        Caption("x64    /    " + Kit.Build, 494,29,200,24,9,false).TextAlign = ContentAlignment.TopRight;
        Caption("1    Connect printers",24,66,500,27,12,true);
        Caption("Pick a USB port or type a printer IPv4 address for RAW 9100. Leave both blank for a paperless test.\nOnly use a test PC. Keep existing queues idle. To change ports later, uninstall and set up again.",24,94,667,46,10,false);
        a = Destination("A",24);
        b = Destination("B",243);
        install = ButtonAt("Install test driver",468,137,216,() => Run("Install","Preview"));
        install.BackColor = Color.FromArgb(0,103,97);
        install.ForeColor = Color.White;

        Caption("2    Test output",24,194,460,28,12,true);
        Caption("Use Advanced in Preferences. Windows jobs use those settings. RAW sends a fixed receipt.",24,222,662,31,10,false);
        foreach (string item in new [] { "Preview","A","B" }) {
            string slot = item;
            int y = slot == "Preview" ? 253 : (slot == "A" ? 297 : 341);
            Caption(slot == "Preview" ? "Paperless" : "OpenRP Test " + slot,24,y+6,154,25,10,true);
            tests.Add(ButtonAt("Preferences",176,y,148,() => Run("Preferences",slot)),slot);
            if (slot == "Preview") {
                var preview = ButtonAt("Preview Windows output   /   no paper",334,y,350,() => Run("Preview",slot));
                tests.Add(preview,slot);
            } else {
                tests.Add(ButtonAt("Print Windows",334,y,170,() => Run("GDI",slot)),slot);
                tests.Add(ButtonAt("Print RAW",514,y,170,() => Run("RAW",slot)),slot);
            }
        }
        Caption("3    Save this session",24,398,280,26,12,true);
        status = Caption("",267,400,416,26,10,true);
        status.TextAlign = ContentAlignment.TopRight;
        history = new ListBox { Left = 24, Top = 434, Width = 660, Height = 80, IntegralHeight = false,
            BorderStyle = BorderStyle.None, BackColor = Color.FromArgb(244,248,250), HorizontalScrollbar = true };
        Controls.Add(history);
        export = ButtonAt("Save diagnostics ZIP",24,528,205,() => Run("Export","Preview"));
        Caption("Local only. Review before sharing.",241,535,280,26,9,false);
        remove = ButtonAt("Uninstall",536,528,148,() => Run("Remove","Preview"));
        FormClosing += (s,e) => { if (busy) e.Cancel = true; };
        Shown += async (s,e) => {
            if (Kit.Lab || Kit.Installed) return;
            try {
                var ports = await Task.Run(() => Kit.Usb());
                if (!IsDisposed) { a.Items.AddRange(ports); b.Items.AddRange(ports); }
            } catch { if (!IsDisposed) Line("USB list unavailable. You can type a verified port such as USB001."); }
        };
        Line("Test certificate expires " + Kit.Cert.NotAfter.ToString("yyyy-MM-dd HH:mm") + " local time. Nothing is sent automatically.");
        RefreshState();
    }

    void Line(string message)
    {
        history.Items.Add(DateTime.Now.ToString("HH:mm:ss") + "     " + message);
        history.TopIndex = history.Items.Count-1;
    }

    void RefreshState()
    {
        bool installed = Kit.Installed;
        a.Enabled = b.Enabled = install.Enabled = !busy && !installed;
        remove.Enabled = !busy && installed;
        export.Enabled = !busy;
        var slots = new Dictionary<string,string>();
        if (installed && !busy) {
            try {
                // Display destinations locally. They never enter the event log.
                var raw = File.ReadAllText(Path.Combine(Kit.Root,"queues.json"));
                foreach (var q in Kit.Json.Deserialize<Dictionary<string,object>[]>(raw)) {
                    string ip = (string)q["Address"];
                    slots.Add((string)q["Slot"], String.IsNullOrEmpty(ip) ? (string)q["Port"] : ip);
                }
            } catch { slots.Clear(); }
            a.Text = slots.ContainsKey("A") ? slots["A"] : "";
            b.Text = slots.ContainsKey("B") ? slots["B"] : "";
        }
        foreach (var pair in tests) pair.Key.Enabled = !busy && slots.ContainsKey(pair.Value);
        status.Text = busy ? "Working... please keep this window open" :
            (installed ? (slots.Count > 0 ? "Ready   /   " + (slots.Count - 1) + " physical queues" : "Setup incomplete. Retry Uninstall.") : "Ready for setup");
        UseWaitCursor = busy;
    }

    internal static Bitmap Decode(Dictionary<string,object> data)
    {
        using (var s = new MemoryStream(Convert.FromBase64String((string)data["image"])))
        using (var image = Image.FromStream(s)) return new Bitmap(image);
    }

    void Preview(Dictionary<string,object> data)
    {
        using (var image = Decode(data))
        using (var window = new Form()) {
            string size = image.Width + " x " + image.Height + " dots   /   feed " + data["feed"] + "   /   cut " + data["cut"];
            Kit.Note("Preview",0,new { image.Width, image.Height, sha256 = data["sha256"], feed = data["feed"], cut = data["cut"] });
            Line("Paperless    " + size);
            window.Text = "Windows output   /   " + size;
            window.StartPosition = FormStartPosition.CenterParent;
            window.ClientSize = new Size(545,560);
            window.BackColor = Color.FromArgb(224,233,238);
            window.Controls.Add(new PictureBox { Image = image, Dock = DockStyle.Fill, SizeMode = PictureBoxSizeMode.Zoom });
            window.ShowDialog(this);
        }
    }

    async void Run(string action, string slot)
    {
        if (busy) return;
        try {
            string targetA = "-", targetB = "-", filename = "";
            if (action == "Install") {
                targetA = Kit.Port(a.Text); targetB = Kit.Port(b.Text);
                if (targetA != "-" && targetA == targetB) throw new ArgumentException("Pick two different destinations.");
            }
            if (action == "Export") {
                using (var dialog = new SaveFileDialog { Filter = "OpenRP diagnostics|*.zip",
                    FileName = "OpenRP-logs-" + DateTime.Now.ToString("yyyyMMdd-HHmmss") + ".zip", OverwritePrompt = false }) {
                    if (dialog.ShowDialog(this) != DialogResult.OK) return;
                    filename = dialog.FileName;
                    if (File.Exists(filename)) throw new IOException("Choose a new ZIP file.");
                }
            }
            if ((action == "GDI" || action == "RAW") && !Kit.Confirm("Send one test receipt to OpenRP Test " + slot + " (" + (slot == "A" ? a.Text : b.Text) + ")?\n\n" +
                (action == "GDI" ? "Uses current Windows preferences, including the cutter if enabled." : "RAW feeds 80 units and sends no cut command.") +
                "\nCheck the destination and keep hands clear.")) return;
            busy = true;
            RefreshState();
            string title = action + (slot == "Preview" ? "" : "  /  " + slot);
            Line(title + " ...");
            var result = await Task.Run(() => {
                if (action == "Export") { Kit.Export(filename); return null; }
                if (action == "Remove" || action == "Install") {
                    if (action == "Remove") Kit.Snapshot();
                    int rc = Kit.Maintain(action,targetA,targetB);
                    Kit.Note(action,rc,Kit.Trust());
                    if (rc != 0) throw new KitError(rc,rc == 1223 ? "Cancelled." : "Check the setup error and save diagnostics. If files remain, retry Uninstall.");
                    return null;
                }
                var data = Kit.Invoke(action,slot,null,null);
                if (action != "Preview") Kit.Note(action,0,new {slot,data});
                if (action == "GDI" || action == "RAW" || action == "Preferences") Kit.Snapshot();
                return data;
            });
            switch (action) {
                case "Preview": Preview(result); break;
                case "Install": Line("Installed. Check your Windows default printer. Try the paperless preview first."); break;
                case "Remove": Line("Uninstalled. You can still save this session before closing."); break;
                case "Export": Line("ZIP saved locally. Send it with photos of the test slips."); break;
                case "Preferences": Line("Preferences closed. Check Advanced before printing."); break;
                default: Line(title + " submitted. Look for run " + result["run"] + " on the correct printer."); break;
            }
        } catch (Exception e) {
            int code = Kit.ErrorCode(e);
            Kit.Note(action + " error",code,new { slot });
            Line(action + " stopped (" + code + "). Save the ZIP before closing.");
            MessageBox.Show(this,e.Message,Kit.Title,MessageBoxButtons.OK,MessageBoxIcon.Information);
        } finally { busy = false; RefreshState(); }
    }
}
