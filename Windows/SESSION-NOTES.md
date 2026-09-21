# Session-Notizen (21.09.2026) – Windows-Version

Zum Weitermachen. Alles unten ist committet (Branch `d2d`, letzter Commit `4889704`), außer die in "Offen" genannten Dinge.

## Build & Test – wichtig
- Build (aus `Windows/`):
  `nim c --app:gui --parallelBuild:0 --nimcache:C:/tmp/nimcache_ticker_dev -o:midashigawa.exe src/midashigawa.nim`
  (`build-dev.bat` lässt sich aus der Claude-Shell nicht starten; direkt `nim` in PowerShell benutzen.)
- **Läuft noch eine Instanz, ist `midashigawa.exe` gesperrt** ("Permission denied" beim Linken) und man testet unbemerkt die alte exe.
  Vor jedem Build beenden (Menü "Quit" oder `Stop-Process -Name midashigawa`), danach Zeitstempel der exe prüfen.
- Diagnose: `%APPDATA%\midashigawa\diag.log` (`diagLog` aus `tickerwindow/state.nim`). Debug-Zeilen immer wieder entfernen.
- Screenshot des Tickers: Fensterposition steht in `config.json` (`windowX`/`windowY`, kann auf dem zweiten Monitor liegen); `CopyFromScreen` auf diesen Bereich.
- Git auf dem Z:-Laufwerk (Samba): Dateien, die Linux/WSL angelegt hat, sind für Windows-Git evtl. nicht beschreibbar (`unable to append to .git/logs/...`).
  `icacls` hilft nicht; Datei kopieren, Original löschen, Kopie zurückbenennen.

## Was gemacht wurde
**Ticker / Verhalten**
- Scrollen stand nach dem Verschieben still (Hamburger-Menü tot): Ursache war das System-Modal-Move-Loop
  (`WM_NCLBUTTONDOWN/HTCAPTION`); bei schnellem Drag/Loslassen/Klick blieb `dragging` hängen.
  Jetzt eigener Drag unter Mausfang (`SetCapture`, `SetWindowPos`, `WM_CAPTURECHANGED`) in `tickerwindow/wndproc.nim`.
  Zusätzlich `healStuckInput` (render.nim): Render-Thread korrigiert hängendes hover/drag anhand `GetCursorPos`/`GetAsyncKeyState`.
  Resize an den Rändern läuft weiter über das System (`WM_EXITSIZEMOVE`, Leave-Tracking wird neu gestartet).
- Move-Cursor schon nach 300 ms Halten (`TIMER_HOLD`, `HoldMs` in state.nim).
- Trenner (Punkt) zwischen Headlines: horizontal in der Lücke zentriert (`separatorW = dotRadius*2 + 30`, fonts.nim), vertikal auf halber x-Höhe
  (`dotCy` aus der DirectWrite-Grundlinie, fonts.nim), nicht auf der Mitte der Zeilenbox.
- Position/Größe wird nach Verschieben/Größenänderung automatisch gespeichert; Menüpunkt "Save Position" entfernt (Doku angepasst).
- Neue Option: Zeitstempel hinter Headlines = `TimestampMode` (`none`/`added`/`publish`) in `config.nim`,
  JSON-Key `timestampMode`; alte Bools `showAddedTime`/`showPublishedTime` werden beim Laden migriert.
  Fehlendes Veröffentlichungsdatum -> Fallback auf "zuerst gesehen". Format weiter nur `HH:mm`.

**Rendering (Direct2D/DirectComposition statt GDI+, Branch `d2d`)**
- Kein `UpdateLayeredWindow`/`DwmFlush` mehr. Das Fenster ist `WS_EX_NOREDIRECTIONBITMAP`; eine DXGI-Flip-Swapchain (`CreateSwapChainForComposition`,
  premultiplied alpha) hängt über DirectComposition daran. Text wird jeden Frame per DirectWrite/D2D an der Bruchteil-Scrollposition gezeichnet
  (`DrawTextLayout` mit NO_SNAP, Graustufen-AA); der Pixel-Strip-Cache ist weg.
- `tickerwindow/gpu.nim`: handgeschriebene COM-Vtable-Bindings (winim hat keine für D3D11/D2D/DXGI/DWrite/DComp), `Gpu`-Objekt, Device-/Swapchain-Aufbau, Resize.
  Vtable-Indizes sind gegen die mingw-Header geprüft (`offsetof` auf die `*Vtbl`-Structs; `dcomp.h` ist in mingw kaputt, dort von Hand gelesen) –
  ein falscher Index ist stille Speicherkorruption. Nur tatsächlich genutzte Methoden sind deklariert.
- Threading: `Gpu` gehört allein dem Render-Thread (Init erst in `renderLoop`). DirectWrite-Factory/Formate/Layouts sind frei-threaded und werden auch beim Messen
  auf dem UI-Thread benutzt. `renderFrame` hält `gSegLock` nur beim Zeichnen, **nicht** über `Present` (das blockiert bis vsync).
- Pacing: `Present(1,0)` plus Frame-Latency-Waitable-Object (max. 1 Frame Vorlauf), `waitFrame` vor jedem animierten Frame.
- Device-Lost (`DeviceRemoved`/`DeviceReset`/`RecreateTarget`): `releaseGpu` und Neuaufbau im nächsten Schleifendurchlauf; Init-Fehler landen in `diag.log`.
- Layout-Cache (render.nim): DirectWrite-Layouts parallel zu `gState.segments` (Präfix/Titel), Schlüssel = Index; ungültig über `fontGen`, `segGen`, `winH`.
  Breiten-Cache beim Messen (segments.nim, `gWidths`). Zeichnen startet per `firstVisibleIndex`.
- Sitzung gesperrt (`WM_WTSSESSION_CHANGE`): `gRenderPaused`, Render-Thread ruht bis zum Entsperren.
- Nach jedem `setHeadlines`: `SetProcessWorkingSetSize(-1,-1)` (WS ~12 MB statt ~41 MB; Private Bytes ~23 MB bleiben, nur der Task-Manager-Wert sinkt).
- Schrift: `applyFont` erzeugt DirectWrite-`IDWriteTextFormat` (regulär/fett/zentriert), Punkt→DIP = pt*96/72; Fensterhöhe = Zeilenhöhe + `VertPadPx`.
- Tot, aber von Tests noch genutzt: `resampleRow`, `lerpPixel`, `applyBackgroundOpacity` in `tickerlayout.nim`.
- Messwerte (Ticker scrollt, 1720 px): ca. 3–5 % eines Kerns, keine Handle-/Speicherlecks.

**Advanced-Optionen (Branch `advancedoptions`)**
- Config (`config.nim`): `themeKind` (`ThemeKind`: `tkSystem/tkDarkMinimal/tkPaperInk/tkCyberpunk/tkCustom`, JSON `themeKind`) + `customBg/Text/Accent` (0xRRGGBB), `userAgent`, `proxyServer`, `parallelRequests` (1-16),
  `maxFps` (0 = Bildwiederholrate), `pauseOnHover`, `pauseOnFullscreen`, `autostart`; `isConfigFile` prüft Importdateien.
- `theme.nim` (rein, `tests/test_theme.nim`): `Palette`, `resolvePalette`, `isDark`, `presetColors`, `applyThemePreset` (kopiert Preset-Farben in die custom-Felder; im Dropdown und beim Öffnen von Advanced aufgerufen; Farbänderung in Advanced setzt `tkCustom`). Der Ticker baut seine D2D-Brushes bei `themeGen`-Wechsel neu (`gpu.setBrushColors`);
  `applyTheme` in midashigawa.nim läuft bei jedem `applyConfig` (auch Cancel) und beim Dropdown-Preview. Dialoge/Popup-Menü: `wincontrols.setDialogTheme` (-1 System, 0 hell, 1 dunkel),
  `retheme(hwnd)`; Popup nutzt `SetPreferredAppMode` 1/2/3. Bei "System Default" folgt der Ticker über `WM_SETTINGCHANGE` (`gState.onSettingChange`).
- Advanced-Dialog: `showAdvancedSettingsDialog(hwndParent, var cfg): bool` (modal, eigene Nachrichtenschleife). Vollbild-Pause: `SHQueryUserNotificationState` (Zustand 2/3),
  FPS-Limit per Sleep + `timeBeginPeriod(1)` im Render-Thread. Autostart: `autostart.nim` (HKCU Run, Registry ist die Wahrheit, nur bei Wertänderung geschrieben).
- Bewusst weggelassen: "Ignore SSL Certificate Errors" (Sicherheitsrisiko) und "Minimize to Tray" (kein Taskleistenfenster).
- Screenshots von Dialogen: `WM_COMMAND` 1004 (Settings) bzw. 2019 (Advanced) per `PostMessage` an `MidashigawaWnd`/`DTSettings`; Fenster per `EnumWindows` nach Prozess-ID finden.

**Feed-Verwaltung (Branch `feedmanagement`)**
- `Config.feeds` ist `seq[FeedConfig]` (`url`, `customName`, `enabled`, `lastStatus`); alte Configs mit reiner URL-Liste werden beim Laden migriert. Helfer in config.nim:
  `enabledUrls`, `allUrls`, `customNameFor`, `fetchSetChanged` (nur enabled-Liste/Reihenfolge -> Refetch), `feedNamesChanged` (Rename -> nur `redisplay()`), `feedSummary`.
- Deaktivierte Feeds werden nicht geholt und nicht angezeigt (Feed-State bleibt erhalten, `pruneFeedStates` bekommt `allUrls`). `customName` ersetzt den fetten Präfix (`withFeedNames` in midashigawa.nim).
  `onFetchDone` schreibt `lastStatus` ("OK" oder der Fehlertext) in die Config.
- `dialogs/feedmanager.nim`: `showFeedManagerDialog(parent, var feeds, timeoutSec, userAgent, proxy): bool` (modal via `wincontrols.runModal`), ListView mit `LVS_EX_CHECKBOXES`,
  Add/Edit-Unterdialog (`DTFeedEdit`), Tests laufen in einem Worker-Thread (`fetcher.checkFeed`) und melden über `Channel` + `WM_APP+21`; Ergebnisse tragen eine Dialog-Generation und die URL
  (bei Move/Delete während des Tests bleibt die Zuordnung stimmig). Dark Mode: `DarkMode_ItemsView` + `SetWindowSubclass` auf der ListView, weil der Header seine Custom-Draw-Notifications
  an die ListView schickt (nicht an den Dialog) und der Themen-Text sonst schwarz bleibt.
- Screenshot-Trick: `PostMessage(WM_COMMAND, 2023)` an `DTSettings` öffnet den Feed-Manager, `5006` = Test All, `5002` = Add.

**Tests (Branch `tests`)**
- 15 Testdateien, `nimble test`. Zeilenabdeckung (`python tools/coverage.py`, ca. 15 min): **~85 %** von `src/` (vorher ~24 %; nur `midashigawa.nim`, die App-Hauptschleife, ist nicht gelinkt).
- Neu: `test_gpu` (echte DirectWrite/D3D11/D2D/DComp-Pipeline auf verstecktem Fenster, WARP-Fallback), `test_ticker` (Layout + lebendes Ticker-Fenster, weit außerhalb des Bildschirms),
  `test_fetchflow` (lokaler HTTP-Testserver `tests/testserver.nim`: Redirect, gzip, Latin-1, ETag/304, Fehlerstatus, Proxy — der Server dient auch selbst als Proxy —, UA, Worker),
  `test_dialogs` (Settings/Advanced/Feed-Manager/Debug; modale Dialoge steuert `tests/robot.nim`, ein Thread, der per PostMessage/SendMessage klickt und Text setzt),
  `test_system` (wincontrols, Schalter-Pixel, Autostart mit eigenem Testwert `MidashigawaTestEntry`).
- Testnähte: `advanceddialog.pickFile` ersetzt den Datei-Dialog (die Explorer-Dialoge sind per Nachricht nicht steuerbar); Dialog-Control-IDs sind exportiert.
- Robot-Regeln: Befehle, die einen modalen Unterdialog öffnen können, per **Post** (Send würde den Robot blockieren); nach dem Erscheinen eines Fensters 200 ms warten (sonst überschreibt `populate` die gesetzten Werte); bei fehlendem Fenster schließt der Robot offene Dialoge, ein Watchdog (200 s) beendet hängende Läufe.
- Gefunden durch die Tests: `GET_X/GET_Y` warfen in geprüften Builds eine RangeDefect bei negativen Fensterkoordinaten (Monitor links vom Hauptmonitor) – behoben.

**Fenster / GUI (reines Win32 + winim, keine Frameworks)**
- Debug-Fenster: scrollt beim Öffnen/Aktualisieren ans Ende (`EM_LINESCROLL`), merkt sich die Größe (`debugWidth/debugHeight`),
  Refresh/Apply/Checkbox entfernt, "time until suppressed" immer angezeigt.
- Settings: Raster (Labels x=16, Felder x=170), Segoe UI via `applyModernStyle` (wincontrols.nim), Font-Zeile = readonly Edit + `Change...`,
  Buttonreihenfolge OK/Cancel/Apply, `Advanced...` links unten öffnet neues Fenster (`dialogs/advanceddialog.nim`) mit *Feed timeout*
  (Wert wandert beim Advanced-OK in `gCtx.current`, gespeichert erst mit Settings-OK/Apply). Opacity-Wert rechtsbündig mit festem `%`.
  Dropdown "Timestamp display" statt zwei Checkboxen.
- Common-Controls-v6-Manifest ist schon da (winim64.res wird mitgelinkt) – nichts extra einzubinden.
- **Dark Mode** folgt der Windows-App-Einstellung (`AppsUseLightTheme`), live per `WM_SETTINGCHANGE`:
  dunkle Titelleiste (`DwmSetWindowAttribute`), `SetWindowTheme` (`DarkMode_Explorer`/`DarkMode_CFD`), `WM_CTLCOLOR*` in
  `handleThemeMsg` (wincontrols.nim, von Settings/Debug/Advanced aufgerufen). Checkboxen im Dark Mode un-themed (sonst schwarzer Text).
  Hamburger-Popup-Menü: uxtheme-Ordinals 135/136 (undokumentiert, popupmenu.nim). Schriftdialog: `CF_ENABLEHOOK`
  (`darkDialogHook`, owner-drawn Listen selbst gezeichnet); die Vorschau "AaBbYyZ" bleibt hell (vom System gezeichnet, nicht änderbar).

## Bekanntes / Offen
- Opacity-Regler funktioniert, ist bei dunklem Desktop aber kaum sichtbar – nur der Hintergrund (`0x141414`, per `Clear` mit Alpha) wird transparent, Text bleibt deckend.
- Nicht committet und nicht von uns angefasst: `Windows/build-dev.bat`, `build-release.bat` (Änderungen vom Nutzer), `Wayland/`, `.claude/`,
  `Windows/*.nim` Testprogramme (u. a. `test_gdip.nim`, veraltet), `.msys*`, `trenner.png`.
- Ideen, falls gewünscht: Zeitstempel mit Datum (bei alten Publish-Zeiten nur `HH:mm` mehrdeutig); Owner-Draw-Checkboxen für schöneren Dark Mode;
  Windows-Snap beim Verschieben entfällt durch den eigenen Drag.
