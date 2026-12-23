# Nutzerhandbuch: FeedDaemon

Ein zentraler, ressourcenschonender Hintergrunddienst für RSS- und Atom-Feeds auf Desktop- und Serversystemen.

---

## Inhaltsverzeichnis

1. [Überblick & Konzept](#1-überblick--konzept)
   - [Warum FeedDaemon?](#warum-feeddaemon)
   - [Grundprinzip: Abruf und Auslieferung getrennt](#grundprinzip-abruf-und-auslieferung-getrennt)
   - [Unterstützte Plattformen & Betriebsarten](#unterstützte-plattformen--betriebsarten)
2. [Schnelleinstieg (Quickstart)](#2-schnelleinstieg-quickstart)
   - [Windows: Einrichtung in wenigen Schritten](#windows-einrichtung-in-wenigen-schritten)
   - [Linux: Einrichtung in wenigen Schritten](#linux-einrichtung-in-wenigen-schritten)
3. [Die grafische Steuerzentrale (feeddaemonctl)](#3-die-grafische-steuerzentrale-feeddaemonctl)
   - [feeddaemonctl unter Windows](#feeddaemonctl-unter-windows)
   - [feeddaemonctl unter Linux (GNOME)](#feeddaemonctl-unter-linux-gnome)
   - [Verwaltung mehrerer Daemons (Tabs)](#verwaltung-mehrerer-daemons-tabs)
4. [Kommandozeile & Dienststeuerung (CLI)](#4-kommandozeile--dienststeuerung-cli)
   - [Windows: feeddaemon.exe & Dienstverwaltung](#windows-feeddaemonexe--dienstverwaltung)
   - [Linux: feeddaemon-Befehlsreferenz](#linux-feeddaemon-befehlsreferenz)
5. [Konfiguration & Speicherpfade](#5-konfiguration--speicherpfade)
   - [Dateistruktur und Verzeichnisse](#dateistruktur-und-verzeichnisse)
   - [Einstellungen in config.json](#einstellungen-in-configjson)
   - [Umgebungsvariablen](#umgebungsvariablen)
6. [Netzwerkbetrieb & Multi-Geräte-Kopplung](#6-netzwerkbetrieb--multi-geräte-kopplung)
   - [Szenario: Linux-Server als 24/7-Zentrale](#szenario-linux-server-als-247-zentrale)
   - [Verschlüsselung (HTTPS & TLS-Zertifikate)](#verschlüsselung-https--tls-zertifikate)
   - [Kopplung (Pairing) zwischen Client und Server](#kopplung-pairing-zwischen-client-und-server)
   - [Manuelle Token-Verwaltung & Monitor-Token](#manuelle-token-verwaltung--monitor-token)
7. [Zusammenarbeit mit Desktop-Anwendungen](#7-zusammenarbeit-mit-desktop-anwendungen)
   - [Kompatible Programme (Newsboard, EchoChamber u. a.)](#kompatible-programme-newsboard-echochamber-u-a)
   - [Automatischer Fallback](#automatischer-fallback)
   - [Auslieferungsmodi: Pull, File-Sink und Push](#auslieferungsmodi-pull-file-sink-und-push)
8. [Abrufverhalten, Server-Höflichkeit & Selbstheilung](#8-abrufverhalten-server-höflichkeit--selbstheilung)
   - [Höfliches Abrufverhalten (Politeness)](#höfliches-abrufverhalten-politeness)
   - [Selbstheilende Feeds (Self-Healing)](#selbstheilende-feeds-self-healing)
9. [Wartung, Diagnose & Fehlerbehebung (Troubleshooting)](#9-wartung-diagnose--fehlerbehebung-troubleshooting)
   - [Logdateien finden und lesen](#logdateien-finden-und-lesen)
   - [Häufige Probleme und Lösungen](#häufige-probleme-und-lösungen)
10. [Sicherheitsmodell](#10-sicherheitsmodell)

---

## 1. Überblick & Konzept

### Warum FeedDaemon?

Klassische Feedreader (wie *Newsboard*, *EchoChamber*, *StoryArc* oder *Reader*) arbeiten meist autonom: Jedes Programm fragt in eigenen Intervallen Feeds ab, lädt Daten herunter, parst XML-Strukturen und speichert Artikel in einer lokalen SQLite-Datenbank. 

Wenn mehrere Programme genutzt werden oder der Computer zwischenzeitlich im Standby ist, entstehen typische Nachteile:
* **Mehrfachabrufe:** Dieselbe Nachrichtenquelle wird von mehreren Programmen separat geladen – unnötige Last für Netzwerk und Server.
* **Lücken bei Abwesenheit:** Ist keine App geöffnet, findet kein Abruf statt. Beim nächsten Start müssen erst langwierig alle Feeds synchronisiert werden.
* **Hoher Akku- und Ressourcenverbrauch:** Mehrere Hintergrund-Polling-Routinen belasten CPU und Speicher.

**FeedDaemon** löst dies durch eine zentrale Architektur: Ein einziger Hintergrunddienst kümmert sich um alle Feeds, speichert neue Artikel manipulationssicher in einer gemeinsamen Datenbank (`store.db`) und liefert sie zuverlässig an jede registrierte Anwendung aus.

### Grundprinzip: Abruf und Auslieferung getrennt

```
   Desktop-Apps ──subscribe/unsubscribe──▶  Abonnements (store.db)
                                              │ jede URL nur einmal, im kleinsten Intervall
                                              ▼
       Internet ◀──── Abruf (Dienst, läuft 24/7 autark) ────▶  Artikel (store.db)
                                                                 │ pro App ein Lese-Cursor
                                                                 ▼
                Lokale App-Datenbank / API-Pull  ◀── Auslieferung (mit Nutzerrechten)
                                                                 │
   Desktop-Apps ────────────────── ack: „bis ID N gelesen“ ──────▶ Cursor (löscht nichts)
```

1. **Abruf (Fetch):** Der Dienst benötigt keine Benutzeranmeldung. Er arbeitet stetig im Hintergrund, wertet Abonnements aus und fragt jede Feed-URL nur einmal im kleinsten von allen Apps gewünschten Intervall ab. Auch wenn alle News-Apps geschlossen sind, läuft der Abruf weiter.
2. **Auslieferung (Delivery):** Jede App besitzt ihren eigenen Fortschrittszeiger (Cursor). Neue Artikel werden der App entweder per API bereitgestellt (Pull-Modus) oder direkt in ihre lokale Datenbank geschrieben (File-Sink unter Windows).
3. **Quittierung & Aufbewahrung (Ack & Retention):** Bestätigt eine App den Empfang (`ack`), wird lediglich ihr Cursor nachgeführt. Artikel bleiben für eine definierte Anzahl von Tagen (`retention_days`, Standard: 30 Tage) im Speicher, damit auch später gestartete Apps den vollen Rückstand erhalten.

### Unterstützte Plattformen & Betriebsarten

* **Windows:**
  - Läuft als Windows-Systemdienst (`FeedDaemon`) unter dem Konto `LocalSystem`.
  - Lokale Kommunikation über Windows Named Pipes (`\\.\pipe\FeedDaemonPipe`).
  - Unterstützung für Direkt-Synchronisation in App-Datenbanken (`feeds.db` bzw. `matrix.db`) unter Wahrung der Benutzeridentität (Impersonation).
  - Sofortige Benachrichtigung via Windows Kernel-Events (`notify_event`).
* **Linux:**
  - Läuft als systemd-Benutzerdienst (`systemctl --user`).
  - Lokale Kommunikation über einen geschützten Unix Domain Socket (`feeddaemon.sock`, Dateirechte 0600).
  - Netzwerkzugriff über HTTP/HTTPS mit Server-Sent Events (SSE) für Push-Benachrichtigungen.
* **Hybrider LAN-Verbund:**
  - Ein sparsamer Linux-Rechner (z. B. Raspberry Pi oder Heimserver) holt Feeds rund um die Uhr ab.
  - Windows-PCs oder Laptops verbinden sich über das lokale Netzwerk via HTTPS mit dem Server.

---

## 2. Schnelleinstieg (Quickstart)

### Windows: Einrichtung in wenigen Schritten

1. **Dienst installieren und starten:**
   - Öffnen Sie `feeddaemonctl.exe` (die grafische Steuerzentrale).
   - Klicken Sie im Bereich *Service* auf **Install**. Bestätigen Sie den Windows-UAC-Dialog (Administratorrechte).
   - Der Dienst wird eingerichtet und automatisch gestartet. Die Statusanzeige wechselt auf `running`.
   *(Alternativ über eine Administrator-Konsole: `feeddaemon.exe install` und anschließend `sc start FeedDaemon`)*.
2. **News-App starten:**
   - Starten Sie Ihre gewohnte Anwendung (z. B. *Newsboard* oder *EchoChamber*).
   - Die Anwendung erkennt den Daemon automatisch und registriert ihre Feeds.
3. **Erfolg prüfen:**
   - In `feeddaemonctl.exe` erscheint das Programm in der Liste *Registered programs*.
   - Sobald Feeds abgerufen wurden, steigen die Zahlen in den Spalten `Articles` und `Delivered`.

### Linux: Einrichtung in wenigen Schritten

1. **Dienst als systemd-Benutzerdienst einrichten:**
   ```bash
   # Im FeedDaemon-Verzeichnis:
   nimble install_user
   systemctl --user enable --now feeddaemon
   ```
2. **Status überprüfen:**
   ```bash
   systemctl --user status feeddaemon
   feeddaemon status
   ```
3. **Grafische Steuerung starten (optional):**
   - Starten Sie `feeddaemonctl` aus dem Anwendungsmenü oder über das Terminal (`feeddaemonctl`).
   - Die GNOME-Oberfläche zeigt den Status des Dienstes und die registrierten Programme an.

---

## 3. Die grafische Steuerzentrale (feeddaemonctl)

Zur komfortablen Verwaltung existiert auf beiden Plattformen das Werkzeug `feeddaemonctl`.

### feeddaemonctl unter Windows

`feeddaemonctl.exe` ist ein schlankes, natives Windows-Programm. Es benötigt selbst keine Administratorrechte; Aktionen, die höhere Privilegien erfordern (wie das Starten oder Konfigurieren des Dienstes), fordern die Rechte bei Bedarf punktuell per UAC an.

![Steuerungsfenster Windows](Windows/README.md)

#### Hauptbereiche des Fensters

1. **Dienststeuerung (Obere Leiste):**
   - **Statusanzeige:** Zeigt an, ob der Dienst `running`, `stopped`, `missing` (nicht installiert) oder im Übergang ist.
   - **Start / Stop:** Startet oder beendet den Hintergrunddienst.
   - **Install / Uninstall:** Installiert oder entfernt den Windows-Dienst im System.
2. **Registrierte Programme (*Registered programs*):**
   - **Program:** Kennung der Anwendung (z. B. `newsboard`, `echochamber`).
   - **Authorized:** Zeigt `true`, wenn die Anmeldesitzung des Benutzers aktiv ist. Nach einem Rechner- oder Dienstneustart zeigt die Spalte temporär `false`, bis die Anwendung erneut gestartet wird.
   - **Status / Last run:** Zeitpunkt und Ergebnis des letzten Auslieferungslaufs.
   - **New:** Anzahl der im letzten Durchlauf neu hinzugekommenen Artikel.
   - **Feeds:** Gesamtzahl der von dieser App abonnierten Feeds.
   - **Delivered / Acked:** Fortlaufende Artikel-ID bis zu der ausgeliefert bzw. von der App quittiert wurde.
   - **Open:** Anzahl noch unquittierter Artikel im Rückstand.
   - **Folder:** Arbeitsordner der Anwendung (`work_dir`).
3. **Aktionsleiste:**
   - **Refresh now:** Stößt für das aktuell ausgewählte Programm sofort einen Abruf aller fälligen Feeds an.
   - **Open log:** Öffnet ein separates, sich live aktualisierendes Protokollfenster.
   - **Open data folder:** Öffnet das Datenverzeichnis (`%ProgramData%\FeedDaemon`) direkt im Windows Explorer.
   - **Keep headlines (days):** Zeigt die aktuelle Vorhaltezeit der Artikel. Durch Eingabe eines neuen Wertes (0 = unbegrenzt, maximal 3650 Tage) und Klick auf **Save** wird dieser im Dienst gespeichert.
4. **Feed-Liste (*Feeds*):**
   - Zeigt alle Feeds des im oberen Bereich markierten Programms:
     - `Name`, `URL`: Bezeichnung und Adresse der Quelle.
     - `Last fetch`: Datum und Uhrzeit des letzten erfolgreichen Abrufs.
     - `Articles`: Anzahl der aktuell im Speicher gehaltenen Artikel dieser Quelle.
     - `HTTP`: Letzter HTTP-Statuscode (z. B. `200` = OK, `304` = unverändert).
     - `Errors`: Zähler aufeinanderfolgender Fehler (führt zu automatischem Backoff).
     - `Status`: Aktueller Zustand (z. B. `ok`, `quiet` oder `disabled`).
   - **Kontextmenü (Rechtsklick auf einen Feed):**
     - *Copy URL:* Kopiert die Feed-Adresse in die Windows-Zwischenablage.
     - *Check feed:* Führt eine sofortige Live-Diagnose der Feed-URL durch (prüft Erreichbarkeit, Header, Antwortzeiten und Feed-Format) und zeigt das Ergebnis in einer Meldungsbox an.

---

### feeddaemonctl unter Linux (GNOME)

Unter Linux steht mit `src/feeddaemonctl.py` eine moderne GTK4- und Libadwaita-Anwendung zur Verfügung:

* **Systemd-Integration:** Zeigt den Zustand des Benutzerdienstes an und erlaubt Starten, Stoppen, Einrichten und Entfernen per Mausklick.
* **Live-Log:** Ein integrierter Betrachter liest das systemd-Journal (`journalctl --user -u feeddaemon`) oder die Logdatei und scrollt bei neuen Ereignissen automatisch mit.
* **Token- und Zugriffsverwaltung:** Erlaubt das Erzeugen und Widerrufen von Zugriffs-Tokens für Remote-Clients.
* **Pairing-Anfragen:** Wenn ein Rechner im LAN Zugriff anfordert, erscheint ein Genehmigungsdialog (Details siehe [Kopplung (Pairing)](#kopplung-pairing-zwischen-client-und-server)).

---

### Verwaltung mehrerer Daemons (Tabs)

`feeddaemonctl.exe` unterstützt Registerkarten (Tabs):
* **Tab „Local“:** Steuert den lokalen Windows-Dienst über die Named Pipe.
* **Zusätzliche Tabs:** Steuern entfernte Daemons (z. B. auf einem Linux-Server) über HTTP(S).
  - Über **Add daemon...** tragen Sie Name, Server-URL (z. B. `https://192.168.1.50:8765`) und das Zugriffs-Token ein.
  - Mit **Request access...** kann der bequeme 4-stellige Pairing-Code genutzt werden, ohne Tokens manuell kopieren zu müssen.
  - Das Kontrollkästchen *Allow untrusted certificate* gestattet Verbindungen mit selbstsignierten TLS-Zertifikaten im Heimnetz.

---

## 4. Kommandozeile & Dienststeuerung (CLI)

Für Server, Skripte und fortgeschrittene Anwender stehen vollständige CLI-Schnittstellen zur Verfügung.

### Windows: feeddaemon.exe & Dienstverwaltung

Die ausführbare Datei `feeddaemon.exe` steuert den Lebenszyklus des Windows-Dienstes:

| Befehl | Beschreibung |
|---|---|
| `feeddaemon.exe install` | Registriert `FeedDaemon` als automatisch startenden Windows-Dienst (erfordert Administrator-Eingabeaufforderung). |
| `feeddaemon.exe uninstall` | Beendet und entfernt den Windows-Dienst aus dem System. |
| `feeddaemon.exe run` | Führt den Daemon im Vordergrund in der Konsole aus. Ideal zur Fehlersuche; beenden mit `Strg+C`. |

Standard-Windows-Dienstbefehle (aus PowerShell oder Eingabeaufforderung):
```powershell
# Status abfragen
sc.exe query FeedDaemon

# Dienst starten / stoppen
sc.exe start FeedDaemon
sc.exe stop FeedDaemon
```

---

### Linux: feeddaemon-Befehlsreferenz

Unter Linux bietet die Binärdatei `feeddaemon` umfangreiche Unterbefehle:

#### 1. Betrieb und Ausführung
```bash
# Dienst im Vordergrund starten (inklusive ausführlicher Ausgabe)
feeddaemon run --verbose

# Netzwerkoptionen beim Start:
feeddaemon run --http 0.0.0.0:8765          # HTTPS/HTTP an alle Schnittstellen binden
feeddaemon run --http-plain 0.0.0.0:8766    # Zusätzlicher unverschlüsselter HTTP-Port
feeddaemon run --no-http                    # Reiner Unix-Socket-Betrieb, kein Netzwerk
feeddaemon run --insecure-http              # Erlaubt unverschlüsseltes HTTP auf externen IPs
```

#### 2. Status & Steuerung
```bash
# Status aller registrierten Apps und des Speichers anzeigen
feeddaemon status

# Sofortigen Abruf auslösen (für alle Apps oder eine bestimmte App)
feeddaemon refresh
feeddaemon refresh newsboard

# Aufbewahrungsdauer anzeigen oder auf N Tage setzen (0 = unbegrenzt)
feeddaemon retention
feeddaemon retention 60
```

#### 3. Token- und Rechteverwaltung (für Remote-Clients)
```bash
# Neues Token für die App "winpc" mit 15 Minuten Standardintervall erzeugen:
feeddaemon token create winpc 15

# Token einer App widerrufen:
feeddaemon token revoke winpc

# Monitor-Token erzeugen (berechtigt zum Einsehen aller Apps, Feeds und Logs):
feeddaemon token create --all
```

#### 4. Kopplung (Pairing) per Terminal
```bash
# Offene Kopplungsanfragen anzeigen:
feeddaemon pair

# Anfrage mit 4-stelligem Code genehmigen:
feeddaemon pair allow 4821

# Anfrage ablehnen:
feeddaemon pair deny 4821
```

#### 5. TLS-Zertifikate erstellen
```bash
# Selbstsigniertes Zertifikat für die IP des Servers erzeugen:
feeddaemon cert create --ip 192.168.1.100 --days 825
```
Gibt den Pfad des erzeugten Zertifikats und dessen SHA-256-Fingerprint aus.

---

## 5. Konfiguration & Speicherpfade

### Dateistruktur und Verzeichnisse

#### Standardpfade unter Windows
* **Daten & Dienstkonfiguration:** `%ProgramData%\FeedDaemon\` (in der Regel `C:\ProgramData\FeedDaemon\`)
  - `store.db` / `store.db-wal`: Die zentrale SQLite-Datenbank aller Feeds und Artikel.
  - `registry.json`: Registrierte Anwendungen, deren Standardintervalle und Benutzer-SIDs.
  - `feedstate.json`: Zwischengespeicherte HTTP-Zustände (ETags, `Last-Modified`, Backoff-Zeiten).
  - `feeddaemon.log`: Protokolldatei des Dienstes (rotiert automatisch bei 512 KB).
  - `config.json`: Optionale Konfigurationsdatei.
* **Einstellungen der Steuerungs-GUI:** `%APPDATA%\FeedDaemon\feeddaemonctl.json` (gespeicherte Remote-Daemons, Sortierungen).
* **Named Pipe:** `\\.\pipe\FeedDaemonPipe`

#### Standardpfade unter Linux
* **Daten & Konfiguration:** `~/.local/share/feeddaemon/` (respektiert `$XDG_DATA_HOME`)
  - `store.db`: SQLite-Datenbank.
  - `registry.json`: App-Registrierungen und Tokens.
  - `config.json`: Konfiguration.
  - `tls/cert.pem` & `tls/key.pem`: TLS-Schlüssel und Zertifikat.
  - `feeddaemon.log`: Protokolldatei (wenn nicht via systemd ausgeführt).
* **Socket:** `$XDG_RUNTIME_DIR/feeddaemon.sock` (z. B. `/run/user/1000/feeddaemon.sock`)
* **systemd-Unit:** `~/.config/systemd/user/feeddaemon.service`

---

### Einstellungen in config.json

Die Datei `config.json` befindet sich im Datenverzeichnis des Daemons. Änderungen werden beim nächsten Start oder bei Verwendung der entsprechenden Befehle wirksam.

Beispiel einer vollständigen Konfiguration:

```json
{
  "retention_days": 30,
  "contact": "https://meine-domain.de/kontakt",
  "allow_private_hosts": false,
  "http": "0.0.0.0:8765",
  "http_plain": "0.0.0.0:8766",
  "tls_cert": "/pfad/zu/cert.pem",
  "tls_key": "/pfad/zu/key.pem"
}
```

#### Parameter-Erklärung

| Schlüssel | Typ | Standard | Beschreibung |
|---|---|---|---|
| `retention_days` | Zahl | `30` | Aufbewahrungszeit für Artikel in Tagen. Wert `0` behält Artikel dauerhaft (Maximum: `3650`). |
| `contact` | Text | `""` | Optionale Kontaktadresse (Webseite oder E-Mail). Wird an den User-Agent des Abrufers angehängt: `FeedDaemon/1.x (+https://...)`. |
| `allow_private_hosts` | Boolean | `false` | **Sicherheitsfilter:** Verhindert Abrufe von `localhost`, `127.0.0.1` oder privaten Heimnetz-IPs (Schutz vor SSRF). Muss auf `true` gesetzt werden, wenn Sie lokale Feed-Generatoren wie *RSS-Bridge* auf demselben Server abfragen. |
| `http` | Text | `"127.0.0.1:8765"` | *(Nur Linux)* IP-Adresse und Port für den HTTP(S)-Endpunkt. Bei vorhandenem Zertifikat wird automatisch HTTPS aktiviert. |
| `http_plain` | Text | `""` | *(Nur Linux)* Optionaler zusätzlicher Port für unverschlüsseltes HTTP im LAN (z. B. `"0.0.0.0:8766"`). **Achtung:** Tokens und Inhalte werden hier im Klartext übertragen. |
| `tls_cert` | Text | `<data>/tls/cert.pem` | *(Nur Linux)* Pfad zum TLS-Zertifikat. |
| `tls_key` | Text | `<data>/tls/key.pem` | *(Nur Linux)* Pfad zum privaten TLS-Schlüssel. |

---

### Umgebungsvariablen

Das Verhalten des Daemons und der Werkzeuge kann über Umgebungsvariablen angepasst werden:

* `FEEDDAEMON_DATA`: Überschreibt den Pfad zum Datenverzeichnis (nützlich für Tests oder portable Installationen).
* `FEEDDAEMON_PIPE`: *(Windows)* Überschreibt den Namen der Named Pipe (Standard: `\\.\pipe\FeedDaemonPipe`).
* `FEEDDAEMON_SOCKET`: *(Linux)* Überschreibt den Pfad zum Unix Domain Socket.

---

## 6. Netzwerkbetrieb & Multi-Geräte-Kopplung

### Szenario: Linux-Server als 24/7-Zentrale

Ein besonders effizientes Setup besteht darin, FeedDaemon auf einem ständig laufenden Linux-System (Home-Server, Raspberry Pi, NAS) zu betreiben. Die Desktop-PCs im Haushalt rufen die Artikel nur noch über das lokale Netzwerk ab.

```
 [ Heimserver / Raspberry Pi ]
   └─ FeedDaemon (24/7 online) ──── holt Feeds aus dem Internet ab
         ▲              ▲
      (HTTPS)        (HTTPS)
         │              │
 [ Windows-Desktop ]  [ Laptop ]
   - Newsboard          - EchoChamber
   - feeddaemonctl      - feeddaemonctl
```

---

### Verschlüsselung (HTTPS & TLS-Zertifikate)

Wenn der Daemon an externe Schnittstellen gebunden wird (`0.0.0.0`), verlangt er zwingend eine TLS-Verschlüsselung, um Klartextübertragungen von Zugriffs-Tokens zu verhindern.

1. **Zertifikat auf dem Server erzeugen:**
   ```bash
   feeddaemon cert create --ip 192.168.1.50
   ```
   Der Befehl erzeugt ein modernes ECDSA-Zertifikat und gibt den SHA-256-Fingerprint aus.
2. **Bind-Adresse in `config.json` konfigurieren:**
   Setzen Sie `"http": "0.0.0.0:8765"`.
3. **Verbindung absichern:**
   Clients können entweder:
   - Die Option *Allow untrusted certificate* in `feeddaemonctl` aktivieren (akzeptiert das Zertifikat im sicheren Heimnetz).
   - Oder das Serverzertifikat auf dem Client als vertrauenswürdig hinterlegen.

---

### Kopplung (Pairing) zwischen Client und Server

Um einen neuen Client anzubinden, ist keine manuelle Eingabe kryptischer Schlüssel erforderlich:

1. **Am Client (z. B. Windows-PC):**
   - Öffnen Sie `feeddaemonctl.exe` und klicken Sie auf **Add daemon...**.
   - Tragen Sie den Namen und die Server-URL ein (z. B. `https://192.168.1.50:8765`).
   - Klicken Sie auf **Request access...**.
   - Das Fenster zeigt nun einen **4-stelligen Bestätigungscode** an (z. B. `7391`).
2. **Am Server (Linux):**
   - *Mit grafischer Oberfläche:* In `feeddaemonctl` erscheint automatisch ein Genehmigungsfenster mit Programmname, IP-Adresse und Code -> Klick auf **Allow**.
   - *Per Terminal:* 
     ```bash
     feeddaemon pair
     # Zeigt z. B.: 7391  winpc from 192.168.1.20 ...
     feeddaemon pair allow 7391
     ```
3. **Abschluss:**
   - Der Client empfängt das erteilte Token vollautomatisch. Die Verbindung ist dauerhaft hergestellt.

---

### Manuelle Token-Verwaltung & Monitor-Token

Tokens können auf dem Server auch manuell verwaltet werden:

```bash
# Token für einen Windows-Rechner anlegen:
feeddaemon token create desktop-peter 15
# Gibt das Token aus (z. B. fd_tok_abcdef123456...)

# Monitor-Token für Administratoren erzeugen:
feeddaemon token create --all
```
Ein Monitor-Token (`--all`) berechtigt zum Auslesen des Status aller Programme und Feeds sowie zum Auslösen von Aktualisierungen, darf jedoch keine Feed-Abonnements verändern.

---

## 7. Zusammenarbeit mit Desktop-Anwendungen

### Kompatible Programme

Die gesamte Familie der Desktop-News-Apps nutzt die gemeinsame Client-Bibliothek `feeddaemonclient`:
* **Newsboard:** Moderner Kachel- und Spalten-Reader.
* **EchoChamber:** Stimmungs- und Polarisierungsanalyse mit lokaler KI.
* **StoryArc:** Themenbündelung und Zeitleisten-Darstellung.
* **Reader / Reader2:** Schlanker, ablenkungsfreier Dokument- und Feed-Leser.
* **MidashiGawa, Ambient, mycel, SignalGrid, PaperSuite:** Spezialisierte Reader- und Dashboard-Werkzeuge.

### Automatischer Fallback

Die Integration ist **vollständig ausfallsicher**:
* Beim Programmstart prüft die App, ob der lokale oder konfigurierte Remote-Daemon erreichbar ist (`AutoBackend`).
* Ist der Daemon aktiv, delegiert die App sämtliche Abrufe an ihn.
* Ist der Daemon nicht erreichbar oder gestoppt, **fällt die App nahtlos auf ihren internen Abrufmechanismus zurück**. Der Nutzer kann ohne Unterbrechung weiterlesen.
* Sobald der Daemon wieder startet, schaltet die App im laufenden Betrieb automatisch wieder auf den Daemon um.

### Auslieferungsmodi: Pull, File-Sink und Push

Je nach Betriebssystem und Konfiguration kommen unterschiedliche Auslieferungsverfahren zum Einsatz:

| Modus | Plattform | Funktionsweise |
|---|---|---|
| **Pull-Modus** | Linux & Windows (Standard API v1) | Die App fragt neue Artikel über die Aktion `articles` ab, verarbeitet sie und bestätigt sie mit `ack`. Der Daemon speichert den Lesefortschritt. |
| **File-Sink** | Windows (Legacy/Lokal) | Für Apps, die ein `work_dir` angeben, kopiert der Windows-Dienst neue Artikel direkt in die lokale App-Datenbank (`feeds.db` bzw. `matrix.db`). |
| **Push-Benachrichtigung** | Alle | Statt ständig nachzufragen, wird die App bei neuen Artikeln sofort geweckt: über Windows Kernel-Events (`notify_event`), Unix-Socket (`watch`) oder HTTP Server-Sent Events (`/events`). |

---

## 8. Abrufverhalten, Server-Höflichkeit & Selbstheilung

### Höfliches Abrufverhalten (Politeness)

FeedDaemon wurde nach strengen Standards für Netzwerkhöflichkeit entwickelt:

1. **Bedingte Abrufe (Conditional GET):**
   - Der Daemon speichert HTTP-Header wie `ETag` und `Last-Modified`.
   - Bei Folgeabrufen wird dem Webserver mitgeteilt, welchen Stand der Daemon besitzt. Sendet der Server `304 Not Modified`, werden 0 Bytes Artikeldaten übertragen.
2. **Adaptive Abrufintervalle bei ruhigen Feeds:**
   - Liefert ein Feed bei einer Prüfung keine neuen Artikel, wird der nächste Abruf um den Faktor **1,5x** hinausgezögert.
   - Dies wiederholt sich schrittweise bis zum maximal **8-fachen** des Basisintervalls (z. B. von 15 Minuten schrittweise auf bis zu 120 Minuten).
   - Sobald ein neuer Artikel erscheint, wird das Intervall sofort wieder auf das Basisintervall zurückgesetzt.
3. **Fehler-Backoff & Schutz vor Überlastung:**
   - Scheitert ein Abruf (Netzwerkfehler, Serverfehler 5xx), verdoppelt sich die Wartezeit bis zur nächsten Prüfung schrittweise bis auf maximal **6 Stunden**.
   - Sendet ein Server den Header `Retry-After`, hält sich FeedDaemon strikt an die vorgegebene Wartezeit.
4. **Spam-Schutz bei manueller Aktualisierung:**
   - Wiederholte Klicks auf „Refresh now“ fragen dieselbe Feed-URL höchstens einmal alle 60 Sekunden ab.
   - Ein zufälliger Zeitversatz (Jitter) verhindert Lastspitzen auf Zielservern.

---

### Selbstheilende Feeds (Self-Healing)

Wenn Webseiten umstrukturiert werden, ändern sich häufig Feed-Adressen oder alte URLs liefern Fehler wie `404 Not Found` oder `410 Gone`.

FeedDaemon enthält eine intelligente Reparaturfunktion:
1. **Erkennung:** Schlägt ein Feed über mindestens 24 Stunden und bei mindestens 3 aufeinanderfolgenden Versuchen fehl, wird er für die Selbstheilung markiert.
2. **Kandidatensuche:** Über das integrierte Suchmodul (`feedseeker`) wird die Hauptseite der betreffenden Webpräsenz nach alternativen Feed-Links durchsucht.
3. **Inhaltsprüfung:** Gefundene Kandidaten werden heruntergeladen und mit den bisher in `store.db` gespeicherten Artikeln verglichen. Stimmen mindestens **75 %** der Artikel (Links, GUIDs oder Titel) überein, gilt der Ersatzfeed als verifiziert.
4. **Automatische Migration:** Der Daemon aktualisiert die Feed-URL in der Datenbank. Alle Apps werden automatisch und ohne manuelles Eingreifen auf die neue Adresse umgestellt.

---

## 9. Wartung, Diagnose & Fehlerbehebung (Troubleshooting)

### Logdateien finden und lesen

#### Unter Windows
* Datei: `C:\ProgramData\FeedDaemon\feeddaemon.log`
* Bequemer Zugriff: In `feeddaemonctl.exe` auf **Open log** klicken.
* Das Protokoll verzeichnet:
  - Jeden Abrufzyklus mit Ergebnis (`ok`, `unchanged`, `FAILED`).
  - Zustellungen an registrierte Programme.
  - Eventuelle Netzwerkabbrüche oder Dateifehler.

#### Unter Linux
* Im Vordergrundbetrieb: Terminalausgabe mit Flag `--verbose`.
* Im systemd-Betrieb:
  ```bash
  # Letzte Protokollzeilen anzeigen:
  journalctl --user -u feeddaemon -e

  # Protokoll live verfolgen:
  journalctl --user -u feeddaemon -f
  ```

---

### Häufige Probleme und Lösungen

#### 1. Windows: Dienst lässt sich nicht starten / Fehler „Access Denied“
* **Ursache:** Die Dienstverwaltung erfordert administrative Rechte.
* **Lösung:** Starten Sie `feeddaemonctl.exe` normal und bestätigen Sie die UAC-Abfrage bei Klick auf *Install* oder *Start*. Falls Sie die Konsole nutzen, öffnen Sie die PowerShell oder `cmd.exe` mit Rechtsklick -> *Als Administrator ausführen*.

#### 2. Windows: Programm zeigt „Waiting for sign-in“ / `authorized: false`
* **Ursache:** Nach einem Neustart des Windows-Dienstes sind die Sitzungstokens temporär abgelaufen (Sicherheitsmodell).
* **Lösung:** Starten Sie das betroffene Programm (z. B. Newsboard) einmal neu. Das Programm meldet sich automatisch neu an, woraufhin die Auslieferung sofort fortgesetzt wird.

#### 3. Feed schlägt fehl mit „Private / local network hosts not allowed“
* **Ursache:** Die Feed-URL verweist auf `localhost`, `127.0.0.1` oder eine private LAN-IP. FeedDaemon blockiert dies standardmäßig als Schutzmaßnahme.
* **Lösung:** Fügen Sie in Ihrer `config.json` die Option `"allow_private_hosts": true` ein und starten Sie den Dienst neu.

#### 4. Remote-Verbindung schlägt fehl: „Certificate not trusted“
* **Ursache:** Der Linux-Server verwendet ein selbstsigniertes TLS-Zertifikat.
* **Lösung:** Aktivieren Sie beim Hinzufügen des Daemons in `feeddaemonctl.exe` das Kontrollkästchen **Allow untrusted certificate**.

#### 5. Datenbankgröße & Speicherplatzverbrauch
* **Frage:** Wächst `store.db` endlos an?
* **Antwort:** Nein. Artikel, die älter als `retention_days` (Standard: 30 Tage) sind, werden bei jedem Aufräumzyklus automatisch gelöscht. Der freigewordene Speicherplatz wird mittels SQLite `incremental_vacuum` direkt an das Dateisystem zurückgegeben.

---

## 10. Sicherheitsmodell

FeedDaemon wurde unter strengen Sicherheitsaspekten konzipiert:

* **Privilegien-Trennung unter Windows:**
  - Der Dienst selbst läuft als `LocalSystem`, um unabhängig von Benutzeranmeldungen Feeds abrufen zu können.
  - Sämtliche Dateizugriffe auf Verzeichnisse von Benutzern (`work_dir`, Datenbanken der Apps) erfolgen jedoch ausnahmslos unter **Impersonation** der Identität des aufrufenden Benutzers. Der Dienst kann niemals an Orte schreiben, auf die der angemeldete Nutzer selbst keinen Zugriff hat.
  - Jede registrierte `app_id` ist fest an die Windows-Sicherheitskennung (SID) des registrierenden Benutzers gebunden. Andere Benutzer auf demselben Rechner können fremde Apps weder manipulieren noch deren Status einsehen.
* **Schutz auf Linux:**
  - Der lokale Unix Domain Socket liegt im benutzereigenen Runtime-Verzeichnis und ist mit Dateirechten `0600` geschützt (ausschließlich der eigene Benutzer hat Zugriff).
* **Netzwerksicherheit:**
  - Über das Netzwerk sind ohne gültiges Bearer-Token ausschließlich die Aktionen `ping`, `health` und die Kopplungsanfrage (`pair_request`) erreichbar.
  - Administrative Eingriffe (wie das Ändern der Aufbewahrungsdauer oder das Erzeugen von Tokens) sind über das Netzwerk grundsätzlich gesperrt und nur lokal am Host möglich.
  - Ein integrierter Ratenbegrenzer schützt vor Überflutung von Kopplungsanfragen und Verbindungsversuchen.
