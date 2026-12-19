param(
    [string]$KeysToSend = "",
    [int]$ClickX = -1,
    [int]$ClickY = -1,
    [string]$OutputFile = "screenshot.png",
    [int]$WaitMs = 600
)

Add-Type -AssemblyName System.Drawing, System.Windows.Forms

$code = @"
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;

public class WinCapture {
    [DllImport("user32.dll")]
    public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);

    [DllImport("user32.dll")]
    public static extern bool SetForegroundWindow(IntPtr hWnd);

    [DllImport("user32.dll")]
    public static extern bool SetCursorPos(int X, int Y);

    [DllImport("user32.dll")]
    public static extern void mouse_event(uint dwFlags, uint dx, uint dy, uint cButtons, uint dwExtraInfo);

    public const uint MOUSEEVENTF_LEFTDOWN = 0x02;
    public const uint MOUSEEVENTF_LEFTUP = 0x04;

    [StructLayout(LayoutKind.Sequential)]
    public struct RECT {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
    }

    public static void ClickRel(IntPtr hWnd, int relX, int relY) {
        RECT rect;
        GetWindowRect(hWnd, out rect);
        int x = rect.Left + relX;
        int y = rect.Top + relY;
        SetCursorPos(x, y);
        System.Threading.Thread.Sleep(60);
        mouse_event(MOUSEEVENTF_LEFTDOWN, 0, 0, 0, 0);
        System.Threading.Thread.Sleep(60);
        mouse_event(MOUSEEVENTF_LEFTUP, 0, 0, 0, 0);
    }

    public static Bitmap CaptureScreenRect(IntPtr hWnd) {
        SetForegroundWindow(hWnd);
        System.Threading.Thread.Sleep(400);
        RECT rect;
        GetWindowRect(hWnd, out rect);
        int width = rect.Right - rect.Left;
        int height = rect.Bottom - rect.Top;
        if (width <= 0 || height <= 0) return null;
        Bitmap bmp = new Bitmap(width, height);
        using (Graphics g = Graphics.FromImage(bmp)) {
            g.CopyFromScreen(rect.Left, rect.Top, 0, 0, new Size(width, height), CopyPixelOperation.SourceCopy);
        }
        return bmp;
    }
}
"@
if (-not ([System.Management.Automation.PSTypeName]'WinCapture').Type) {
    Add-Type -TypeDefinition $code -ReferencedAssemblies System.Drawing, System.Windows.Forms
}

$wshell = New-Object -ComObject WScript.Shell
$p = Get-Process -Name feedmatrix -ErrorAction SilentlyContinue
if (-not $p) {
    Write-Error "FeedMatrix process not found!"
    exit 1
}

$wshell.AppActivate('FeedMatrix')
Start-Sleep -Milliseconds 300

if ($ClickX -ge 0 -and $ClickY -ge 0) {
    [WinCapture]::ClickRel($p.MainWindowHandle, $ClickX, $ClickY)
    Start-Sleep -Milliseconds $WaitMs
}

if ($KeysToSend) {
    $wshell.SendKeys($KeysToSend)
    Start-Sleep -Milliseconds $WaitMs
}

$bmp = [WinCapture]::CaptureScreenRect($p.MainWindowHandle)
if ($bmp) {
    $outDir = Split-Path $OutputFile -Parent
    if ($outDir -and -not (Test-Path $outDir)) {
        New-Item -ItemType Directory -Force -Path $outDir | Out-Null
    }
    $bmp.Save($OutputFile, [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
    Write-Output "Saved: $OutputFile"
} else {
    Write-Error "Failed to capture window."
}
