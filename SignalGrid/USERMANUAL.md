# SignalGrid – Benutzerhandbuch (User Manual)

SignalGrid ist ein tastaturzentrierter („keyboard-first“), extrem kompakter News-Reader für RSS- und Atom-Feeds. Es richtet sich an Entwickler, Journalisten und Power-User, die Hunderte von Artikeln in Sekundenschnelle erfassen möchten, ohne von überladenen Web-Oberflächen oder langsamen Ladezeiten ausgebremst zu werden.

SignalGrid existiert in drei Implementierungen, die dasselbe Bedienkonzept, dieselben Tastaturkürzel und dieselben Dateiformate teilen:
- **Windows:** Hochperformante native Win32-Applikation mit Direct2D/DirectWrite (~330 KB Binärdatei, minimale Latenz, kein UI-Framework-Ballast).
- **Linux:** Native GTK 4-Applikation gerendert mit Cairo/Pango auf demselben zellbasierten Raster (Wayland & X11).
- **Node.js / Terminal (TUI):** Konsolenanwendung mit synchronisiertem Cell-Buffer-Renderer für Terminal-Emulatoren (Tabby, Windows Terminal, Kitty, Alacritty etc.).

---

## Inhaltsverzeichnis

1. [Schnellstart](#1-schnellstart)
2. [Bildschirmaufbau & Layout](#2-bildschirmaufbau--layout)
3. [Tastatursteuerung & Navigation](#3-tastatursteuerung--navigation)
4. [Mausbedienung](#4-mausbedienung)
5. [Sortierung & Relevanz-Erkennung](#5-sortierung--relevanz-erkennung)
6. [Befehlszeile (Command Mode)](#6-befehlszeile-command-mode)
7. [Suche, Filter & Ignore-Listen](#7-suche-filter--ignore-listen)
8. [KI-gestützte Bewertung (Optional)](#8-ki-gestützte-bewertung-optional)
9. [Anbindung an den Feeddaemon](#9-anbindung-an-den-feeddaemon)
10. [Konfigurationsdatei `feeds.txt`](#10-konfigurationsdatei-feedstxt)
11. [Dateien, Pfade & Befehlszeilenparameter](#11-dateien-pfade--befehlszeilenparameter)
12. [Häufige Fragen & Fehlerbehebung (FAQ)](#12-häufige-fragen--fehlerbehebung-faq)

---

## 1. Schnellstart

### Starten der Anwendung

- **Windows:** Starte `signalgrid.exe`.
- **Linux:** Starte `signalgrid` (oder über den Starter im Desktop-Menü).
- **Node.js:** Starte im Terminal `npm start` oder `node dist/cli.js`.

Beim ersten Start wird automatisch eine voreingestellte `feeds.txt` mit bewährten Technik-, Entwickler-, Sicherheits- und Weltnachrichten-Quellen erzeugt.

### Die wichtigsten Aktionen in 10 Sekunden

| Taste | Aktion |
|---|---|
| `j` / `k` oder `↓` / `↑` | In der Liste nach unten / oben navigieren |
| `Enter` oder `o` | Gewählte Meldung im Standard-Webbrowser öffnen (wird als gelesen markiert) |
| `Space` oder `m` | Artikel als gelesen / ungelesen umschalten |
| `u` | Ansicht auf nur ungelesene Meldungen umschalten |
| `w` | Liste nach Relevanz / KI-Score umschalten (erneut drücken = Zeit) |
| `/` | Live-Suche nach Schlagzeilen starten |
| `r` | Alle Feeds sofort aktualisieren |
| `?` | Hilfefenster (Cheat-Sheet) ein- und ausblenden |
| `:q` | SignalGrid beenden |

---

## 2. Bildschirmaufbau & Layout

Der Bildschirm ist in vier logische Bereiche unterteilt:

```
+--------------------------------------------------------------------------------------------------------+
| SIGNALGRID  14:32  [▂▄▆█▅▃]  STORIES: 412  UNREAD: 87  FEEDS: 16/16 ok             [Refreshing...]     |
+----------------------+----------------------------------------------------------+----------------------+
| SOURCES              | STORIES                          [unread] [by AI ▼] 1/87 | INTEL                |
|                      |                                                          |                      |
| ALL             (87) | • 12m  Phoronix      ×4  9.4  Linux 6.14 Released        | Linux 6.14 Released  |
| STARRED          (3) | • 25m  The Register  ×2  8.1  Critical OpenSSL Flaw      |                      |
|                      | • 40m  BBC World     ×3  7.5  Earthquake in Japan        | Phoronix (TECH)      |
| ▼ TECH               |   1h   Hacker News       5.2  Show HN: Mini Database     | 12m ago (14:20)      |
|   Hacker News   (12) |   2h   Ars Technica      4.0  Review: New Laptop         |                      |
|   Phoronix       (8) |                                                          | AI Rating: 9.4/10    |
|   The Register  (15) |                                                          | Typ: Breaking        |
| ▼ SEC                |                                                          |                      |
|   Krebs          (4) |                                                          | Summary:             |
|   BleepingComp   (6) |                                                          | Linus Torvalds hat   |
|                      |                                                          | den neuen Linux-     |
|                      |                                                          | Kernel freigegeben.  |
|                      |                                                          |                      |
|                      |                                                          | ALSO COVERED BY:     |
|                      |                                                          | • The Register       |
|                      |                                                          | • Ars Technica       |
+----------------------+----------------------------------------------------------+----------------------+
| [NORMAL] 14 new stories loaded.                             AI gpt-4o-mini  today in 14.2k  out 1.8k   |
+--------------------------------------------------------------------------------------------------------+
```

### 1. Kopfzeile (Top Strip)
- **Uhrzeit:** Aktuelle Systemzeit.
- **48-Stunden-Sparkline:** Balkendiagramm der Meldungsvolumina der letzten 48 Stunden.
- **Zähler:** Gesamtanzahl der gespeicherten Meldungen (`STORIES`), ungelesene Meldungen (`UNREAD`), Feed-Zustand (`FEEDS`: Anzahl funktionierender Quellen; rote Zahl bei Fehlern).
- **Aktivitätsanzeige:** Signalisiert im rechten Bereich laufende Netzwerkabrufe.

### 2. Quellenbereich (Links: SOURCES)
- Listet alle Kategorien (`TECH`, `DEV`, `SEC`, `WORLD` etc.) und Feeds auf.
- Ganz oben:
  - `ALL`: Zeigt alle Meldungen über alle Feeds hinweg.
  - `STARRED`: Zeigt nur mit einem Stern markierte Favoriten.
  - `LATER`: Zeigt die mit `b` zum späteren Lesen gemerkten Meldungen.
- Jeder Feed besitzt:
  - Einen **Statuspunkt**: Grün (erreichbar), Gelb (wird abgerufen), Rot (HTTP-/Verbindungsfehler).
  - Die Anzahl **ungelesener** Meldungen.
  - Eine **24-Stunden-Sparkline**, die anzeigt, wie aktiv der Feed im Tagesverlauf war.

### 3. Meldungsliste (Mitte: STORIES)
Die Hauptarbeitsliste, extrem platzsparend formatiert:
- **Ungelesen-Punkt / Stern:**
  - Blauer Punkt: Ungelesen.
  - Orangefarbener Punkt: Ungelesen und von mindestens 3 Quellen gleichzeitig gemeldet (Top-Meldung).
  - Gelber Stern: Mit `s` favorisiert.
  - Gelbes `»`: Mit `b` für später gemerkt.
- **AGE (Alter):** Das Alter der Meldung (`5m`, `2h`, `1d`). Wärmekodiert:
  - *Orange*: Brandneu (letzte Minuten).
  - *Gelb / Grün / Blaugrün*: Stufenweiser Übergang über Stunden.
  - *Gedämpftes Grau*: Älter als 24–48 Stunden.
- **SOURCE (Quelle):** Name des Feeds, zur raschen Orientierung farblich individuell kodiert.
- **× (Themenabdeckung / Cross-Source Coverage):** Zeigt an, wie viele unabhängige Feeds über dasselbe Thema berichten (z. B. `×3`). Ab 3 Quellen leuchtet die Zahl auffällig orange.
- **AI (KI-Score):** Nur bei aktiver KI-Bewertung sichtbar. Ganzzahlige Wichtigkeit von 1 bis 10. Werte ab 8 werden orange hervorgehoben.
- **HEADLINE (Schlagzeile):** Gelesene Meldungen werden abgedunkelt dargestellt. Treffer aus deiner Merkwortliste (`@watch`) leuchten leuchtend orange hervor.

Oben rechts über der Liste informiert die Kopfzeile über Filterzustände (`[unread]`, `[filter: ...]`, Sortierung `[by AI ▼]`) sowie die Position in der Liste (`12/140`).

### 4. Detail- und Kontextbereich (Rechts: INTEL)
Wird bei schmalen Fenstern automatisch minimiert und kann mit der Taste `p` jederzeit ein- und ausgeblendet werden:
- Vollständige Schlagzeile und Original-Webadresse.
- Quellendetails, Kategorie, exakter Zeitstempel.
- **Bei aktiver KI:** Wichtigkeitswert, Themen-Kategorie, Inhaltstyp (`breaking`, `analysis`, `roundup`, `sponsored`, `standard`), neutralisierte Zusammenfassung und optimierte Schlagzeile.
- Auszug aus dem Artikel-Teaser (Snippet).
- **ALSO COVERED BY:** Liste aller anderen Feeds, die denselben Sachverhalt berichten.
- **Quellen-Aktivitätsgrafik:** 24-Stunden-Verlauf des jeweiligen Feeds.

### 5. Statuszeile (Unten)
- Zeigt links den aktuellen Modus (`[NORMAL]`, `[SEARCH]` oder `[CMD]`) sowie Statusmeldungen (z. B. „12 new stories“, „link copied“).
- Zeigt rechts (sofern KI aktiv ist) das genutzte Modell, die Anzahl heute bewerteter Stories sowie den kumulierten täglichen Tokenverbrauch (Eingabe, Cache-Trefferquote, Ausgabe).

---

## 3. Tastatursteuerung & Navigation

SignalGrid ist vollständig ohne Maus bedienbar. Tastenkombinationen orientieren sich an gängigen Vim-Konventionen.

### Cursorbewegung

| Tastenkürzel | Funktion |
|---|---|
| `j` oder `↓` | Eine Zeile nach unten bewegen |
| `k` oder `↑` | Eine Zeile nach oben bewegen |
| `<Zahl>j` / `<Zahl>k` | Um die angegebene Anzahl an Zeilen springen (z. B. `5j` = 5 Zeilen abwärts) |
| `gg` oder `Home` | Zum ersten Eintrag der Liste springen |
| `G` oder `End` | Zum letzten Eintrag der Liste springen (bzw. `<Zahl>G` für absolute Zeilennummer) |
| `Ctrl+d` oder `PgDn` | Eine halbe bzw. ganze Seite nach unten blättern |
| `Ctrl+u` oder `PgUp` | Eine halbe bzw. ganze Seite nach oben blättern |
| `n` | Zur nächsten **ungelesenen** Meldung springen |
| `N` | Zur vorherigen **ungelesenen** Meldung springen |

### Fokus & Ansicht wechseln

| Tastenkürzel | Funktion |
|---|---|
| `h` oder `←` | Fokus auf den linken Bereich (**SOURCES**) setzen |
| `l` oder `→` | Fokus auf den mittleren Bereich (**STORIES**) setzen |
| `Tab` | Zwischen SOURCES und STORIES hin- und herschalten |
| `Enter` (im Quellenbereich) | Ausgewählte Kategorie/Feed anwenden und Fokus auf die Meldungen legen |
| `p` | Rechten Detailbereich (**INTEL**) ein- oder ausblenden |
| `Esc` | Hebt stufenweise Filter auf: 1. Suchfilter leeren -> 2. „Nur Ungelesen“ ausschalten -> 3. Fokus auf Meldungen |

### Artikel verarbeiten

| Tastenkürzel | Funktion |
|---|---|
| `Enter` oder `o` | Artikel im Standardbrowser öffnen und automatisch als gelesen markieren |
| `Space` oder `m` | Gelesen-Status der aktuellen Meldung umschalten (Toggle Read) |
| `M` | **Alle** aktuell in der Liste sichtbaren Meldungen als gelesen markieren |
| `s` | Stern (Favorit) setzen oder entfernen |
| `S` | Umschalten zwischen allen Meldungen und der Favoritenansicht (`STARRED`) |
| `b` | Für später lesen merken oder entfernen |
| `B` | Umschalten zwischen allen Meldungen und der Später-Ansicht (`LATER`) |
| `u` | Filter „Nur Ungelesene anzeigen“ ein- oder ausschalten |
| `y` | URL des gewählten Artikels in die Zwischenablage kopieren |

### Aktualisierung & Darstellung

| Tastenkürzel | Funktion |
|---|---|
| `r` oder `Ctrl+L` | Alle Feeds sofort neu abrufen |
| `R` | Nur die Feeds der aktuell ausgewählten Kategorie bzw. Quelle aktualisieren |
| `+` oder `=` | Schriftgröße vergrößern (Windows / Linux) |
| `-` | Schriftgröße verkleinern (Windows / Linux) |
| `?` oder `F1` | Hilfe-Overlay (Cheat-Sheet) anzeigen |

---

## 4. Mausbedienung

Obwohl für Tastatur optimiert, bietet SignalGrid vollen Maussupport:
- **Klick auf Feed/Kategorie (links):** Filtert die Meldungsliste sofort auf diese Quelle.
- **Klick auf Meldung (Mitte):** Wählt die Meldung aus und aktualisiert das INTEL-Panel.
- **Doppelklick auf Meldung:** Öffnet den Artikel direkt im Standardbrowser.
- **Klick auf Spaltentitel (AGE, SOURCE, ×, AI, HEADLINE):** Sortiert die Liste nach dieser Spalte; wiederholter Klick kehrt die Reihenfolge um.
- **Mausrad:** Scrollt durch die Liste (je nachdem, ob sich der Mauszeiger links oder in der Mitte befindet).
- **`Ctrl + Mausrad`:** Ändert stufenlos die Schriftgröße.

---

## 5. Sortierung & Relevanz-Erkennung

SignalGrid unterstützt sowohl manuelle Spaltensortierung als auch intelligente Relevanz-Rankings.

### Schnelle Spaltensortierung

Durch Drücken der folgenden Tasten (oder Klick auf den Spaltenkopf) wird die Liste sortiert. Erneutes Drücken kehrt die Richtung um (gekennzeichnet durch Pfeile `▲` und `▼`):

| Taste | Spalte | Standard-Richtung |
|---|---|---|
| `a` | **AGE** | Neueste Meldungen zuerst |
| `f` | **SOURCE** | Quellen alphabetisch (A–Z) |
| `x` | **COVERAGE (×)** | Höchste Themenabdeckung zuerst |
| `i` | **AI** | Höchste KI-Bewertung zuerst |
| `t` | **HEADLINE** | Schlagzeilentext alphabetisch (A–Z) |

### Relevanz-Modus ("Hot Sort") per `w`

Mit der Taste `w` (oder dem Befehl `:sort hot`) wechselst du zwischen chronologischer Sortierung und Relevanz-Sortierung:
- **Ohne KI:** Meldungen werden nach Themenabdeckung (`×N`, wie viele Quellen dasselbe melden) gewichtet, mit dem Alter abgeschwächt (nach 27 Stunden nur noch ein Viertel), sodass neue Meldungen bevorzugt werden.
- **Mit aktiver KI:** Verwendet den berechneten internen Relevanz-Score (`effScore`).

#### Wie die Relevanz berechnet wird

Der interne Score setzt sich zusammen aus:
1. **Basis:** KI-Bewertung von 1.00 bis 10.00.
2. **Themenabdeckung (Coverage):** Bis zu +2 Bonuspunkte, wenn mehrere Feeds über dasselbe Ereignis berichten.
3. **Inhaltstyp:** +1 Punkt für Eilmeldungen (`breaking`) und fundierte Analysen (`analysis`).
   *(Hinweis: Coverage- und Inhaltstyp-Bonus sind zusammen auf maximal +2 Punkte gedeckelt).*
4. **Frische:** +1 Punkt für brandneue Meldungen, sinkt gleichmäßig auf -2 Punkte bei 48 Stunden (0 bei 16 Stunden). Zählt außerhalb des Deckels und wird also nicht mehr von anderen Boni geschluckt. Zeitlose Artikel behalten den Bonus, bekommen aber keinen Abzug.
5. **Roundups / Sammelthreads:** Automatisch auf maximal 5 Punkte begrenzt.
6. **Deterministisches Tie-Breaking:** Bei identischem Score entscheidet die Anzahl der Quellen, dann der jüngere Zeitstempel, dann die URL. Gleichstände und unruhige Listen werden so verhindert.

---

## 6. Befehlszeile (Command Mode)

Drücke im Normalmodus `:`, um die Befehlszeile am unteren Bildschirmrand zu öffnen. Bestätige mit `Enter`, brich mit `Esc` ab.

### Feed-Verwaltung

- `:add <URL> [KATEGORIE] [Name]`
  Fügt einen neuen RSS- oder Atom-Feed hinzu.
  - *Beispiel:* `:add https://www.heise.de/rss/heise-atom.xml TECH Heise Online`
  - Fehlt die Kategorie, wird `MISC` genutzt.
  - Fehlt der Name, wird die Domain der URL als Name gewählt.
  - Tracking-Parameter (z. B. `utm_source`) werden automatisch aus der URL entfernt.
  - Maximal 64 Feeds werden unterstützt.
- `:del`
  Entfernt den aktuell im linken Quellenbereich ausgewählten Feed nach Bestätigung.

### Navigation & Aktionen

- `:read`
  Markiert alle aktuell in der Liste sichtbaren Artikel als gelesen.
- `:refresh` oder `:r`
  Stößt sofortige Aktualisierung aller Feeds an.
- `:watch <wort1> [wort2 ...]`
  Setzt Schlüsselwörter für die Highlight-Funktion (leuchten orange in der Liste).
  - *Beispiel:* `:watch rust linux cve security`
- `:font [Name] <Größe>`
  Ändert Schriftart und Schriftgröße in Punkten (8–40).
  - *Beispiel:* `:font Cascadia Mono 12` oder `:font 11`
- `:theme [Name]`
  Farbthema: `signalgrid` (Standard, die bisherigen Farben) oder eines der FeedMatrix-Themen `blue-dark`, `violet-dark`, `teal-dark`, `grass-dark`, `amber-dark`, `blue-light`, `violet-light`, `teal-light`, `grass-light`, `amber-light`. Ohne Namen zeigt es die Liste. Wird als `@theme` in `feeds.txt` gespeichert.
- `:dense normal|light`
  `normal` = die bisherige Zeilenhöhe, `light` = mehr Weißraum (Zeilen 15 % höher, INTEL-Text weiter eingerückt). Wird als `@dense` in `feeds.txt` gespeichert.
- `:interval <Sekunden>`
  Legt das automatische Hintergrund-Abrufintervall fest (60 bis 86.400 Sekunden).
  - *Beispiel:* `:interval 900` (alle 15 Minuten)
- `:sort [hot|time|age|source|cover|ai|title]`
  Sortiert nach der angegebenen Eigenschaft. `:sort time` stellt die zeitliche Standardansicht wieder her.
- `:help`
  Öffnet das Hilfefenster.
- `:q`, `:quit` oder `:exit`
  Beendet SignalGrid sauber (speichert Cache und Konfiguration).

---

## 7. Suche, Filter & Ignore-Listen

### Live-Suche (`/` oder `Ctrl+F`)

1. Drücke `/`. Am unteren Rand erscheint die Suchzeile.
2. Tippe deinen Suchbegriff ein. Die Liste filtert die Schlagzeilen in Echtzeit während des Tippens.
3. **`Enter`:** Übernimmt den Suchfilter und kehrt in die Liste zurück.
4. **`Esc`:** Bricht die Suche ab und stellt die ungefilterte Liste wieder her.

### Ignore-Listen (Noise & Clickbait unterdrücken)

SignalGrid filtert unerwünschte Themen bereits vor der Anzeige (und vor dem Senden an eine KI) heraus:

- `:ignore <Wort>`
  Blendet alle Schlagzeilen aus, die diesen Begriff enthalten (Groß-/Kleinschreibung egal).
  - *Beispiel:* `:ignore kryptowährung sponsoren`
- `:ignore /<Regulärer Ausdruck>/`
  Nutzt vollständige Regular Expressions für komplexe Muster.
  - *Beispiel:* `:ignore /^Show HN:/`
  - *Beispiel:* `:ignore /\b(bitcoin|crypto|nft)\b/`
- `:unignore <Eintrag>`
  Entfernt einen Begriff oder Regex aus der Ausschlussliste.
- `:ignore` (ohne Parameter)
  Gibt alle aktuell aktiven Ignore-Regeln in der Statuszeile aus.

---

## 8. KI-gestützte Bewertung (Optional)

SignalGrid enthält eine optionale Schnittstelle zu modernen Sprachmodellen. Standardmäßig ist die KI **deaktiviert** (`@ai off`), sodass keinerlei Daten dein System verlassen.

### Wie die KI arbeitet
- **Gebündelte Anfragen:** Unbewertete Meldungen werden bei jedem Refresh zu einem einzigen kompakten Request zusammengefasst (`id|quelle|alter|titel|teaser`). Quellennamen werden gekürzt, Teaser auf 200 Zeichen beschnitten.
- **Strikte JSON-Antwort:** Das Modell liefert Relevanz-Score (1–10), Kategorie, eine prägnante 1-Zeilen-Zusammenfassung, eine sachliche Schlagzeile, Ereignis-Referenzen zur Bündelung und den Inhaltstyp.
- **Cache:** Jede Meldung wird nur ein einziges Mal bewertet; Ergebnisse werden in `.cache.tsv` dauerhaft vorgehalten.
- **Werbe-Erkennung:** Erkannte Werbebeiträge ("Anzeige:", "[Werbung]") werden rein lokal herausgefiltert – ohne Token-Kosten.

### Befehle für die KI

| Befehl | Beschreibung |
|---|---|
| `:ai on` / `:ai off` | KI-Bewertung aktivieren oder deaktivieren |
| `:ai status` | Zeigt Anbieter, Modell, Endpunkt und evtl. Verbindungsprobleme |
| `:ai key <Key>` | Hinterlegt den API-Schlüssel (wird in `feeds.txt` gespeichert) |
| `:ai model <Name>` | Wählt das Modell (z. B. `gpt-4o-mini`, `claude-haiku-5-5`) |
| `:ai url <URL>` | Ändert den Endpunkt (z. B. für lokale Server) |
| `:ai api openai\|anthropic` | Schaltet das API-Format um |
| `:ai min <1-10>` | Versteckt Meldungen mit KI-Score unter diesem Wert (z. B. `:ai min 6`) |
| `:ai rerate` | Sendet die neueste Charge an Meldungen erneut zur Bewertung |

### Konfiguration verschiedener KI-Anbieter in `feeds.txt`

Die sicherste Methode zur Hinterlegung des API-Keys ist eine Umgebungsvariable über `@aikeyenv`, damit dein Key niemals in Klartextdateien steht.

#### 1. OpenAI
```text
@ai on
@aiapi openai
@aiurl https://api.openai.com/v1
@aimodel gpt-4o-mini
@aikeyenv OPENAI_API_KEY
```

#### 2. Anthropic (Claude)
```text
@ai on
@aiapi anthropic
@aiurl https://api.anthropic.com/v1
@aimodel claude-haiku-5-5
@aikeyenv ANTHROPIC_API_KEY
```

#### 3. Lokales Ollama (Kostenlos & 100 % Privat)
Voraussetzung: Ollama läuft lokal (`ollama run llama3.1`).
```text
@ai on
@aiapi openai
@aiurl http://localhost:11434/v1
@aimodel llama3.1
@aikey none
@aijson object
```

#### 4. Groq (Extrem schnell)
```text
@ai on
@aiapi openai
@aiurl https://api.groq.com/openai/v1
@aimodel llama-3.3-70b-versatile
@aikeyenv GROQ_API_KEY
@aijson object
```

#### 5. Google Gemini (über OpenAI-kompatiblen Endpunkt)
```text
@ai on
@aiapi openai
@aiurl https://generativelanguage.googleapis.com/v1beta/openai
@aimodel gemini-2.0-flash
@aikeyenv GEMINI_API_KEY
@aijson object
```

#### Feineinstellungen für die KI (`feeds.txt`)
- `@aiinterests <Themen>`: Teilt dem Modell deine Spezialinteressen mit (z. B. `@aiinterests Linux, Kernel, IT-Security, Embedded, Open Source`), um passendere Scores zu erzielen.
- `@aiminscore <1-10>`: Blendet Meldungen unterhalb dieser Relevanzschwelle dauerhaft aus.
- `@aitextlang original|English|German`: Sprache der generierten Zusammenfassungen (Standard: `original`).
- `@aikeywords on|off`: Generiert englische Schlagwörter zur automatischen Erkennung identischer Themen über verschiedene Sprachen hinweg.
- `@aibatch <Zahl>`: Maximale Anzahl Meldungen pro Abfrage (Standard: 40).
- `@aiage <Stunden>`: Ältere Meldungen werden nicht mehr bewertet (Standard: 36h).

---

## 9. Anbindung an den Feeddaemon

SignalGrid kann entweder Feeds selbstständig über das Netzwerk abrufen oder sich an einen Hintergrund-Dienst (**Feeddaemon**) anbinden.

### Vorteile des Daemons
- Kontinuierlicher Abruf auch bei geschlossenem SignalGrid.
- Keine doppelten Downloads bei mehreren parallelen Readern.
- Geringere Systemlast.

### Externe Daemon-Verbindung (z. B. auf Linux-Server)
Erstelle auf dem Server ein Token (`feeddaemon token create signalgrid`) und trage in SignalGrid ein:
```text
:daemon remote https://mein-server:8765 meinGeheimesToken
```
*(Für selbstsignierte TLS-Zertifikate kann das Schlüsselwort `insecure` angehängt werden).*

Mit `:daemon test` überprüfst du die Erreichbarkeit. Ein Neustart übernimmt die Einstellung.
Mit `:daemon local` bzw. `:daemon never` kehrst du zum integrierten Direktabruf zurück.

---

## 10. Konfigurationsdatei `feeds.txt`

Alle Einstellungen und Feed-Listen werden in der lesbaren Textdatei `feeds.txt` verwaltet. Sie kann mit jedem Texteditor bearbeitet werden, während SignalGrid geschlossen ist.

### Strukturbeispiel

```text
# SignalGrid Konfiguration
@interval 600
@font Cascadia Mono 11
@watch linux rust security cve zero-day
@ignore /sponsor/
@ignore Werbebeitrag

# Optionale KI-Konfiguration
@ai on
@aiapi openai
@aiurl https://api.openai.com/v1
@aimodel gpt-4o-mini
@aikeyenv OPENAI_API_KEY
@aiinterests Rust, Systems Programming, Security

# Feed-Liste: KATEGORIE | NAME | URL
TECH | Hacker News      | https://news.ycombinator.com/rss
TECH | Ars Technica     | https://feeds.arstechnica.com/arstechnica/index
DEV  | Rust Blog        | https://blog.rust-lang.org/feed.xml
SEC  | BleepingComputer | https://www.bleepingcomputer.com/feed/
SEC  | Krebs on Security| https://krebsonsecurity.com/feed/
WORLD| BBC World        | https://feeds.bbci.co.uk/news/world/rss.xml
```

---

## 11. Dateien, Pfade & Befehlszeilenparameter

### Dateispeicherorte

- **Windows:** Liegen direkt im Verzeichnis der ausführbaren Datei `signalgrid.exe` (portabel):
  - `feeds.txt`: Feeds und Konfigurationsparameter.
  - `.cache.tsv`: Gespeicherte Meldungen, Gelesen-Status, Sterne und KI-Ratings.
  - `.ai-usage.txt`: Statistik des heutigen KI-Tokenverbrauchs.
  - `.daemon-feeds.txt`: Stand des Feeddaemon-Abgleichs.
- **Linux:** Liegen im XDG-Konfigurationsordner:
  - `$XDG_CONFIG_HOME/signalgrid/` (Standard: `~/.config/signalgrid/`)
- **Node.js:** Liegen in `%APPDATA%\SignalGrid` (Windows) bzw. `~/.config/signalgrid` (Linux/macOS) oder im Pfad `$SIGNALGRID_HOME`.

### Befehlszeilenparameter (CLI Flags)

Beim Starten von SignalGrid können im Terminal folgende Optionen übergeben werden:

| Option | Plattform | Beschreibung |
|---|---|---|
| `--offline` | Alle | Kein Netzwerkverkehr; arbeitet rein auf dem lokalen Cache |
| `--min-ai <N>` | Alle | Blendet für diese Sitzung alle Meldungen mit KI-Score < N aus (0–10) |
| `--synth <N>` | Alle | Erzeugt N künstliche Test-Meldungen (zum Benchmarken; wird nicht gespeichert) |
| `--timing` | Win / Linux | Schreibt Frame- und Render-Laufzeiten nach `timing.txt` |
| `--gpu` | Windows | Nutzt Direct2D Hardware-Rendering anstelle des schnellen Software-Rasterizers |
| `--no-mouse` | Node.js | Schaltet die Terminal-Mausunterstützung ab |

---

## 12. Häufige Fragen & Fehlerbehebung (FAQ)

### 1. Nach einem Klick auf eine Schlagzeile öffnet sich der falsche Browser
SignalGrid ruft die URL über den im Betriebssystem registrierten Standard-Webbrowser auf. Ändere deinen Standardbrowser in den Windows- bzw. Desktop-Einstellungen. Mit der Taste `y` kannst du die URL jederzeit kopieren.

### 2. In der Statuszeile steht: „AI: no key - local ranking“
Die KI ist mit `@ai on` eingeschaltet, aber es wurde kein API-Key gefunden. Setze entweder die Umgebungsvariable (z. B. `OPENAI_API_KEY`) oder trage den Key mit `:ai key <dein-key>` ein.

### 3. Fehlermeldung „feed limit (64) reached“
SignalGrid ist auf maximale Reaktionsgeschwindigkeit und dichte Übersicht ausgelegt und limitiert die Anzahl Feeds auf 64 Quellen. Entferne weniger wichtige Quellen mit `:del` oder bearbeite `feeds.txt`.

### 4. Ein Feed zeigt einen roten Statuspunkt
Ein roter Punkt signalisiert, dass der Feed beim Abruf einen HTTP-Fehlercode (z. B. 404 Not Found, 403 Forbidden) lieferte oder die URL nicht erreichbar war. Überprüfe die URL in `feeds.txt`.

### 5. Wie kann ich die Schriftart zurücksetzen?
Tippe `:font Consolas 11` (oder die gewünschte Systemschrift) in die Befehlszeile ein oder bearbeite die Zeile `@font` in `feeds.txt`.
