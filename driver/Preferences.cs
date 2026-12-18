// Test-only Win32 drawing. No spooler configuration or driver-specific DEVMODE offsets.
using System;
using System.ComponentModel;
using System.Threading.Tasks;
using System.Runtime.InteropServices;

namespace OpenRP
{
    public static class Capture
    {
        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        private struct DocInfo
        {
            public int size;
            public string title, output, dataType;
            public uint flags;
        }

        [DllImport("gdi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern IntPtr CreateDC(string driver, string device, string output, byte[] devmode);
        [DllImport("gdi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern int StartDoc(IntPtr dc, ref DocInfo info);
        [DllImport("gdi32.dll", SetLastError = true)]
        private static extern int GetDeviceCaps(IntPtr dc, int index);
        [DllImport("gdi32.dll", SetLastError = true)]
        private static extern int StartPage(IntPtr dc);
        [DllImport("gdi32.dll", SetLastError = true)]
        private static extern bool PatBlt(IntPtr dc, int x, int y, int w, int h, int mode);
        [DllImport("gdi32.dll", SetLastError = true)]
        private static extern IntPtr CreateSolidBrush(int color);
        [DllImport("gdi32.dll", SetLastError = true)]
        private static extern IntPtr SelectObject(IntPtr dc, IntPtr obj);
        [DllImport("gdi32.dll")]
        private static extern bool DeleteObject(IntPtr obj);
        [DllImport("gdi32.dll", SetLastError = true)]
        private static extern int EndPage(IntPtr dc);
        [DllImport("gdi32.dll", SetLastError = true)]
        private static extern int EndDoc(IntPtr dc);
        [DllImport("gdi32.dll")]
        private static extern int AbortDoc(IntPtr dc);
        [DllImport("gdi32.dll")]
        private static extern bool DeleteDC(IntPtr dc);

        private static void Check(bool ok, string call)
        {
            if (!ok) throw new Win32Exception(Marshal.GetLastWin32Error(), call + " failed");
        }

        private static void Draw(IntPtr dc, int page)
        {
            const int BLACKNESS = 0x42, PATCOPY = 0x00F00021;
            Check(PatBlt(dc, 32, 32, 2, 64, BLACKNESS), "stripe");
            Check(PatBlt(dc, 128, 32, 4, 40, BLACKNESS), "stripe");
            Check(PatBlt(dc, 272 - 64 * page, 288, 48, 32, BLACKNESS), "page marker");
            for (int i = 0; i < 8; i++)
            {
                IntPtr shade = CreateSolidBrush((16 + 32 * i) * 0x010101);
                Check(shade != IntPtr.Zero, "CreateSolidBrush");
                IntPtr old = SelectObject(dc, shade);
                try
                {
                    Check(old != IntPtr.Zero, "SelectObject");
                    Check(PatBlt(dc, 32 + 40 * i, 128, 40, 96, PATCOPY), "gray wedge");
                }
                finally
                {
                    if (old != IntPtr.Zero) SelectObject(dc, old);
                    DeleteObject(shade);
                }
            }
        }

        // The loopback test passes two job-specific DEVMODEs prepared on
        // Windows. Neither thread depends on the system default printer.
        public static Task RenderPair(string queueA, byte[] a, string queueB, byte[] b)
        {
            return Task.WhenAll(
                Task.Run(() => Render(queueA, null, a, 2)),
                Task.Run(() => Render(queueB, null, b, 1)));
        }

        // DOCINFO.lpszOutput supplies a local filename in lieu of the FILE: dialog.
        public static void Render(string name, string output, byte[] devmode, int pages)
        {
            var info = new DocInfo {
                size = Marshal.SizeOf(typeof(DocInfo)), title = "OpenRP GDI probe", output = output
            };
            IntPtr dc = CreateDC(null, name, null, devmode);
            Check(dc != IntPtr.Zero, "CreateDC");
            bool started = false;
            try
            {
                Console.WriteLine("GDI {0}x{1} printable, offset {2},{3}, dpi {4}x{5}",
                    GetDeviceCaps(dc, 8), GetDeviceCaps(dc, 10), GetDeviceCaps(dc, 112),
                    GetDeviceCaps(dc, 113), GetDeviceCaps(dc, 88), GetDeviceCaps(dc, 90));
                Check(StartDoc(dc, ref info) > 0, "StartDoc");
                started = true;
                for (int page = 0; page < pages; page++)
                {
                    Check(StartPage(dc) > 0, "StartPage");
                    Draw(dc, page);
                    Check(EndPage(dc) > 0, "EndPage");
                }
                Check(EndDoc(dc) > 0, "EndDoc");
                started = false;
            }
            finally
            {
                if (started) AbortDoc(dc);
                DeleteDC(dc);
            }
        }
    }
}
