# Prompt: „Zugang anfragen“ auf Windows bauen und testen

> Diesen Text unverändert an eine Claude-Sitzung auf dem Windows-Rechner geben (Arbeitsverzeichnis `Z:\coding\rss_news`).

---

Du arbeitest auf einem Windows-Rechner im Repo `Z:\coding\rss_news` (Nim-Programme, gebaut mit `nimble` / `nim c`, MinGW).
Auf einem Linux-Rechner im LAN läuft der **feeddaemon (Linux)**. Bisher musste man dort einen Token mit
`feeddaemon token create <app>` erzeugen und von Hand in jeden Windows-Client kopieren. Commit `d4f96bb` ersetzt das durch
eine Zugangsanfrage. Auf Linux ist alles gebaut und getestet. Die Windows-Teile sind nur mit `nim check --os:windows`
geprüft, also **nie kompiliert, gelinkt oder angeklickt** worden. Das ist deine Aufgabe.

## Wie es funktioniert
1. Im Client trägt man die Adresse des Daemons ein und klickt **„Request access…“ / „Zugang anfragen“**.
2. Der Client schickt `{"action":"pair_request","app_id":…,"client_name":…}` ohne Token an `POST <url>/rpc` und zeigt den
   4-stelligen Code aus der Antwort.
3. Auf dem Linux-Server erscheint die Anfrage im feeddaemonctl. Bestätigt wird dort oder per
   `feeddaemon pair allow <code>`, das macht der Benutzer.
4. Der Client fragt alle 2 s `{"action":"pair_poll","request_id":…}`, bis die Antwort `approved` mit Token lautet
   (der Token kommt genau einmal), oder bis `denied` bzw. abgelaufen (10 min).

Gemeinsamer Helfer: `common\Windows\feeddaemonclient\src\feedpair.nim` (`pairStart`, `pairCheck`).

## Server
- HTTPS: `https://192.168.0.26:8765`, selbstsigniert. Das Zertifikat liegt auf dem Server unter `~/.local/share/feeddaemon/tls/cert.pem`.
  Ohne importiertes Zertifikat muss im Client „Ignore certificate errors“ an sein.
- Unverschlüsseltes HTTP: `http://192.168.0.26:8766`. Das ist zum Testen am einfachsten.
- Erreichbarkeit prüfen: `curl http://192.168.0.26:8766/health` sollte `{"ok":true,"service":"FeedDaemon"}` liefern.
- Die Anfrage auf dem Server bestätigen kannst du nicht selbst. Sag dem Benutzer jeweils den Code und warte, bis er
  „erlaubt“ oder „abgelehnt“ meldet. Teste **einmal Erlauben, einmal Ablehnen, einmal Abbrechen/Fenster schließen**.

## Was geändert wurde (nur diese Stellen anfassen)
| Programm | Datei | Was |
|---|---|---|
| alle Glas-Dialoge | `common\Windows\glassui\src\glassui\glassdialog.nim` | neues Feld `ticking*`: der 250-ms-Timer zeichnet auch ohne Eingabe neu |
| newsboard | `newsboard\Windows\src\newsboard\ui\settingsdialog.nim`, `newsboard\common\src\controller.nim`, `ui\dialogkit.nim` | Knopf im Tab FeedDaemon, `startPairing` / `pollPairing` |
| FeedMatrix + reader2 | `reader2\Windows\src\reader2\settingsdlg.nim` (gemeinsamer Dialog), `FeedMatrix\Windows\src\feedmatrix\fetching.nim` (`appId = AppId`) | Knopf im Tab FeedDaemon; FeedMatrix fragt für `feedmatrix`, reader2 für `reader2` an |
| mycel | `mycel\Windows\myzel.nim`, `render\uipanel.nim` | Knopf im Einstellungs-Panel (Modus „Extern (HTTP)“), speichert und verbindet nach dem Erlauben sofort |
| feeddaemonctl (Windows) | `feeddaemon\Windows\src\feeddaemonctl.nim` | Knopf im Dialog „Add daemon…“, fragt einen Monitor-Token (`app_id` `*`) an, poll per `WM_TIMER` |

## Achtung, fremde Arbeit im Repo
In `FeedMatrix\Windows` und `reader2\Windows` liegen nicht committete Änderungen von jemand anderem (Theme/Farben, u. a.
`FeedMatrix\Windows\src\feedmatrix\theme.nim`). **Nicht committen, nicht zurücksetzen, nicht „aufräumen“.** Falls sie das Bauen
verhindern, melde es, statt sie zu ändern. Vorher `git status` ansehen.

## Aufgaben
1. **Bauen** (jeweils im Projektordner; Release-Builds überschreiben die `.exe`):
   - `feeddaemon\Windows`: `nimble build` (feeddaemon.exe + feeddaemonctl.exe)
   - `newsboard\Windows`: `nimble debug` und `nimble test`
   - `reader2\Windows`: `nimble debug` und `nimble test`
   - `FeedMatrix\Windows`: `nimble debug` und `nimble test`
   - `mycel\Windows`: `nim c -d:debug myzel.nim` und `nimble test`
   Behebe Fehler, die von Commit `d4f96bb` kommen, mit der kleinsten Änderung. Typische Kandidaten: Typen bei
   `GetTickCount64` (int64), Importe (`feedpair`, `glassui/glassdialog`, `std/os` für `getEnv`) und `ticking` in glassdialog.
2. **Klicktest pro Programm** (newsboard, FeedMatrix, reader2, mycel, feeddaemonctl):
   - Adresse `http://192.168.0.26:8766` eintragen und „Zugang anfragen“ klicken. Der Code erscheint, der Knopf ist gesperrt.
   - Der Dialog zeichnet sich **ohne Mausbewegung** weiter (bei den Glas-Dialogen hängt das an `ticking`), und nach dem
     Erlauben steht nach höchstens ca. 2 s der Token im Feld.
   - Nach OK bzw. bei mycel sofort: „Test connection“ ist ok, und das Programm bekommt Artikel vom Daemon.
   - Nach dem Ablehnen erscheint eine Meldung, und der Knopf ist wieder aktiv.
   - Schließt man das Fenster während des Wartens, gibt es keinen Absturz und keinen Timer, der weiterläuft.
   - Wird die Anfrage 2× hintereinander geklickt, ersetzt die zweite die erste; nach weniger als 5 s antwortet der
     Server „wait a few seconds“, das muss als Fehlertext erscheinen und nicht als Absturz.
   - Einmal mit `https://192.168.0.26:8765` und „Ignore certificate errors“ wiederholen.
3. **Bekannte Abkürzung:** Das Nachfragen läuft im UI-Thread (mit `shortcut:` markiert). Prüfe, ob das Fenster spürbar
   stockt. Wenn ja, melde es, baue es aber nicht um.

## Ergebnis
Am Ende eine kurze Tabelle: Programm | baut | Tests | Erlauben | Ablehnen | Abbrechen | Auffälligkeiten.
Committe nur deine eigenen Fixes (nur die betroffenen Dateien, Nachricht `windows: fix pairing build/test (...)`),
ohne `Co-Authored-By`, und nicht pushen.
