"""Creates a fresh screenshot with dummy content for docs/screenshot.png.
Runs an isolated temporary environment so local settings/feeds are not touched.
"""

import os
import sys
import time
import json
import html
import shutil
import tempfile
import email.utils
import http.server
import threading
import subprocess
import ctypes
from ctypes import wintypes

here = os.path.dirname(os.path.abspath(__file__))
repo_root = os.path.dirname(os.path.dirname(here))
screenshot_path = os.path.join(repo_root, "docs", "screenshot.png")
exe_path = os.path.join(repo_root, "newsboard.exe")

# Win32 definitions
user32 = ctypes.windll.user32
gdi32 = ctypes.windll.gdi32
gdiplus = ctypes.windll.gdiplus
dwmapi = ctypes.windll.dwmapi

# DPI awareness so window bounds match physical pixels
try:
    ctypes.windll.shcore.SetProcessDpiAwareness(2)  # Per-monitor DPI aware
except Exception:
    user32.SetProcessDPIAware()

class GdiplusStartupInput(ctypes.Structure):
    _fields_ = [
        ("GdiplusVersion", wintypes.DWORD),
        ("DebugEventCallback", ctypes.c_void_p),
        ("SuppressBackgroundThread", wintypes.BOOL),
        ("SuppressExternalCodecs", wintypes.BOOL)
    ]

class GUID(ctypes.Structure):
    _fields_ = [
        ("Data1", wintypes.DWORD),
        ("Data2", wintypes.WORD),
        ("Data3", wintypes.WORD),
        ("Data4", ctypes.c_ubyte * 8)
    ]

CLSID_PNG = GUID(0x557cf406, 0x1a04, 0x11d3, (ctypes.c_ubyte * 8)(0x9a, 0x73, 0x00, 0x00, 0xf8, 0x1e, 0xf3, 0x2e))

feeds_data = {
    "tag": ("Beispiel Tagesblatt", [
        ("Stadtrat beschliesst Ausbau des Radwegenetzes bis 2030", "Der Stadtrat hat am Abend mit grosser Mehrheit ein Paket beschlossen, das 40 Kilometer neue Radwege und sichere Kreuzungen vorsieht.", 12),
        ("Hochwasserwarnung fuer das Flusstal aufgehoben", "Nach tagelangem Regen sinken die Pegel wieder. Die Behoerden geben Entwarnung, Aufraeumarbeiten beginnen.", 55),
        ("Neue Studie: Vier-Tage-Woche steigert Zufriedenheit", "Eine Untersuchung mit 60 Unternehmen zeigt weniger Krankmeldungen und gleichbleibende Produktivitaet.", 130),
        ("Bahn meldet Rekord bei Fahrgastzahlen im Regionalverkehr", "Das Deutschlandticket und neue Verbindungen sorgen fuer einen deutlichen Zuwachs im Vergleich zum Vorjahr.", 200)
    ]),
    "kurier": ("Demo Kurier", [
        ("Energieversorger kuendigt Solarpark mit 200 Megawatt an", "Auf einer ehemaligen Deponie soll einer der groessten Solarparks der Region entstehen. Baubeginn ist im Fruehjahr.", 25),
        ("Museum zeigt erstmals vollstaendige Sammlung des Malers", "Die Retrospektive vereint mehr als 150 Werke aus ueber dreissig Jahren und eroeffnet am Wochenende.", 80),
        ("Wetter: Sonniges Herbstwochenende nach nebligem Start", "Zum Wochenende steigen die Temperaturen auf bis zu 18 Grad, im Norden bleibt es teils wolkig.", 160),
        ("Uni startet kostenloses Programm fuer Quereinsteiger in der Pflege", "Das Angebot richtet sich an Berufswechsler und kombiniert Online-Kurse mit Praxisphasen.", 240)
    ]),
    "technik": ("Muster Technik", [
        ("Neuer Open-Source-Browser verspricht deutlich weniger Speicherverbrauch", "Die erste stabile Version setzt auf eine schlanke Rendering-Engine und startet in unter einer Sekunde.", 40),
        ("Forscher praesentieren Akku mit doppelter Laufzeit", "Der Prototyp nutzt eine neue Elektrodenschicht und laesst sich in unter zehn Minuten laden.", 95),
        ("Test: Die besten kabellosen Kopfhoerer unter 100 Euro", "Wir haben zwoelf Modelle verglichen: Klang, Geraeuschunterdrueckung und Akkulaufzeit im Praxistest.", 170),
        ("Sicherheitsluecke in beliebter Router-Firmware geschlossen", "Ein Update behebt eine kritische Schwachstelle. Nutzer sollten die Firmware zeitnah aktualisieren.", 220)
    ])
}

def generate_feeds():
    now = time.time()
    for key, (name, items) in feeds_data.items():
        x = [
            '<?xml version="1.0" encoding="utf-8"?><rss version="2.0"><channel>',
            f'<title>{name}</title><link>http://127.0.0.1:8099/{key}</link><description>{name}</description>'
        ]
        for i, (t, d, mins) in enumerate(items):
            img = '<enclosure url="http://127.0.0.1:8099/radweg.jpg" type="image/jpeg" length="1"/>' if (key, i) == ('tag', 0) else ''
            x.append(
                f'<item><title>{html.escape(t)}</title><link>http://127.0.0.1:8099/{key}/{i}</link>'
                f'<guid>{key}-{i}-{int(now)}</guid><pubDate>{email.utils.formatdate(now - mins * 60)}</pubDate>'
                f'<description>{html.escape(d)}</description>{img}</item>'
            )
        x.append('</channel></rss>')
        with open(os.path.join(here, key + ".xml"), "w", encoding="utf-8") as f:
            f.write("".join(x))

def start_server():
    class QuietHandler(http.server.SimpleHTTPRequestHandler):
        def __init__(self, *args, **kwargs):
            super().__init__(*args, directory=here, **kwargs)
        def log_message(self, *args):
            pass

    server = http.server.ThreadingHTTPServer(("127.0.0.1", 8099), QuietHandler)
    server_thread = threading.Thread(target=server.serve_forever, daemon=True)
    server_thread.start()
    return server

def find_window_for_pid(pid):
    found = []
    def enum_cb(hwnd, lparam):
        proc_id = wintypes.DWORD()
        user32.GetWindowThreadProcessId(hwnd, ctypes.byref(proc_id))
        if proc_id.value == pid:
            class_name = (ctypes.c_wchar * 256)()
            user32.GetClassNameW(hwnd, class_name, 256)
            if class_name.value == "NewsboardWindow":
                found.append(hwnd)
                return False
        return True

    WNDENUMPROC = ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HWND, wintypes.LPARAM)
    cb = WNDENUMPROC(enum_cb)
    user32.EnumWindows(cb, 0)
    return found[0] if found else None

def capture_window_to_png(hwnd, target_png):
    # Bring to foreground and ensure rendered
    user32.ShowWindow(hwnd, 5)  # SW_SHOW
    user32.SetForegroundWindow(hwnd)
    time.sleep(0.5)

    # Get bounds
    rect = wintypes.RECT()
    DWMWA_EXTENDED_FRAME_BOUNDS = 9
    hr = dwmapi.DwmGetWindowAttribute(hwnd, DWMWA_EXTENDED_FRAME_BOUNDS, ctypes.byref(rect), ctypes.sizeof(rect))
    if hr != 0:
        user32.GetWindowRect(hwnd, ctypes.byref(rect))

    w = rect.right - rect.left
    h = rect.bottom - rect.top
    print(f"Window bounds: ({rect.left}, {rect.top}) - size: {w}x{h}")

    # Capture from screen DC
    hdc_screen = user32.GetDC(0)
    hdc_mem = gdi32.CreateCompatibleDC(hdc_screen)
    hbm = gdi32.CreateCompatibleBitmap(hdc_screen, w, h)
    old_bm = gdi32.SelectObject(hdc_mem, hbm)

    gdi32.BitBlt(hdc_mem, 0, 0, w, h, hdc_screen, rect.left, rect.top, 0x00CC0020)  # SRCCOPY

    # Init GDI+ and save PNG
    token = ctypes.c_void_p()
    startup_input = GdiplusStartupInput(1, None, False, False)
    gdiplus.GdiplusStartup(ctypes.byref(token), ctypes.byref(startup_input), None)

    p_image = ctypes.c_void_p()
    gdiplus.GdipCreateBitmapFromHBITMAP(hbm, 0, ctypes.byref(p_image))
    status = gdiplus.GdipSaveImageToFile(p_image, ctypes.c_wchar_p(target_png), ctypes.byref(CLSID_PNG), None)

    gdiplus.GdipDisposeImage(p_image)
    gdiplus.GdiplusShutdown(token)

    gdi32.SelectObject(hdc_mem, old_bm)
    gdi32.DeleteObject(hbm)
    gdi32.DeleteDC(hdc_mem)
    user32.ReleaseDC(0, hdc_screen)

    if status != 0:
        raise RuntimeError(f"GdipSaveImageToFile failed with status {status}")

def main():
    if not os.path.isfile(exe_path):
        print(f"Error: {exe_path} not found. Please compile newsboard first.", file=sys.stderr)
        sys.exit(1)

    print("1. Generating fresh dummy feeds...")
    generate_feeds()

    print("2. Starting local dummy feed server on http://127.0.0.1:8099...")
    server = start_server()

    temp_root = tempfile.mkdtemp(prefix="newsboard_shot_")
    appdata_dir = os.path.join(temp_root, "appdata")
    nb_dir = os.path.join(appdata_dir, "newsboard")
    os.makedirs(nb_dir, exist_ok=True)

    try:
        feeds_cfg = {
            "categories": [],
            "feeds": [
                {"url": "http://127.0.0.1:8099/tag.xml", "name": "Beispiel Tagesblatt", "category": "", "enabled": True},
                {"url": "http://127.0.0.1:8099/kurier.xml", "name": "Demo Kurier", "category": "", "enabled": True},
                {"url": "http://127.0.0.1:8099/technik.xml", "name": "Muster Technik", "category": "", "enabled": True}
            ]
        }
        with open(os.path.join(nb_dir, "feeds.json"), "w", encoding="utf-8") as f:
            json.dump(feeds_cfg, f, indent=2)

        settings_cfg = {
            "refreshMinutes": 10,
            "feedTimeoutSec": 15,
            "userAgent": "Newsboard/1.0",
            "proxy": "",
            "parallelRequests": 6,
            "maxItemsPerFeed": 30,
            "minTeaserChars": 0,
            "heroMaxAgeHours": 24,
            "heroHoldHours": 3,
            "heroBreakScore": 10,
            "heroAgePenaltyPct": 25,
            "subRows": 6,
            "windowX": 150,
            "windowY": 100,
            "windowW": 520,
            "windowH": 640,
            "alwaysOnTop": True,
            "windowOpacity": 100,
            "theme": "dark",
            "language": "de",
            "feedDaemon": "never",
            "ai": {"enabled": False}
        }
        with open(os.path.join(nb_dir, "settings.json"), "w", encoding="utf-8") as f:
            json.dump(settings_cfg, f, indent=2)

        print("3. Launching newsboard.exe with isolated profile...")
        env = os.environ.copy()
        env["APPDATA"] = appdata_dir
        proc = subprocess.Popen([exe_path], env=env)

        # Wait for window
        print("4. Waiting for window and feeds to fetch and render...")
        hwnd = None
        for _ in range(50):
            hwnd = find_window_for_pid(proc.pid)
            if hwnd:
                break
            time.sleep(0.1)

        if not hwnd:
            raise RuntimeError(f"NewsboardWindow for PID {proc.pid} was not found within 5 seconds")

        # Wait until articles.json exists and has all 12 articles
        articles_json = os.path.join(nb_dir, "articles.json")
        for _ in range(60):
            if os.path.exists(articles_json):
                try:
                    with open(articles_json, "r", encoding="utf-8") as f:
                        data = json.load(f)
                        if len(data) >= 12:
                            break
                except Exception:
                    pass
            time.sleep(0.1)

        # Give 2.5 seconds for image decode and animations to settle
        time.sleep(2.5)

        print("5. Capturing screenshot...")
        capture_window_to_png(hwnd, screenshot_path)
        print(f"Successfully saved screenshot to: {screenshot_path}")

        # Graceful close
        user32.PostMessageW(hwnd, 0x0010, 0, 0)  # WM_CLOSE
        try:
            proc.wait(timeout=3)
        except subprocess.TimeoutExpired:
            proc.terminate()

    finally:
        print("6. Cleaning up...")
        server.shutdown()
        shutil.rmtree(temp_root, ignore_errors=True)
        for key in feeds_data.keys():
            xml_file = os.path.join(here, key + ".xml")
            if os.path.exists(xml_file):
                try:
                    os.remove(xml_file)
                except OSError:
                    pass

    print("Done!")

if __name__ == "__main__":
    main()
