// Windows UI smoke test. Only the dedicated DocumentProperties thread's windows
// are eligible. No desktop capture, active-window selection or keyboard input.
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

namespace OpenRP
{
    public static class Dialog
    {
        private const int DM_IN_PROMPT = 4, IDCANCEL = 2, WM_CLOSE = 0x10, BM_CLICK = 0xF5;
        private const int TVM_GETNEXTITEM = 0x110A, TVM_GETITEMW = 0x113E, TVM_EXPAND = 0x1102;
        private const int TVGN_ROOT = 0, TVGN_NEXT = 1, TVGN_CHILD = 4, TVE_EXPAND = 2;
        private static readonly IntPtr Zero = IntPtr.Zero;

        [StructLayout(LayoutKind.Sequential)]
        private struct Rect { public int left, top, right, bottom; }

        [StructLayout(LayoutKind.Sequential)]
        private struct TreeItem
        {
            public int mask;
            public IntPtr item;
            public int state, stateMask;
            public IntPtr text;
            public int length, image, selectedImage, children;
            public IntPtr data;
        }

        [DllImport("winspool.drv", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern bool OpenPrinter(string name, out IntPtr printer, IntPtr defaults);
        [DllImport("winspool.drv")] private static extern bool ClosePrinter(IntPtr printer);
        [DllImport("winspool.drv", CharSet = CharSet.Unicode)]
        private static extern int DocumentProperties(IntPtr owner, IntPtr printer, string name,
                                                     IntPtr output, IntPtr input, int flags);
        private delegate bool Visit(IntPtr hwnd, IntPtr context);
        [DllImport("kernel32.dll")] private static extern uint GetCurrentThreadId();
        [DllImport("kernel32.dll")] private static extern uint GetCurrentProcessId();
        [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint process);
        [DllImport("user32.dll")] private static extern bool EnumThreadWindows(uint id, Visit fn, IntPtr arg);
        [DllImport("user32.dll")] private static extern bool EnumChildWindows(IntPtr hwnd, Visit fn, IntPtr arg);
        [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr hwnd);
        [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr hwnd, out Rect r);
        [DllImport("user32.dll")] private static extern bool PrintWindow(IntPtr hwnd, IntPtr dc, uint flags);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern int GetWindowText(IntPtr hwnd, StringBuilder text, int max);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern int GetClassName(IntPtr hwnd, StringBuilder text, int max);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern bool PostMessage(IntPtr hwnd, int code, IntPtr w, IntPtr l);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern IntPtr SendMessage(IntPtr hwnd, int code, IntPtr w, IntPtr l);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern IntPtr SendMessage(IntPtr hwnd, int code, IntPtr w, ref TreeItem l);

        private static string Text(IntPtr hwnd, bool className = false)
        {
            var s = new StringBuilder(512);
            if (className) GetClassName(hwnd, s, s.Capacity);
            else GetWindowText(hwnd, s, s.Capacity);
            return s.ToString().Replace("&", "");
        }

        private static IntPtr WaitFor(uint thread, IntPtr parent, string kind, string prefix, IntPtr skip)
        {
            IntPtr result = Zero;
            Visit match = delegate(IntPtr h, IntPtr arg) {
                uint pid;
                if (h == skip || GetWindowThreadProcessId(h, out pid) != thread || pid != GetCurrentProcessId() ||
                    !IsWindowVisible(h) || !Text(h, true).Equals(kind, StringComparison.OrdinalIgnoreCase) ||
                    !Text(h).StartsWith(prefix, StringComparison.OrdinalIgnoreCase)) return true;
                result = h;
                return false;
            };
            for (int i = 0; i < 60; i++) {
                Thread.Sleep(100);
                if (parent == Zero) EnumThreadWindows(thread, match, Zero);
                else EnumChildWindows(parent, match, Zero);
                if (result != Zero) return result;
            }
            throw new InvalidOperationException("No visible " + kind + " " + prefix + " on our print dialog.");
        }

        private static void Save(IntPtr hwnd, string folder, string name)
        {
            Rect r;
            if (!GetWindowRect(hwnd, out r)) throw new InvalidOperationException("No dialog bounds.");
            using (var bmp = new Bitmap(r.right - r.left, r.bottom - r.top, PixelFormat.Format24bppRgb))
            {
                using (var g = Graphics.FromImage(bmp))
                {
                    IntPtr dc = g.GetHdc();
                    try { if (!PrintWindow(hwnd, dc, 0)) throw new InvalidOperationException("PrintWindow failed."); }
                    finally { g.ReleaseHdc(dc); }
                }
                int dark = 0, light = 0;
                for (int x = 0; x < bmp.Width; x += 3)
                    for (int y = 0; y < bmp.Height; y += 3)
                        if (bmp.GetPixel(x, y).GetBrightness() < 0.5) dark++; else light++;
                if (Math.Min(dark, light) < 80) throw new InvalidOperationException("Empty window rendering.");
                using (var stream = File.Open(Path.Combine(folder, name), FileMode.CreateNew))
                    bmp.Save(stream, ImageFormat.Png);
                Console.WriteLine("Captured {0} ({1}x{2})", Text(hwnd), bmp.Width, bmp.Height);
            }
        }

        // All controls are in this process. Read and expand tree parents only.
        private static void ReadTree(IntPtr tree, IntPtr item, List<string> labels)
        {
            while (item != Zero)
            {
                IntPtr buffer = Marshal.AllocHGlobal(1024);
                var entry = new TreeItem { mask = 1, item = item, length = 512, text = buffer };
                try
                {
                    if (SendMessage(tree, TVM_GETITEMW, Zero, ref entry) == Zero)
                        throw new InvalidOperationException("Cannot read option label.");
                    labels.Add(Marshal.PtrToStringUni(entry.text));
                }
                finally { Marshal.FreeHGlobal(buffer); }
                IntPtr child = SendMessage(tree, TVM_GETNEXTITEM, (IntPtr)TVGN_CHILD, item);
                if (child != Zero)
                {
                    SendMessage(tree, TVM_EXPAND, (IntPtr)TVE_EXPAND, item);
                    ReadTree(tree, child, labels);
                }
                item = SendMessage(tree, TVM_GETNEXTITEM, (IntPtr)TVGN_NEXT, item);
            }
        }

        public static void Check(string name, string folder)
        {
            IntPtr printer;
            if (!OpenPrinter(name, out printer, Zero))
                throw new InvalidOperationException("OpenPrinter failed: " + Marshal.GetLastWin32Error());
            uint thread = 0;
            int status = -1;
            var ui = new Thread(delegate() {
                thread = GetCurrentThreadId();
                try { status = DocumentProperties(Zero, printer, name, Zero, Zero, DM_IN_PROMPT); }
                finally { ClosePrinter(printer); }
            });
            ui.IsBackground = true;
            ui.SetApartmentState(ApartmentState.STA);
            ui.Start();
            if (!SpinWait.SpinUntil(delegate { return thread != 0; }, 3000)) throw new TimeoutException();
            var labels = new List<string>();
            IntPtr main = WaitFor(thread, Zero, "#32770", "", Zero);
            try
            {
                IntPtr button = WaitFor(thread, main, "Button", "Advanced", Zero);
                Save(main, folder, "preferences.png");
                if (!PostMessage(button, BM_CLICK, Zero, Zero)) throw new InvalidOperationException("Advanced failed.");
                IntPtr advanced = WaitFor(thread, Zero, "#32770", "", main);
                try
                {
                    IntPtr tree = WaitFor(thread, advanced, "SysTreeView32", "", Zero);
                    ReadTree(tree, SendMessage(tree, TVM_GETNEXTITEM, (IntPtr)TVGN_ROOT, Zero), labels);
                    Console.WriteLine("Windows Advanced Options: {0}", String.Join(" | ", labels));
                    Save(advanced, folder, "advanced.png");
                }
                finally
                {
                    PostMessage(advanced, WM_CLOSE, Zero, Zero);
                    SpinWait.SpinUntil(delegate { return !IsWindowVisible(advanced); }, 3000);
                }
            }
            finally { PostMessage(main, WM_CLOSE, Zero, Zero); }
            if (!ui.Join(5000) || status != IDCANCEL)
                throw new InvalidOperationException("DocumentProperties did not cancel. Status " + status);
            string all = String.Join("\n", labels);
            foreach (string feature in new[] {"Paper Size", "Halftone", "Extra feed at end of job", "Cutter at end of job"})
                if (all.IndexOf(feature, StringComparison.OrdinalIgnoreCase) < 0)
                    throw new InvalidOperationException("Missing Advanced setting " + feature);
        }
    }
}
