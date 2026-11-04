# Prompt: Windows-Daemon nach dem Umbau bauen und testen

> Diesen Text unverändert an eine Claude-Sitzung auf dem Windows-Rechner geben (Arbeitsverzeichnis `Z:\coding\rss_news`).

---

Im Repo `Z:\coding\rss_news` wurde der Windows-Daemon (`feeddaemon\Windows`) umgebaut. Auf Linux ist alles gebaut und getestet,
die Windows-Teile sind nur mit `nim check --os:windows` geprüft, also **nie kompiliert, gelinkt oder ausgeführt**. Das ist deine Aufgabe.

## Was geändert wurde (nicht committet, siehe `git status` / `git diff feeddaemon`)
1. **`ack` löscht nichts mehr** (wie beim Linux-Daemon): Artikel bleiben `retention_days` im `store.db`. Entfernt wurden
   `pruneAcked`/`storePruneAcked`; `tests\test_store.nim` und `tests\test_pipe.nim` erwarten das neue Verhalten
   (Zahlen im Store nach den `ack`-Aufrufen, in Phase B wird zusätzlich `DELETE FROM articles` im Store ausgeführt).
2. **Gemeinsamer Code mit dem Linux-Daemon:** `feeddaemon\common\src\storebase.nim` (Schema, Verbindung, Retention,
   Abrufplanung, Ingest, Cursor, `storePrune(seenKeepSec)`) und `feeddaemon\common\src\feedlist.nim`. Beide werden mit `include`
   eingebunden, `src\feeddaemon\feedstore.nim` und `feedlist.nim` sind jetzt kurz (Windows behält nur `storePending`).
3. **Retention wie unter Linux:** `retention_days` ist `0` (nie löschen) bis `3650` (vorher 1–60). Geändert in `pipeserver.nim`
   (`set_config`), `feeddaemonctl.nim` (Feld „Keep headlines (days, 0=forever)“, 4 Stellen, leeres/ungültiges Feld wird abgelehnt) und
   den Tests. Neu: `registry.seenKeepSec()` (Dedup-Liste mindestens 60 Tage, sonst Abrufzeitraum der Apps + 30 Tage), vom
   Scheduler und `set_config` an `storePrune(seenKeepSec())` übergeben.

## Aufgaben
1. `git status` ansehen. **Nur diese Dateien gehören zu dieser Änderung** (`feeddaemon\Windows\...`, `feeddaemon\common\src\...`);
   alles andere ist fremde Arbeit, nicht anfassen.
2. Bauen: in `feeddaemon\Windows` `nimble build` (feeddaemon.exe und feeddaemonctl.exe). Fehler aus dem Umbau mit der kleinsten Änderung beheben.
   Typische Kandidaten: ein fehlender Import im per `include` eingebundenen Code (`tables`, `strutils`), ein Namenskonflikt zwischen
   `maxAgeSeconds(days)` (jetzt in `storebase.nim`) und `registry.maxAgeSeconds()`.
3. Tests: `nimble test` (startet `tests\test_pipe.exe` gegen den Daemon im Konsolenmodus) und `tests\test_store.exe`.
   Besonders prüfen: nach `ack` bleiben die Artikel im Store; `retention_days` 0 behält alte Artikel; `set_config` lehnt `-1` und `3651` ab.
   Vom Test für `set_config` mit Rechten (`elevated`) gibt es nur den Teil, der in einer Administrator-Konsole läuft: einmal so ausführen.
4. Klicktest `feeddaemonctl.exe`: Feld „Keep headlines (days, 0=forever)“ zeigt den Wert, `0` und `3650` lassen sich speichern (UAC-Abfrage),
   `3651`, ein leeres Feld und Text werden mit einer Meldung abgelehnt, die Beschriftung ist nicht abgeschnitten.
5. Mit einem laufenden Client prüfen, dass die Auslieferung noch geht (ein Programm anmelden, Feed abonnieren, Artikel kommen in `feeds.db` an).

## Ergebnis
Kurze Tabelle: Schritt | Ergebnis | Auffälligkeiten. Committe nur eigene Fixes (betroffene Dateien, Nachricht
`windows: fix store refactor (...)`), ohne `Co-Authored-By`, nicht pushen.
