# Newsboard – Benutzerhandbuch / User Manual

*Minimalistischer, scrollfreier RSS/Atom-Nachrichten-Ticker für den Windows-Desktop*  
*Minimalist, scroll-free RSS/Atom news ticker for the Windows desktop*

---

## Inhaltsverzeichnis / Table of Contents

- [Teil 1: Deutsch (German)](#teil-1-deutsch-german)
  - [1. Einführung & Konzept](#1-einführung--konzept)
  - [2. Installation & Erste Schritte](#2-installation--erste-schritte)
  - [3. Maus- & Tastatur-Bedienung](#3-maus--tastatur-bedienung)
  - [4. Kontextmenü (Rechtsklick)](#4-kontextmenü-rechtsklick)
  - [5. Das Einstellungsfenster (Zahnrad-Symbol)](#5-das-einstellungsfenster-zahnrad-symbol)
    - [5.1 Feeds](#51-feeds)
    - [5.2 KI & Bewertung](#52-ki--bewertung)
    - [5.3 Kategorien](#53-kategorien)
    - [5.4 FeedDaemon (Netzwerk- & Mehrbenutzerbetrieb)](#54-feeddaemon-netzwerk--mehrbenutzerbetrieb)
    - [5.5 System & Netzwerk](#55-system--netzwerk)
  - [6. Erweiterte Einstellungen](#6-erweiterte-einstellungen)
- [Part 2: English](#part-2-english)
  - [1. Introduction & Overview](#1-introduction--overview)
  - [2. Installation & Quick Start](#2-installation--quick-start)
  - [3. Mouse & Keyboard Interaction](#3-mouse--keyboard-interaction)
  - [4. Context Menu Actions (Right-Click)](#4-context-menu-actions-right-click)
  - [5. Settings Dialog (Gear Icon)](#5-settings-dialog-gear-icon)
    - [5.1 Feeds](#51-feeds-1)
    - [5.2 AI & Rating](#52-ai--rating)
    - [5.3 Categories](#53-categories-1)
    - [5.4 FeedDaemon](#54-feeddaemon-1)
    - [5.5 System & Network](#55-system--network)
  - [6. Advanced Settings](#6-advanced-settings)

---

# Teil 1: Deutsch (German)

## 1. Einführung & Konzept

**Newsboard** ist ein minimalistischer, scrollfreier RSS/Atom-Nachrichten-Ticker für den Windows-Desktop. Konzipiert nach dem Prinzip der „Calm Technology“, bringt Newsboard die Ruhe einer gut kuratierten Tageszeitung zurück auf Ihren Desktop.

Klassische Feed-Reader bombardieren Nutzer oft mit Hunderten ungelesenen Artikeln, kilometerlangen Timelines und ständigem Lesestress. Newsboard wählt den Gegenentwurf:

* **Titelstory („Hero Story“):** Die wichtigste Meldung wird ganz oben visuell hervorgehoben – inklusive Artikelbild, Anreißertext (Teaser), Quelle und Zeitstempel. Bei aktiver KI-Bewertung begründet die KI auf Wunsch kurz ihre Auswahl (*„Warum: …“*).
* **Kompakte Meldungszeilen:** Unter der Titelstory werden 5 bis 7 ausgewählte Schlagzeilen angezeigt – übersichtlich, ruhig und ohne Scrollbalken.
* **Themen-Reiter (Tabs):** Über Kategorien-Reiter („Alle“, „Sonstiges“ sowie Ihre konfigurierten Themen) schalten Sie blitzschnell zwischen Ressorts um.
* **Native Win32-Technologie:** Kein ressourcenhungriges Electron oder Chromium. Newsboard ist eine kompakte, native C/Nim-Anwendung (unter 2 MB), gerendert über hardwarebeschleunigtes Direct2D und DirectWrite mit modernem Frosted-Glass-Design (Acryl/Mica).

---

## 2. Installation & Erste Schritte

Newsboard ist eine portable Anwendung und erfordert keine Windows-Installation:

1. Platzieren Sie `newsboard.exe` in einem beliebigen Ordner (z. B. `C:\Tools\Newsboard\`).
2. Starten Sie `newsboard.exe`.
3. Beim ersten Start werden automatisch Standard-Feeds geladen und die Benutzerdaten im Windows-Profil angelegt:
   ```text
   %APPDATA%\newsboard\
   ├── feeds.json        # Ihre Feed-Abonnements und Kategorien
   ├── settings.json     # Programmeinstellungen & Fensterposition
   ├── articles.json     # Gecachte Artikel
   └── feeds.db          # Lokale Datenbank (bei Daemon-Nutzung)
   ```

---

## 3. Maus- & Tastatur-Bedienung

| Aktion | Geste / Taste | Beschreibung |
|---|---|---|
| **Artikel öffnen** | Linksklick auf Titel/Zeile | Öffnet den Artikel im Standard-Webbrowser. |
| **Vorschau ansehen** | Mauszeiger über Zeile halten | Zeigt nach kurzem Verweilen einen Tooltip mit dem vollen Teasertext. |
| **Fenster verschieben** | Linksklick & Ziehen an Rändern | Ziehen an der oberen Randleiste oder freien Fensterzonen. |
| **Überall verschieben** | Linke Maustaste gedrückt halten (500 ms) | Ein langer Mausklick an **beliebiger** Stelle wechselt in den Verschiebe-Modus (`IDC_SIZEALL`). |
| **Fenstergröße ändern** | Am Fensterrand ziehen | Stufenlos an den Ecken und Rändern vergrößern oder verkleinern. |
| **Transparenz anpassen** | `Strg` + Mausrad | Ändert die Deckkraft/Transparenz des Fensters stufenlos live auf dem Desktop. |
| **Reiter wechseln** | Klick auf einen Tab | Schaltet die Kategorie um (mit sanfter Einblend-Animation). |
| **Kontextmenü öffnen** | Rechtsklick | Öffnet das Aktionsmenü (artikelbezogen oder allgemein). |
| **Einstellungen öffnen** | Klick auf Zahnrad-Symbol | Öffnet das Hauptfenster für Einstellungen. |

---

## 4. Kontextmenü (Rechtsklick)

Ein Klick mit der rechten Maustaste öffnet je nach Klickposition spezifische Aktionen:

### Bei Rechtsklick auf einen Artikel:
* **Merken – mehr davon:** Trainiert die KI, künftig ähnliche Themen höher zu bewerten (+Score).
* **Ausblenden – weniger davon:** Blendet den Artikel aus und trainiert die KI, ähnliche Themen herabzustufen (-Score).
* **Link kopieren:** Kopiert die Ziel-URL des Artikels in die Windows-Zwischenablage.

### Allgemeine Menüpunkte:
* **Jetzt aktualisieren:** Startet den sofortigen Neuabruf aller aktiven Feeds.
* **Immer im Vordergrund:** Heftet das Fenster an, sodass es über anderen Anwendungsfenstern schwebt.
* **Einstellungen…:** Öffnet das Einstellungsfenster.
* **feeds.json öffnen:** Öffnet die Feed-Konfiguration direkt in *Notepad*.
* **settings.json öffnen:** Öffnet die Programmeinstellungen in *Notepad*.
* **Schließen:** Beendet Newsboard (bzw. minimiert in den Infobereich).

### Windows-Infobereich (System Tray):
* **Linksklick auf das Icon:** Stellt das minimierte Fenster wieder her.
* **Rechtsklick auf das Icon:** Zeigt ein Kurzmenü mit **Öffnen** und **Beenden**.

---

## 5. Das Einstellungsfenster (Zahnrad-Symbol)

Das Einstellungsfenster ist in fünf Hauptbereiche unterteilt:

### 5.1 Feeds
* **Feed-Liste:** Übersicht aller aktiven/inaktiven Feeds mit Name, Kategorie, URL, Abrufintervall und Gewichtung.
* **Hinzufügen:** Geben Sie eine URL ein und klicken Sie auf **Hinzufügen**. Newsboard validiert den Feed sofort live im Netz.
* **Abruf alle (Min.):** Individuelles Abrufintervall (`0` = Standard-Intervall des Programms).
* **Gewichtung:** Priorisiert Feeds bei der Artikelauswahl relativ zueinander.
* **OPML importieren / exportieren:** Tauschen Sie Feeds problemlos mit anderen RSS-Readern aus.

### 5.2 KI & Bewertung
* **Anbieter:**
  * *Keine KI:* Klassischer Feed-Reader; Sortierung erfolgt nach Datum und Feed-Gewichtung.
  * *OpenAI:* Offizieller OpenAI-Endpunkt (`https://api.openai.com/v1`).
  * *OpenAI-kompatibel (eigene URL):* Eigene Endpunkte für lokale LLMs (z. B. Ollama, LM Studio, vLLM, LocalAI).
* **API-Key:** Ihr API-Schlüssel. Kann leer gelassen werden, wenn die Systemumgebungsvariable `OPENAI_API_KEY` gesetzt ist. Das Auge-Symbol blendet den Schlüssel zur Kontrolle ein/aus.
* **Modell:** Vorgeschlagene Modelle (z. B. `gpt-4o-mini`, `gpt-4.1-mini`, `gpt-4.1-nano`, `gpt-4o`) oder freie Eingabe.
* **Interessen:** Freitext-Beschreibung Ihrer Lieblingsthemen (z. B. *„Klimaschutz, Energiewende, Raumfahrt, Open Source“*). Treffer erhalten einen Bonus.
* **Mindest-Score:** Schwellenwert von `0` bis `10` (`0` = alle Artikel anzeigen, höhere Werte filtern Nebensächliches aus).
* **Meine Klicks berücksichtigen:** Die KI lernt dynamisch aus Artikeln, die Sie anklicken oder merken.
* **Verbindung testen:** Sendet zwei Testartikel an das gewählte Modell zur Verifikation.

### 5.3 Kategorien
* **Bevorzugte Kategorien:** Eine pro Zeile. Diese Reiter erscheinen immer zuerst und erhalten einen Relevanz-Bonus (+1). Maximal 8 Reiter werden gleichzeitig dargestellt.
* **Seltener anzeigen:** Eine pro Zeile. Kategorien, die seltener erscheinen sollen (-1 Score).
* **Ausschließen:** Eine pro Zeile. Themen oder Reizwörter (z. B. *„Sport“*, *„Fußball“*, *„Promis“*). Passende Meldungen werden komplett verborgen und erst gar nicht an die KI übermittelt (Token-Ersparnis).

### 5.4 FeedDaemon (Netzwerk- & Mehrbenutzerbetrieb)
* **Lokalen FeedDaemon verwenden:** Erkennt automatisch einen auf dem System laufenden Hintergrunddienst (`feeddaemon`), der Feeds zentral abruft.
* **Mit externem FeedDaemon verbinden:**
  * *Adresse:* z. B. `http://server:8765` oder gesicherte HTTPS-Verbindung.
  * *Token / Zugang anfragen…:* Startet ein Pairing. Auf dem Server erscheint eine Anfrage mit Bestätigungscode (`feeddaemonctl`), woraufhin der Token automatisch hinterlegt wird.
  * *Zertifikatsfehler ignorieren:* Erlaubt selbstsignierte SSL/TLS-Zertifikate im lokalen Netz.

### 5.5 System & Netzwerk
* **Mit Windows starten:** Registriert Newsboard im Autostart des aktuellen Benutzers.
* **Konfiguration exportieren / importieren:** Sichert Einstellungen in eine `.json`-Datei. Passwörter und API-Keys bleiben über Windows DPAPI geschützt.
* **Debug:** Zeigt Diagnoseinformationen, Feed-Zustände, Token-Verbrauch und System-Logs.
* **Netzwerk & Abruf:**
  * *User-Agent:* Benutzerdefinierter HTTP-Header für Anfragen.
  * *HTTP-Proxy:* `host:port` (bleibt leer, um Systemeinstellungen zu nutzen).
  * *Parallele Abrufe:* 1 bis 16 gleichzeitige Verbindungen.
  * *Feed-Timeout:* Timeout pro Anfrage in Sekunden (3 bis 120 Sek.).

---

## 6. Erweiterte Einstellungen

Erreichbar über die Schaltfläche **Erweiterte Einstellungen…** links unten im Einstellungsfenster:

1. **Analyse:**
   * *Begründung zum Score anfordern:* Lässt das Modell begründen, warum eine Meldung die Titelstory wurde (erscheint als *„Warum: …“*).
   * *Alle Meldungen neu bewerten:* Startet eine sofortige Neubewertung aller aktuellen Meldungen mit den aktuellen Kriterien.
2. **Gelerntes:**
   * Übersicht über erlernte Präferenzen (*„Mehr davon“* / *„Weniger davon“*).
   * Schaltflächen für *Klick-Verlauf löschen* und *Gelernte Themen zurücksetzen*.
3. **Darstellung:**
   * *Farbschema:* Dunkel, Hell oder Automatisch (folgt dem Windows-Design).
   * *Sprache:* Automatisch (Systemsprache), Deutsch oder Englisch.
   * *Deckkraft (Transparenz):* Schieberegler für das Hauptfenster.
4. **Stellschrauben (Tuning):**
   * *Hauptmeldung höchstens (Std. alt):* Maximales Alter für die Titelstory (1–336 Std.).
   * *Hauptmeldung bleibt mindestens (Std.):* Verweildauer einer Story, bevor sie von normalwertigen News verdrängt werden kann (0–24 Std.).
   * *Eilmeldungs-Wertung, die sie ablöst:* Score (1–10), ab dem eine Eilmeldung die aktuelle Titelstory sofort ablöst.
   * *Altersabzug pro Stunde (1/100 Punkt):* Kontinuierliche Abwertung älterer Meldungen.
   * *Zeilen unter der Hauptmeldung:* 5 bis 7 Zeilen.
   * *KI-Tuning:* Maximales Alter für KI-Bewertung, Meldungen pro Batch (1–100) und maximale Teaser-Zeichenanzahl (0–800).

---
---

# Part 2: English

## 1. Introduction & Overview

**Newsboard** is a minimalist, scroll-free RSS/Atom news ticker designed specifically for the Windows desktop. Built around the principles of "Calm Technology", Newsboard recreates the focused experience of a well-edited daily newspaper right on your desktop.

Traditional feed readers often overwhelm readers with hundreds of unread articles, endless timelines, and reading fatigue. Newsboard takes a deliberate counter-approach:

* **Hero Story:** The most significant news item is prominently highlighted at the top with an image, teaser snippet, source name, and timestamp. When AI ranking is active, it can optionally display a concise rationale (*"Why: ..."*).
* **Compact Headline Rows:** 5 to 7 curated news rows are displayed beneath the hero story—clean, readable, and without endless scrolling.
* **Category Tabs:** Fast switching between news sections ("All", "Other", and custom categories).
* **Native Windows Win32 Engine:** Free of heavy Electron or Chromium runtimes. Newsboard is a lean native C/Nim binary (< 2 MB) rendered via hardware-accelerated Direct2D and DirectWrite with a modern Frosted Glass (Acrylic/Mica) appearance.

---

## 2. Installation & Quick Start

Newsboard is completely portable and requires no installer:

1. Place `newsboard.exe` in any folder of your choice (e.g., `C:\Tools\Newsboard\`).
2. Run `newsboard.exe`.
3. On first launch, default sample feeds are initialized and user data files are created in your application data directory:
   ```text
   %APPDATA%\newsboard\
   ├── feeds.json        # Subscribed feeds and categories
   ├── settings.json     # Configuration and window geometry
   ├── articles.json     # Cached articles
   └── feeds.db          # Local database (when running with FeedDaemon)
   ```

---

## 3. Mouse & Keyboard Interaction

| Action | Gesture / Key | Description |
|---|---|---|
| **Open Article** | Left-click headline/row | Opens the story in your default web browser. |
| **Inspect Preview** | Hover over headline row | Displays a tooltip with the complete teaser summary after a short pause. |
| **Move Window** | Click and drag margins | Drag from the header area, borders, or empty padding. |
| **Universal Drag** | Press & hold left mouse button (500 ms) | Holding down anywhere on the board converts the cursor to move mode (`IDC_SIZEALL`). |
| **Resize Window** | Drag borders or corners | Resize fluidly via standard Windows sizing edges. |
| **Adjust Opacity** | `Ctrl` + Mouse Wheel | Interactively changes window transparency/opacity directly on the desktop. |
| **Switch Tabs** | Left-click a category tab | Switches topic category with a smooth headline fade-in. |
| **Context Menu** | Right-click | Opens context options (article-specific or general board actions). |
| **Open Settings** | Left-click Gear icon | Opens the main Settings dialog. |

---

## 4. Context Menu Actions (Right-Click)

Right-clicking displays a menu tailored to the cursor position:

### Right-clicking an article:
* **Save – more like this:** Bookmarks the story and trains the AI to prioritize similar topics (+score).
* **Hide – less like this:** Removes the story and instructs the AI to penalize similar topics (-score).
* **Copy Link:** Copies the article's target URL to the Windows clipboard.

### General menu items:
* **Refresh now:** Immediately checks and updates all active feeds.
* **Always on top:** Toggles the topmost window pin so Newsboard floats over other applications.
* **Settings…:** Opens the main configuration dialog.
* **Open feeds.json:** Opens the raw feed configuration in *Notepad*.
* **Open settings.json:** Opens the raw settings configuration in *Notepad*.
* **Close:** Closes or minimizes Newsboard.

### System Notification Area (Tray Icon):
* **Left-click tray icon:** Restores the board window.
* **Right-click tray icon:** Opens a mini-menu with **Open** and **Quit**.

---

## 5. Settings Dialog (Gear Icon)

The Settings dialog contains five primary tabs:

### 5.1 Feeds
* **Feed List:** View and manage feed subscriptions with names, categories, URLs, intervals, and weights.
* **Add:** Paste an RSS/Atom URL and click **Add**; Newsboard validates the feed connection immediately.
* **Refresh every (min):** Custom polling interval (`0` uses the default global interval).
* **Weight:** Multiplier for relative source ranking.
* **Import OPML… / Export OPML…:** Easily import or backup feeds to standard OPML files.

### 5.2 AI & Rating
* **Provider:**
  * *No AI:* Standard chronological/weight-based feed reader.
  * *OpenAI:* Standard OpenAI cloud API (`https://api.openai.com/v1`).
  * *OpenAI-compatible (own URL):* Custom HTTP/HTTPS endpoint for local or private LLMs (Ollama, LM Studio, vLLM, LocalAI).
* **API Key:** Your model API key (or leave empty to fall back to the `OPENAI_API_KEY` environment variable). Toggle the eye icon to inspect or obscure the key.
* **Model:** Choose from presets (`gpt-4o-mini`, `gpt-4.1-mini`, `gpt-4.1-nano`, etc.) or type any model identifier.
* **Interests:** Natural language description of your topics of interest (e.g., *"clean energy, space exploration, open source"*). Matches receive a score boost.
* **Minimum Score:** Filter threshold from `0` to `10` (`0` displays all news; higher values filter out low-relevance stories).
* **Take my clicks into account:** Dynamically refines interest weights based on stories you read or save.
* **Test connection:** Tests communication and scoring with sample articles.

### 5.3 Categories
* **Preferred categories:** One per line. Displayed first in the tab bar and granted a ranking boost (+1). Up to 8 tabs can fit on the bar.
* **Show less often:** One per line. Topics given lower ranking priority (-1).
* **Exclude:** One per line. Categories or title keywords (e.g., *"Sports"*, *"Celebrity"*). Matching items are hidden immediately and never sent to the AI endpoint, preserving token quota.

### 5.4 FeedDaemon
* **Use the local FeedDaemon:** Auto-discovers a local `feeddaemon` service via Windows Named Pipes, centralizing background feed fetching.
* **Connect to an external FeedDaemon:**
  * *Address:* Remote daemon address (e.g., `http://server:8765` or HTTPS).
  * *Token / Request access…:* Automated pairing workflow. The server generates an authorization code in `feeddaemonctl`; upon approval, the token is saved automatically.
  * *Ignore certificate errors:* Allows self-signed certificates in private LAN setups.

### 5.5 System & Network
* **Start with Windows:** Adds/removes the per-user autostart entry in the Windows Registry (`HKCU\...\Run`).
* **Export config… / Import config…:** Back up and restore settings to a `.json` file. Sensitive credentials remain encrypted via Windows DPAPI.
* **Debug:** Displays diagnostic snapshots, token usage statistics, and feed logs.
* **Network & Fetching:**
  * *User agent:* Custom client HTTP User-Agent string.
  * *HTTP proxy:* Proxy configuration as `host:port` (empty inherits Windows defaults).
  * *Parallel requests:* 1 to 16 concurrent requests.
  * *Feed timeout:* Request timeout limit (3 to 120 seconds).

---

## 6. Advanced Settings

Accessible via the **Advanced settings…** button at the lower-left of the Settings dialog:

1. **Analysis:**
   * *Request a reason for each score:* Prompts the model for an explanation on the top story, displayed on the board as *"Why: ..."*.
   * *Re-rate all stories:* Re-evaluates current headlines using your latest interest profile and settings.
2. **Learned:**
   * Review learned positive (*"More of this"*) and negative (*"Less of this"*) topic biases.
   * Buttons to *Clear click history* and *Reset learned topics*.
3. **Appearance:**
   * *Colour scheme:* Dark, Light, or Automatic (follows Windows dark/light mode and accent colors).
   * *Language:* Automatic (follows Windows UI language), German, or English.
   * *Opacity:* Main window glass opacity slider.
4. **Tuning:**
   * *Main story at most (hours old):* Maximum age for the hero story (1–336 h).
   * *Main story stays at least (hours):* Minimum hold time before standard stories can displace the hero story (0–24 h).
   * *Breaking score that replaces it:* Urgency score threshold (1–10) allowing breaking news to immediately replace the hero story.
   * *Age penalty per hour (1/100 point):* Progressive hourly score decay for older stories.
   * *Rows below the main story:* Adjust between 5 and 7 compact headline rows.
   * *AI Limits:* Cutoff age for AI processing, batch size per request (1–100), and max teaser snippet length (0–800 characters).
