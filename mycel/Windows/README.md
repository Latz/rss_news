# Myzel-Reader

RSS-News-Reader, der Artikel nicht als Liste, sondern als wachsendes Pilznetz (Myzel) zeigt.
Native Windows-Anwendung in **Nim** mit **Direct2D/DirectWrite** (kein Browser, kein GUI-Framework).
Alles läuft lokal; es gibt keine Telemetrie und keinen Netzzugriff außer zu den Feeds.

## Konzept

| Metapher | Bedeutung |
|---|---|
| Hyphen (Fäden) | Verwandtschaft zweier Artikel: je zur Hälfte gestemmte TF-IDF-Wörter und Zeichen-4-Gramme, Kosinus ≥ Schwelle **und** genug gemeinsame Begriffe (3, bei 2 deutlich höhere Ähnlichkeit; nur Wörter zählen), Zeitfenster; Serienköpfe ("heise-Angebot:", ab 3× je Quelle) zählen nicht mit, Sammelbeiträge ("Freitag: …", "News: …", "Podcast …") bleiben isoliert; höchstens 3 Fäden je Knoten, Fäden zwischen verschiedenen Clustern nur bei hoher Ähnlichkeit |
| Fruchtkörper | Cluster ab 4 Artikeln (Average-Linkage: ein Artikel muss zu *vielen* Mitgliedern passen, Ketten zerfallen), leuchtend, „atmet“ je aktueller das Thema |
| Verrottung | Cluster ohne Nachfolger verfärben sich braun, zerfasern, werden zu Kompost |
| Düngung | Klicks und Lesezeit verlängern die Lebensdauer und verdichten das Netz |
| Gold-/Violett-Fäden | CONFIRMS (andere Quelle bestätigt) / CONTRADICTS (Dementi, Negation; mit Knick) |
| Suche | „Zuchtkriterium“: Das Netz wächst nur für die Treffer neu |

## Bedienung

| Eingabe | Wirkung |
|---|---|
| Mausrad / Ziehen | Zoomen (zum Mauszeiger) / Verschieben (Klicks mit leichtem Wackeln bleiben Klicks; Drag-Schwelle ca. 8 px, DPI-skaliert) |
| Klick auf Knoten oder Fruchtkörper | Story-Overlay mit Chronologie, Zusammenfassung, Link |
| `F` | Feed-Manager (hinzufügen, aktivieren, löschen) |
| `S` | Suche (Treffer wachsen neu, `Esc`/`x` beendet) |
| `Space` | Auto-Zoom auf den aktivsten Cluster, erneut: nächster, nach dem letzten Übersicht |
| `Home` | Gesamtübersicht |
| `Esc` | Textfeld verlassen → Panel schließen → Suche beenden → Auswahl aufheben |
| `F12` | Debug-Overlay (FPS, CPU-ms je Stufe, Draw-Calls, Diagnose des letzten Klicks); darin `F11` baut das Grafikgerät neu auf |

Einstellungen (Schwelle, Zeitfenster, Verrottungstage, Abruf-Intervall) im Panel „Einstellungen“;
sie werden in `%APPDATA%\MyzelReader\config.json` gespeichert. Daten: `%APPDATA%\MyzelReader\myzel.db`,
Log: `myzel.log`.

## Bauen und Testen

```
nimble test                                   # alle Tests (Nim 2.x, MinGW)
nim c -d:release -o:myzel.exe myzel.nim       # Release (GUI-Subsystem)
nim c -r myzel.nim                            # Debug mit Konsole
myzel.exe --synthetic=2000                    # Lasttest mit 2000 synthetischen Artikeln
```

Voraussetzungen: Nim ≥ 2.0, MinGW-w64, Paket `winim`. Zur Laufzeit wird eine OpenSSL-DLL für
HTTPS gebraucht (`libssl-3-x64.dll` oder `libssl-1_1-x64.dll`, liegt bei Nim im `bin`-Ordner).
Keine Adminrechte nötig.

## Technische Entscheidungen

* **Direct2D-Bindings:** Es gibt kein passendes Nimble-Paket. `win32/*.nim` enthält eigene,
  minimale COM-Bindings über vtable-Indizes (in den Modulkommentaren dokumentiert); `winim`
  liefert nur Win32 (Fenster, Nachrichten). Die Swapchain läuft über D3D11/DXGI (Flip-Modell),
  `ID2D1DeviceContext` zeichnet in den Backbuffer.
* **SQLite:** `db_sqlite` ist seit Nim 2.0 aus der Stdlib entfernt; stattdessen wird die in
  Windows enthaltene `winsqlite3.dll` direkt gebunden (keine zusätzliche Abhängigkeit).
* **Queues:** `std/channels` gibt es nicht mehr; `queues.nim` kapselt `Lock` + `Deque`.
* **Texteingabe:** eigene Caret-Logik über `WM_CHAR`/`WM_KEYDOWN`. Ein Edit-Control als
  Child-Fenster würde über der D2D-Swapchain nicht sauber zusammengesetzt.
* **Glow:** Radial-Gradient-Brushes statt Gaussian-Blur-Effekt (kein Offscreen-Durchgang nötig).
* **Faden-Cache:** Die Fadenebene wird nur bei geänderter Kamera/Größe/Daten in eine
  Offscreen-Bitmap gezeichnet, sonst genügt ein Blit. Das senkt die CPU-Zeit im Software-
  Renderer (Remote-Desktop) bei 2000 Artikeln von ca. 20 auf ca. 6 ms je Frame.
* **Geräteverlust:** `D2DERR_RECREATE_TARGET` und `DXGI_ERROR_DEVICE_REMOVED/RESET` bauen alle
  geräteabhängigen Ressourcen neu auf (inkl. Flush des D3D-Kontexts); schlägt das fehl, wird
  nach 250 ms erneut versucht. Fehler erscheinen als Hinweis am unteren Rand und im Log.

## Struktur

```
myzel.nim            Einstieg, Eingabe, Suche/Story, Hauptschleife
similarity.nim       TF-IDF + Zeichen-4-Gramme, Kosinus (rein, getestet)
cluster.nim          Links, Top-k, DBSCAN        (rein, getestet)
edgetypes.nim        CONFIRMS/CONTRADICTS-Heuristik (rein, getestet)
graph.nim            Knoten, Kanten, Cluster     (rein)
aging.nim, anim.nim  Verrottung, Easing/Puls     (rein, getestet)
layout.nim           Growth-Layout + Kräfte      (rein, getestet)
scene.nim            Kamera, Culling, Hit-Test   (rein)
textutil/textfield   Zusammenfassung, Suche, Eingabefeld (rein, getestet)
feeds.nim, poller.nim, db.nim, config.nim, queues.nim, log.nim
render/              hypha, fruitbody, node, uipanel
win32/               com, d3d, d2d, dwrite, window
```

## Bekannte Grenzen

* Es werden die 2000 neuesten Artikel geladen; die Suche durchsucht nur diese.
* Sendungstitel ohne Thema (z. B. „tagesschau 20:00 Uhr“) und wiederkehrende identische Titel nehmen nicht an Verwandtschaft teil, weil ihre Übersichts-Beschreibung sonst verschiedene Themen verbindet.
* Die CONFIRMS/CONTRADICTS-Heuristik ist regelbasiert (Quellen, Dementi-Wörter, Negation) und
  trifft nicht jeden Widerspruch; `DERIVES_FROM`-Kanten gibt es noch nicht (die Timeline
  markiert nur die „Ur-Meldung“).
* Beim Beenden geht die Verweildauer des gerade geöffneten Artikels verloren.
* Beim Verschieben und Zoomen wird die Fadenebene pro Frame neu gezeichnet (kein Cache).

## Feeddaemon und feedcore
- **Quelle der Artikel:** Läuft der `feeddaemon`, holt er die Feeds; Myzel liest seine `feeds.db` über das gemeinsame
  Paket `common/feeddaemonclient` (Link-Thread, `poller.nim` verarbeitet die Ereignisse) und schreibt die Artikel
  in `myzel.db` (`ingest.nim`). Ohne Daemon ruft Myzel selbst ab. Die Statuszeile nennt die aktive Quelle.
- **Eigener Abruf:** `feeds.nim` ist ein dünner Adapter auf `common/feedcore` (Charset, XML-Reparatur, RSS/Atom, WinHTTP).
- **Externer Daemon (HTTP, z. B. Linux):** im Einstellungspanel „Feeddaemon" auf „Extern (HTTP)" stellen, Adresse und Token eintragen
  und „Uebernehmen und verbinden" drücken (Token maskiert, gilt nur für die App `myzel`). Alternativ in `config.json` `"feedDaemon": "remote"`, `"daemonUrl": "https://host:8765"`,
  `"daemonToken": "<Token>"` (Token auf dem Daemon mit `feeddaemon token create myzel` erzeugen: er gilt nur für die App `myzel`),
  bei selbstsigniertem Zertifikat zusätzlich `"daemonInsecure": true`. Die Artikel kommen mit dem Ereignis (`feedremote.nim` aus common/feeddaemonclient
  stellt den HTTP-Aufruf), ohne Verbindung fällt Myzel auf den eigenen Abruf zurück. Statuszeile: „External feed daemon active".
- **Kein Duplikat beim Wechsel:** beide Wege speichern dieselbe GUID (Feed-GUID, sonst Link, sonst Titel).
- **Abschalten:** `"feedDaemon": "never"` in `%APPDATA%\MyzelReader\config.json` (Standard `"auto"`; `"remote"` siehe oben).
- **Tests:** `t_ingest` (ohne Daemon), `t_remote` (Config und Transportfehler), `t_switch` (Moduswechsel zur Laufzeit), `t_daemon` (privater `feeddaemon.exe`, muss gebaut sein), `t_nodaemon`.
