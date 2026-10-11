# Prompt: Programm an den feeddaemon anbinden

> Diesen Text unverändert an die Claude-Sitzung im jeweiligen Programm (EchoChamber, Newsboard, ...) geben.

---

Du arbeitest an einem Windows-Programm in Nim aus der Familie unter `Z:\coding\rss_news`. Es holt bisher selbst Feeds
(`feedcore`) und schreibt sie in eine SQLite-Datei. Ein Hintergrunddienst, der **feeddaemon** (`Z:\coding\rss_news\feeddaemon\Windows`,
Doku dort in `README.md` und `usage.md`), kann das Abrufen übernehmen. Binde dieses Programm so an, dass es **beide Wege behält**:
Der eingebaute Abruf (Fetchen und Parsen mit `feedcore`) bleibt vollständig erhalten und funktionsfähig. Beim Start sucht das Programm den
Daemon; ist er da, nutzt es ihn, sonst den eingebauten Abruf. Der Daemon ist eine Optimierung, keine Voraussetzung. Das Programm zeigt dem
Benutzer an, welcher Weg gerade aktiv ist.

## Was der Daemon tut
- Er hält die Feedliste jedes angemeldeten Programms **selbst** und ruft die Feeds fortlaufend ab, auch wenn das Programm
  nicht läuft. Gleiche URLs mehrerer Programme werden nur einmal geholt.
- Er kopiert neue Artikel in die Datenbank des Programms (`<work_dir>\matrix.db` nur für `app_id` `echochamber`, sonst
  `<work_dir>\feeds.db`, Schema siehe `feeddaemon/Windows/README.md`), WAL-Modus. **Im Daemon-Modus schreibt das Programm dort nicht selbst
  Artikel hinein, es liest nur** (eigene Tabellen wie gelesen/Lesezeichen/Cluster bleiben seine Sache). Im eingebauten Modus schreibt es wie bisher selbst.
- Er behält Artikel im eigenen Store, bis **alle** Programme, die den Feed abonniert haben, sie mit `ack` quittiert haben
  (Sicherung: nach `retention_days`, Standard 30, werden sie in jedem Fall gelöscht).

## Protokoll
Named Pipe `\\.\pipe\FeedDaemonPipe`, Nachrichtenmodus. Pro Aufruf eine JSON-Nachricht hin, eine zurück
(`CallNamedPipeW` mit 2 s Wartezeit, Antwortpuffer 256 KB). Antwort: `{"ok":true,...}` oder `{"ok":false,"error":"..."}`.
Ist die Pipe nicht erreichbar (`CallNamedPipeW` liefert 0), gilt der Daemon als nicht verfügbar.

| action | Felder | Antwort / Wirkung |
|---|---|---|
| `register` | `app_id`, `work_dir`, `interval_minutes` (1–1440), optional `feeds_file`, `max_age_days` | `feeds`, `delivered_up_to`, `acked_up_to`. `feeds_file` (Format `{"feeds":[{"url","name","enabled"}]}`) wird **nur beim allerersten Mal** importiert, solange der Daemon noch keine Abos des Programms hat |
| `subscribe` | `app_id`, `url`, optional `name`, `interval_minutes` | `{"new":bool}`; Feed wird sofort abgerufen und ausgeliefert |
| `unsubscribe` | `app_id`, `url` | `{"removed":bool}` |
| `set_feeds` | `app_id`, `feeds`: Liste von URL-Strings oder `{url,name,enabled,interval_minutes}` | macht die Liste exakt gleich; `added`, `removed` |
| `list_feeds` | `app_id` | `feeds`: je `url,name,interval_minutes,articles,last_fetch,http_status,consecutive_errors,disabled` |
| `ack` | `app_id`, `up_to_id` | „alle Artikel bis einschließlich dieser Nummer übernommen“; Antwort `acked_up_to`, `delivered_up_to` |
| `refresh` | `app_id` | ruft die Feeds des Programms sofort ab, ignoriert Backoff |
| `status` | optional `app_id` | `apps[]`: `authorized`, `last_run`, `last_status`, `last_new`, `feeds`, `delivered_up_to`, `acked_up_to`, `unacked` |
| `unregister` | `app_id` | entfernt das Programm samt Abos (nur wenn es wirklich nicht mehr beliefert werden soll) |
| `ping` | – | `{"ok":true}` |

Regeln: `app_id` = `[a-z][a-z0-9_-]{0,31}`, **fest pro Programm** (z. B. `echochamber`, `newsboard`), nur der Benutzer, der sie
registriert hat, kann sie benutzen. `work_dir` ist ein absoluter lokaler Pfad (`C:\...`, kein UNC), existiert und ist für den
Benutzer beschreibbar. URLs nur `http://`/`https://`, höchstens 500 Feeds je Programm.

## Was du umsetzen sollst

### Zwei Betriebsarten, eine Schnittstelle
Führe eine Abstraktion `FeedBackend` ein (z. B. `feedbackend.nim`) mit zwei Implementierungen und diesen Operationen:
`start`, `addFeed(url,name)`, `removeFeed(url)`, `setFeeds(list)`, `listFeeds()`, `refreshNow()`, `pollForNew()`, `acknowledge(upTo)`, `shutdown`.
- **`DaemonBackend`**: ruft die Pipe-Aktionen auf, holt und parst selbst **nichts**.
- **`BuiltinBackend`**: der bisherige Code (feedcore-Abruf, Parsen, Schreiben in die eigene DB, eigene Feedliste, eigenes Intervall), unverändert
  in der Funktion, nur hinter die Schnittstelle gehängt. `acknowledge` ist hier ein No-op. Es darf nichts aus dem Programm entfernt werden.

Der Rest des Programms (UI, Lesen aus der DB, Clustering usw.) kennt nur `FeedBackend`, nie die Betriebsart.

### Auswahl beim Start
1. Beim Programmstart, im Hintergrundthread (UI nie blockieren): `ping`. Antwortet er `ok`, dann `register` (feste `app_id`, `work_dir`,
   bisheriges Intervall, `max_age_days` aus den Einstellungen; `feeds_file` **nur** wenn `list_feeds` leer ist und das Programm eine eigene
   Feedliste hat, damit sie einmalig übernommen wird). Nur wenn auch `register` `ok` liefert, ist der **Daemon-Modus** aktiv; dann wird der
   eingebaute Abruf **nicht gestartet**.
2. Sonst (Pipe nicht erreichbar, `register` abgelehnt, Zeitüberschreitung): **eingebauter Modus**, der Abruf startet wie bisher. Den Grund merken
   (`daemon not reachable` / Fehlertext des Daemons).
3. Bei jedem Programmstart neu entscheiden und neu `register`n; das Identitäts-Token des Daemons gilt nur für die Anmeldesitzung.
4. **Späteres Auftauchen des Daemons:** Im eingebauten Modus alle ~5 Minuten (im Hintergrund, nicht öfter) `ping`. Ist der Daemon jetzt da, auf
   Daemon-Modus umschalten: erst `register`, bei leerer Daemon-Liste die eigene Feedliste per `set_feeds` übergeben, dann den eingebauten Abruf
   stoppen. Nie beide gleichzeitig abrufen.
5. **Daemon verschwindet im Betrieb:** Schlagen im Daemon-Modus zwei aufeinanderfolgende Aufrufe mit „daemon not reachable“ fehl, zurück in den
   eingebauten Modus (die eigene Feedliste ist als Cache aktuell, siehe unten), Abruf starten, Anzeige aktualisieren. Weiter alle 5 Minuten nach
   dem Daemon suchen.
6. Optional eine Einstellung „Feed-Daemon verwenden: automatisch (Standard) / nie“. Bei „nie“ wird gar nicht gepingt.

### Anzeige im Programm (Pflicht)
Der Benutzer muss jederzeit sehen, welcher Weg aktiv ist. Verwende die vorhandene Statuszeile bzw. den Statusbereich/Tooltip des Programms
(keinen neuen Dialog):
- **Daemon-Modus:** `Feed-Daemon aktiv` und aus `status`/`list_feeds`: Zeitpunkt des letzten Abrufs (`last_run`), Anzahl Feeds (`feeds`),
  nicht quittierte Artikel (`unacked`); bei `authorized:false` den Hinweis „wartet auf Anmeldung“.
- **Eingebauter Modus:** `Eingebauter Abruf` und, wenn nützlich, der Grund („Daemon nicht gefunden“).
- Einen Wechsel der Betriebsart (Start, Auftauchen/Verschwinden des Daemons) einmalig deutlich anzeigen (Statuszeile oder kurze Meldung, kein
  modaler Dialog).
- Im Feed-Dialog je Feed im Daemon-Modus `last_fetch`, `articles` und Fehlerstatus (`http_status`, `consecutive_errors`, `disabled`) aus
  `list_feeds` zeigen.
- Die Anzeige aktualisiert sich über denselben Hintergrund-`status` wie das Erkennen neuer Artikel (unten), ohne zusätzliche Timer.

### Verhalten je Betriebsart
- **Client-Modul** `daemonclient.nim` (nur `winim/lean`, `std/json`): `daemonCall(req: JsonNode): JsonNode` mit `CallNamedPipeW`; bei Fehler
  `{"ok":false,"error":"daemon not reachable"}`. Pipe-Name aus `FEEDDAEMON_PIPE`, Standard `\\.\pipe\FeedDaemonPipe`. Alle Aufrufe in
  Hintergrundthreads, nie im UI-Thread.
- **Feedverwaltung (beide Modi über `FeedBackend`):** Hinzufügen → `addFeed`, Löschen/Deaktivieren → `removeFeed`, Aktivieren → `addFeed`,
  OPML-Import/Speichern der ganzen Liste → `setFeeds`. Daemon: `subscribe`/`unsubscribe`/`set_feeds`; eingebaut: eigene Liste ändern.
  **Die lokale Feedliste (JSON) wird in beiden Modi mitgeführt**, damit ein Moduswechsel nichts verliert: im Daemon-Modus nach jeder Änderung und
  nach jedem `list_feeds` den Cache aktualisieren. Maßgeblich ist im Daemon-Modus der Daemon.
- **Aktualisieren-Knopf:** `refreshNow()` → Daemon: `refresh`; eingebaut: wie bisher selbst abrufen.
- **Neue Artikel erkennen:** Daemon: Hintergrund-`status` alle ~60 s und nach `refresh`/`subscribe`; steigt `delivered_up_to`, die neuen Zeilen aus
  der DB lesen und anzeigen. Eingebaut: wie bisher nach eigenem Abruf. Im Leerlauf kein Dauer-Timer außer diesem groben `status`.
- **Quittieren (nur Daemon-Modus):** Sind die Artikel bis `delivered_up_to` im Programmzustand (angezeigt/übernommen), `ack` mit genau dieser
  Nummer. Nie mehr als gelesen.
- **Schreibverhalten:** Im Daemon-Modus keine Feed-Artikel selbst einfügen; eigene Tabellen/Spalten (gelesen, Lesezeichen, Cluster) weiter ändern,
  die bestehende eigene Aufräumregel (60 Tage, Lesezeichen bleiben) bleibt. Datenbank im WAL-Modus mit `busy_timeout`.
- **Moduswechsel Daemon ↔ eingebaut:** Doppelte Artikel verhindert die `UNIQUE url`-Spalte (`INSERT OR IGNORE`); nichts weiter nötig. Den
  eingebauten Feed-Zustand (`feedstate.json`) beim Wechsel nicht löschen.
- **Programmende:** nichts tun (der Daemon soll weiter versorgen); `unregister` nur auf ausdrücklichen Benutzerwunsch.
- **Tests:** Bestehende Tests müssen laufen. Ergänze: (a) Auswahl ohne Daemon → eingebauter Modus; (b) Auswahl mit Daemon (eigene Instanz über
  `FEEDDAEMON_PIPE`/`FEEDDAEMON_DATA`, `feeddaemon.exe run`, siehe `feeddaemon/Windows/tests/test_pipe.nim`) → Daemon-Modus, Artikel erscheinen ohne
  eigenen Abruf; (c) Daemon beenden → Rückfall; (d) Anzeigetext je Modus.

## Randbedingungen
- Nim 2.x, `--mm:orc --threads:on`, Programmstil des jeweiligen Repos (Kommentardichte, Namen) übernehmen.
- Keine neue Abhängigkeit außer `winim`, `std/json`.
- Keine Änderung am Daemon selbst. Fehlt dir etwas im Protokoll, melde es, statt es zu umgehen.
- Prüfe vor dem Abschluss: Programm startet ohne Daemon im eingebauten Modus (Verhalten wie vorher), mit Daemon im Daemon-Modus ohne eigenen
  Abruf, die Anzeige nennt den aktiven Weg, `subscribe`/`unsubscribe` wirken, nach `ack` sinkt `unacked` im `status` auf 0, der Moduswechsel zur
  Laufzeit funktioniert in beide Richtungen.

## EchoChamber-Besonderheit (nur dieses Programm)
`app_id` `echochamber`, `work_dir` = `%APPDATA%\echochamber`. Der Daemon bewertet Artikel selbst mit `echochamber/scoring` und schreibt sie ins
vorhandene `matrix.db`-Schema (`articles`, `topic_clusters`, ...). Im Daemon-Modus ruft `worker.nim` daher keine Artikel mehr ab und fügt keine
ein, sondern lädt `loadPoints`/Clustering aus der Datenbank, wenn `status` Neues meldet (der bisherige Ingest-Zyklus mit feedcore bleibt als
`BuiltinBackend` erhalten); Clustering, Lesezustand und Gewohnheiten bleiben im Programm. `maxAgeDays` aus `settings.json` wird dem Daemon über
`register` (`max_age_days`) mitgeteilt.
