# feeddaemon – Aufbau und Nutzung

## Warum es den Daemon gibt

EchoChamber, Newsboard und die anderen Programme der Familie machen alle dasselbe: Sie holen in festen Abständen
Feeds, parsen sie und legen die Artikel in eine SQLite-Datei. Läuft mehr als ein Programm, wird mehrfach gepollt;
und solange kein Programm läuft, kommt nichts an. `feeddaemon.exe` zieht diese Arbeit in einen Hintergrunddienst, der
**ständig** die Feeds aktualisiert, die die Programme bei ihm angemeldet haben – auch wenn gerade kein Programm läuft.
Die Inhalte bewahrt er in einer eigenen Datenbank auf, bis jedes Programm bestätigt hat, dass es sie übernommen hat.

## Das Grundprinzip: Abruf und Auslieferung sind getrennt

```
 Programme ──subscribe/unsubscribe──▶  Abos (store.db)
                                         │ jede URL einmal, im kleinsten gewünschten Intervall
                                         ▼
   Internet ◀──── Abruf (läuft als Dienst, braucht keinen Benutzer) ────▶  Artikel (store.db)
                                                                            │ pro Programm ein Cursor
                                                                            ▼
              work_dir\matrix.db / feeds.db  ◀── Auslieferung (als der Benutzer des Programms)
                                                                            │
 Programme ──────────────── ack: „bis Artikel N übernommen“ ───────────────▶ Löschen im Store
```

- **Abruf** braucht keine Benutzeridentität: Er kennt nur URLs, Intervalle und das Netz. Deshalb läuft er weiter,
  wenn Programme geschlossen sind, der Benutzer abgemeldet ist oder der Dienst gerade neu gestartet wurde. Abonnieren
  zwei Programme dieselbe URL, wird sie nur einmal geholt.
- **Auslieferung** kopiert neue Artikel aus dem Store in die Datenbank des Programms (`work_dir`). Das braucht die
  Identität des Benutzers, weil dort geschrieben wird. Ist das Programm nicht angemeldet, wartet seine Auslieferung;
  beim nächsten `register` bekommt es den ganzen Rückstand.

## Aufbau des Prozesses

**Dienstrahmen (`feeddaemon.nim`).** Der Service Control Manager startet die Exe; sie meldet sich per
`StartServiceCtrlDispatcherW`, registriert einen Control-Handler und setzt `RUNNING`. Bei `STOP`/`SHUTDOWN` wird das
*Stop-Event* gesetzt; alle Threads warten darauf. Reihenfolge beim Beenden: Pipe-Threads, Scheduler (ein laufender
Abruf wird höchstens 20 s abgewartet), `registry.json` schreiben, Tokens schließen. `feeddaemon.exe run` führt denselben
Code im Vordergrund aus.

**Pipe-Server (`pipeserver.nim`).** Drei Threads mit je einer Instanz von `\\.\pipe\FeedDaemonPipe`
(Nachrichtenmodus, überlappende I/O), im Leerlauf blockiert auf Stop-Event und Verbindung – null CPU. Pro Verbindung:
eine JSON-Anfrage lesen, eine Antwort schreiben (je 5 s Timeout). Zugriff per SDDL: SYSTEM und Administratoren voll,
angemeldete Benutzer lesen/schreiben, Remote-Clients abgewiesen.

**Store (`feedstore.nim`, `%ProgramData%\FeedDaemon\store.db`).** Die dauerhafte Datenbank des Daemons (WAL):

| Tabelle | Inhalt |
|---|---|
| `feeds` | URL, Zeitpunkt des letzten Abrufs, „verwaist seit“ |
| `subscriptions` | welches Programm welchen Feed will (Name, Intervall) |
| `articles` | die abgerufenen Artikel samt Inhalt (auf 64 KB je Artikel begrenzt) |
| `seen` | URLs bereits gesehener Artikel, damit gelöschte Artikel nicht wieder hereinkommen |
| `cursors` | je Programm `delivered_id` (ausgeliefert bis) und `acked_id` (bestätigt bis) |

**Registry (`registry.nim`, `registry.json`).** Wer sich angemeldet hat: `work_dir`, Standardintervall, Besitzer-SID und
– nur im Speicher – das Identitäts-Token. Was ein Programm *will* (seine Feeds), steht im Store, nicht hier.

**Scheduler (`scheduler.nim`).** Ein einziger Thread, weil `feedcore` nur einen Abruf gleichzeitig verträgt. Pro Runde:

1. *Abrufen:* alle fälligen Feeds (letzter Abruf + kleinstes Intervall ihrer Abonnenten) in einem gebündelten Abruf,
   Backoff und ETags über `feedstate.json`; Ergebnis in den Store; danach aufräumen (siehe unten).
2. *Ausliefern:* für jedes Programm mit Token die neuen Artikel seiner Feeds in dessen Datenbank kopieren
   (in Blöcken zu 2000, unter Impersonation); danach `delivered_id` hochsetzen.
3. Schlafen bis zur nächsten Fälligkeit – oder unbegrenzt, wenn nichts ansteht. Danach gibt der Prozess seinen
   Arbeitsspeicher zurück (gemessen: ca. 3 MB Working Set im Leerlauf, 0 % CPU).

## Wohin die Daten gehen

- `app_id = "echochamber"` → `<work_dir>\matrix.db` mit EchoChambers Schema und Ton-/Faktendichte-Bewertung
  (`store.nim`/`scoring.nim` werden aus dem Programm importiert, nicht kopiert).
- jede andere `app_id` → `<work_dir>\feeds.db` mit `articles(id, feed_url, feed_title, title, url UNIQUE, guid, summary,
  content, image_url, published_at, fetched_at)`.

Beide im WAL-Modus: Das Programm kann lesen, während der Daemon schreibt. Doppelte URLs werden ignoriert, die
Programm-Datenbanken räumen weiterhin selbst nach 60 Tagen auf.

## Feeds verwalten: Programme melden Feeds an und ab

Die Feedliste im Daemon ist maßgeblich und überlebt Neustarts. Das Feed-Dialog-Programm ruft deshalb bei jeder Änderung
den Daemon auf:

| Benutzer… | Aufruf |
|---|---|
| fügt einen Feed hinzu | `subscribe` `{url, name?, interval_minutes?}` – wird sofort abgerufen und ausgeliefert |
| löscht einen Feed | `unsubscribe` `{url}` |
| speichert die ganze Liste | `set_feeds` `{feeds:[...]}` – der Daemon bildet die Differenz |
| öffnet den Dialog | `list_feeds` – Abos mit `last_fetch`, `articles`, `http_status`, `disabled` |
| drückt „Aktualisieren“ | `refresh` |

`register` kann einmalig eine vorhandene `feeds.json` importieren (EchoChambers Format), aber nur solange das Programm
noch keine Abos hat; danach gilt allein der Daemon. Max. 5000 Feeds je Programm.

## Wie Artikel wieder verschwinden (kein unbegrenztes Wachstum)

1. **Quittung:** Ein Programm sendet `ack {up_to_id}`, nachdem es Artikel bis zu dieser Nummer übernommen hat (die Nummer
   kommt aus `delivered_up_to` von `register`/`status`). Ein Artikel wird gelöscht, sobald **jedes** Programm, das seinen
   Feed aktuell abonniert hat, ihn quittiert hat – auch ein Programm, das gerade nicht läuft, hält ihn zurück.
   `ack` wird auf `delivered_up_to` begrenzt und geht nie rückwärts.
2. **Zeitlimit als Sicherung:** Artikel, die älter als `retention_days` sind (`config.json`, Vorgabe 30, höchstens 60; einstellbar im Feld „Keep headlines for (days)“ von feeddaemonctl oder per Pipe-Aktion `set_config`),
   werden unabhängig von Quittungen gelöscht. Damit kann ein Programm, das nie quittiert oder deinstalliert wurde, die
   Datenbank nicht aufblähen. Das Log nennt die Zahl der dabei verlorenen, nicht quittierten Artikel.
3. **Verwaiste Feeds:** Meldet das letzte Programm einen Feed ab, bleiben seine Artikel noch 7 Tage (ein Programm, das den
   Feed neu abonniert, bekommt sie dann noch); danach werden sie gelöscht.
4. Nach dem Aufräumen gibt der Daemon die Seiten an die Datei zurück (`incremental_vacuum`, `wal_checkpoint(TRUNCATE)`),
   die Datei schrumpft also wirklich.

Aufgeräumt wird nach jedem Abruf, nach jedem `ack` und einmal beim Start.

## Sicherheit: warum Anmeldung per Token

Der Dienst läuft als LocalSystem, die Anfragen kommen von normalen Benutzern. Deshalb:

- `register` nimmt per `ImpersonateNamedPipeClient` die Identität des Aufrufers mit. Prüfung von `work_dir`, Lesen der
  `feeds.json`/`settings.json` und das Schreiben in `matrix.db`/`feeds.db` laufen unter dieser Identität – ein Programm
  kann den Daemon nur an Orte schicken, an die es selbst käme. Der Abruf selbst berührt nur das Netz und
  `%ProgramData%\FeedDaemon`.
- Die SID des Registrierenden ist Besitzer der `app_id`. Anfragen anderer Benutzer für diese `app_id` (Abmelden, `ack`,
  Feeds ändern, Status) werden abgelehnt; `status` zeigt nur eigene Programme.
- Das Token lebt nur so lange wie die Anmeldesitzung. Programme melden sich daher bei jedem Start neu an. Nach einem
  Dienstneustart erscheinen sie mit `"authorized": false`: Der **Abruf läuft weiter**, nur die Auslieferung pausiert.

## Wie ein Programm den Daemon nutzt

Pro Verbindung eine JSON-Nachricht hin, eine zurück; die Antwortliste steht in `README.md`.

1. **Beim Start** `register` senden (mit `feeds_file` nur beim allerersten Mal, um bestehende Feeds zu übernehmen). Antwortet
   die Pipe nicht, fällt das Programm auf eigenen Abruf zurück – der Daemon ist eine Optimierung, keine Voraussetzung.
2. **Lesen:** Die eigene Datenbank wie bisher öffnen. Nach `refresh`, nach einem Wecksignal des Programms oder in einem
   Intervall `status` abfragen: Ändert sich `delivered_up_to`, gibt es Neues.
3. **Übernehmen und quittieren:** Hat das Programm die neuen Artikel in seinen Zustand übernommen, `ack` mit dem
   gelesenen `delivered_up_to` senden. Erst das erlaubt dem Daemon, sie aus dem Store zu löschen.
   **Optional (Push):** `register` mit `"notify": true` senden. Die Antwort enthält dann `notify_event` (Name eines
   benannten Events, `Global\FeedDaemon.<pipe>.<app_id>`). Das Programm öffnet es mit `OpenEventW(SYNCHRONIZE, …)`
   (mehr Rechte hat es nicht) und wartet darauf neben seinen eigenen Handles. Der Daemon setzt es (auto-reset) nach
   jeder Zustellung; dann sofort `status` abfragen statt auf das Intervall zu warten. Das Intervall bleibt als
   Sicherheitsnetz (Daemon-Neustart: nach erneutem `register` neu öffnen). Ohne `notify` bzw. mit einem Daemon ohne
   dieses Feld bleibt alles wie bisher (reines Polling).
4. **Feed-Dialog:** `subscribe` / `unsubscribe` / `set_feeds` / `list_feeds`, siehe oben.
5. **Beim Beenden** nichts tun – das Programm soll weiter versorgt werden. `unregister` nur, wenn es nicht mehr beliefert
   werden soll (löscht alle seine Abos).

### Beispiel in Nim

```nim
import std/json
import winim/lean

proc daemonCall(req: JsonNode): JsonNode =
  const pipe = r"\\.\pipe\FeedDaemonPipe"
  let msg = $req
  var reply = newString(256 * 1024)
  var got: DWORD
  # CallNamedPipeW = verbinden, senden, antworten lassen, trennen in einem Aufruf;
  # wartet bis zu 2 s, falls alle Pipe-Plätze gerade belegt sind
  if CallNamedPipeW(pipe, unsafeAddr msg[0], DWORD(msg.len),
                    addr reply[0], DWORD(reply.len), addr got, 2000) == 0:
    return %*{"ok": false, "error": "daemon not reachable"}
  reply.setLen(got)
  parseJson(reply)

let appData = getEnv("APPDATA") & r"\echochamber"
let r = daemonCall(%*{"action": "register", "app_id": "echochamber", "work_dir": appData,
                      "interval_minutes": 15})
if r["ok"].getBool():
  discard daemonCall(%*{"action": "subscribe", "app_id": "echochamber",
                        "url": "https://www.tagesschau.de/index~rss2.xml", "name": "Tagesschau"})
  # ... später, nachdem die Artikel bis Nummer N übernommen wurden:
  discard daemonCall(%*{"action": "ack", "app_id": "echochamber", "up_to_id": 1234})
```

Aus PowerShell geht dasselbe mit `System.IO.Pipes.NamedPipeClientStream` (`ReadMode = Message`).

## Installation und Betrieb

```
nimble build
feeddaemon.exe install     # in einer Administrator-Eingabeaufforderung
sc start FeedDaemon
```

Log: `%ProgramData%\FeedDaemon\feeddaemon.log` (rotiert bei 512 KB). `FEEDDAEMON_PIPE` und `FEEDDAEMON_DATA` ersetzen
Pipe-Namen und Datenordner; damit läuft `feeddaemon.exe run` neben dem installierten Dienst, und `nimble test` bleibt
von ihm getrennt.

## Grenzen

- Abrufe laufen seriell. Bei sehr vielen Feeds verzögert sich ein einzelner Zyklus, im Leerlauf kostet der Prozess
  trotzdem nichts.
- Der Dienst fragt URLs im Auftrag der Benutzer als SYSTEM ab (nur http/https, Antwort muss ein gültiger Feed sein).
  Wer interne Adressen vom Dienst fernhalten will, sollte den Dienst unter einem eingeschränkten Konto laufen lassen oder
  eine Adressfilterung ergänzen.
- Ein Programm, das nie quittiert, hält Artikel bis `retention_days` im Store.
- Der Dienstweg (SCM, `install`, Stop/Shutdown) ist kompiliert, aber bislang nur im Konsolenmodus getestet.
- Für andere Programme als EchoChamber gibt es nur das generische `feeds.db`-Schema; ein eigenes Schema braucht einen
  weiteren Zweig in `sinks.nim`.
