param(
    [string]$KeysToSend = "",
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

    [StructLayout(LayoutKind.Sequential)]
    public struct RECT {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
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
