# Essay: Wie der Windows-Client für den Linux-Daemon angepasst werden muss

## Ausgangslage: ein Client, der von einer Pipe ausgeht

Die Bibliothek `common/Windows/feeddaemonclient` besteht aus vier Schichten. `daemonclient.nim` spricht über `CallNamedPipeW` genau eine JSON-Anfrage mit einer Antwort. `feedbackend.nim` kapselt das in `DaemonBackend`, `BuiltinBackend` und `AutoBackend`. `AutoBackend` wählt beim Start per `ping` und `register` den Daemon, fällt nach zwei Fehlern auf den eigenen Abruf zurück und schaut alle fünf Minuten nach, ob der Daemon wieder da ist. `feedlink.nim` lässt das Ganze auf einem eigenen Thread laufen und wartet per `WaitForMultipleObjects` auf ein Kernel-Event. `feedsdb.nim` liest schließlich die Datei `feeds.db`, die der Daemon in das `work_dir` der App geschrieben hat. Pro App übersetzt eine kleine `daemonfeed.nim` die Zeilen in die eigenen Typen.

Dieses Design nimmt vier Dinge als gegeben an. Der Daemon läuft auf demselben Rechner. Die Identität steckt im Windows-Token des Aufrufers. Die Artikel kommen als Datei im Arbeitsverzeichnis an. Der Push ist ein benanntes Kernel-Event. Der Linux-Daemon erfüllt keine dieser vier Annahmen. Gleichzeitig ist die Architektur des Clients gut genug, dass sich die Anpassung auf wenige Nahtstellen beschränken lässt. Die Apps selbst und die Aufrufer von `feedlink` müssen im Idealfall nicht geändert werden.

## Nahtstelle 1: der Transport

`daemonCall(req)` ist die einzige Stelle, die die Pipe kennt. Sie bekommt ein zweites Gesicht: `POST <url>/rpc` mit dem Header `Authorization: Bearer <token>` und dem JSON als Body. Für HTTPS und die Zertifikatsprüfung bietet sich WinHTTP an, das in `common/Windows/winhttp` schon eingebunden ist. Dort existiert allerdings nur `httpGet`. Es braucht ein `httpPost` mit eigenen Headern und eine Variante mit Streaming für den Push.

Neu ist die Konfiguration. Das Setting `"feedDaemon"` kennt heute `auto` und `never`. Dazu kommen die Werte `remote` (Adresse und Token) sowie die Felder `feedDaemonUrl` und `feedDaemonToken`. Das Token ist ein Geheimnis. Es gehört nicht im Klartext in `settings.json`, sondern über DPAPI (`CryptProtectData`) verschlüsselt oder in den Windows-Anmeldeinformationsspeicher. Es darf auch nicht im Debug-Bericht auftauchen, den `daemonfeed.nim` erzeugt.

Fehler müssen sauber abgebildet werden. Die Fallback-Logik hängt an der Zeichenkette `NotReachable`. Verbindungsfehler und Zeitüberschreitungen werden darauf abgebildet. Ein HTTP 401 dagegen heißt "Token abgelehnt" und soll als eigener Grund angezeigt werden. Der Fallback springt nach zwei gescheiterten Aufrufen an. Das ist für eine Pipe richtig, über ein Netz aber zu nervös: Ein kurzer WLAN-Aussetzer würde den eigenen Abruf starten und fünf Minuten später wieder abschalten. Besser ist ein zeitbasierter Schwellwert, etwa 60 Sekunden ohne Erfolg. Der Pipe-Timeout von zwei Sekunden muss für das Netz auf fünf bis zehn Sekunden steigen.

## Nahtstelle 2: die Daten kommen nicht mehr als Datei

Der Linux-Daemon schreibt nicht in `feeds.db`, sondern liefert Artikel über die Aktion `articles` mit einem `after_id`-Cursor. Der Client muss deshalb selbst übernehmen, was bisher der Daemon tat. Der kleinste Eingriff ist ein Sync-Schritt: Der Client holt die Artikel, schreibt sie in eine lokale `feeds.db` mit demselben Schema (`articles`, `UNIQUE url`) und merkt sich in einer kleinen Meta-Tabelle die letzte Remote-ID. Alles darüber bleibt unverändert: `feedsdb.readArticles`, `drainDaemonRows` und jede `daemonfeed.nim` lesen weiter eine lokale Datei. Dafür braucht es ein schreibendes Gegenstück zu `feedsdb.nim`, wieder über `winsqlite3.dll`.

Die Reihenfolge ist wichtig. Zuerst werden die Zeilen und die neue Remote-ID in einer Transaktion geschrieben, erst danach folgt `ack`. Das entspricht der bisherigen Regel, dass erst bestätigt wird, wenn die Artikel im eigenen Zustand sind. Weil `url` eindeutig ist, schadet eine Wiederholung nach einem Abbruch nicht. Der Wert `upTo`, den `feedlink` an die Apps meldet und den sie mit `linkAck` zurückgeben, ist dann die Remote-ID. Auch das passt zu den vorhandenen Aufrufern.

Eine Grenze bleibt: EchoChamber und EntityMesh haben eigene Datenbanken (`matrix.db`) mit Bewertungslogik, die der Linux-Daemon nicht bedient. Für sie reicht der generische Weg nicht. Sie müssten die gepullten Artikel direkt in ihren eigenen Speicher einspielen. Das sollte erst nach den Apps mit `feeds.db` angegangen werden.

## Nahtstelle 3: der Push

Der Windows-Client benutzt heute `wakeHandle()`, ein HANDLE, auf das `feedlink` und die Worker neben ihren eigenen Events warten. Diese Schnittstelle kann bleiben. Der Client bekommt einen Empfänger-Thread, der `GET /events` offen hält (Server-Sent Events) und bei `event: new_articles` ein lokales Auto-Reset-Event setzt. `wakeHandle()` gibt dieses Event zurück. Für `feedlink` und die Apps ändert sich nichts. Der Verbindungsaufbau geht von Windows aus, es muss also keine Firewall-Regel für eingehende Verbindungen geben.

Der Empfänger muss mit Abbrüchen umgehen können. Er verbindet sich mit Backoff neu (1, 2, 4 … bis 60 Sekunden) und schickt `?after_id=` mit der letzten bekannten ID. Er braucht einen Wachhund: Der Daemon sendet alle 30 Sekunden einen Heartbeat, kommt 90 Sekunden nichts, wird die Verbindung neu aufgebaut. Das Empfangs-Timeout von WinHTTP muss dazu passend lang sein. Das periodische Nachfragen bleibt als Sicherheitsnetz erhalten, wie bisher.

## Nahtstelle 4: Protokollunterschiede, die den Client brechen

Beim Lesen des Codes sind zwei Stellen aufgefallen, die ohne Anpassung zu falschem Verhalten führen würden.

Erstens liest `parseStatus` die Felder `authorized`, `last_run`, `last_status` und `last_new` aus der `status`-Antwort. Der Linux-Daemon liefert sie nicht. Das fehlende `authorized` ergibt `false`, und `daemonText` zeigt dauerhaft "waiting for sign-in". Zweitens meldet `pollForNew` neue Daten, sobald `delivered_up_to` wächst. Im Pull-Modell steigt dieser Wert aber erst, wenn jemand `articles` abgeholt hat. Der Client würde also nie neue Artikel bemerken.

Zwei Wege sind möglich. Der Client kann im Remote-Modus `status` gar nicht auswerten und stattdessen direkt `articles` mit dem gespeicherten Cursor aufrufen. Eine leere Antwort ist billig. Dazu kann der Linux-Daemon `status` um `authorized: true`, `latest_id`, `last_run`, `last_status` und `last_new` erweitern, damit die Statuszeile sinnvolle Werte zeigt. Ich empfehle beides: Der Client fragt `articles` ab, und der Daemon füllt die Statusfelder.

Außerdem entfallen `work_dir`, `feeds_file`, `notify` und `max_age_days` beim Registrieren. Der Server ignoriert sie, das stört nicht. Bei HTTP legt das Token fest, für welche App der Client handelt. Ein `app_id` im Request ist ohne Wirkung. Zwei Windows-Rechner mit demselben Token würden sich dieselben Abonnements teilen. Deshalb bekommt jeder Rechner und jede App ein eigenes Token mit eigener `app_id`.

## Struktur im Code

Der Eingriff in `feedbackend.nim` kann klein bleiben. `DaemonBackend` bekommt einen Modus `remote`, der vier Methoden umlenkt: `call`, `engage`, `pollForNew` und `wakeHandle`. `AutoBackend` bleibt wie es ist, bekommt aber `dsRemote` als weitere `DaemonSetting`-Stufe und wählt bei `remote` die Netzvariante statt der Pipe. Neu sind drei Dateien: `httpcall.nim` (POST mit Bearer-Token), `remotesync.nim` (Pull, lokales Schreiben, Cursor, Ack) und `pushstream.nim` (SSE-Thread mit Event). Die Stellen in `daemonfeed.nim` der Apps bleiben unverändert, abgesehen von den neuen Einstellungsfeldern.

## Tests und Reihenfolge

Die bestehenden Tests starten `feeddaemon.exe` über `daemonharness.nim`. Für die Remote-Variante braucht es einen kleinen Fake-Server auf Basis von `std/asynchttpserver`, der `/rpc` und `/events` nachstellt, und einen Integrationstest gegen den echten Linux-Daemon, dessen URL und Token aus Umgebungsvariablen kommen. Geprüft werden müssen mindestens: Push weckt `feedlink`, Wiederverbindung nach Abbruch ohne verlorene oder doppelte Artikel, 401, ein Absturz des Servers mitten im Sync und das Umschalten in beide Richtungen.

Eine vernünftige Reihenfolge ist: Statusfelder im Linux-Daemon ergänzen, dann `httpcall.nim` und den Pull-Sync, danach den Push-Thread und zuletzt die Einstellungen mit der Token-Verschlüsselung. Danach lässt sich eine App wie newsboard vollständig prüfen, bevor die anderen folgen.

## Offene Entscheidungen
- Token in DPAPI oder im Anmeldeinformationsspeicher?
- Soll der Linux-Daemon `status` erweitert bekommen (empfohlen)?
- Zuerst nur Apps mit `feeds.db` (newsboard, MidashiGawa, …) und EchoChamber später?
