# FeedMatrix – Benutzerhandbuch

> **FeedMatrix** ist ein extrem kompakter, blitzschneller Desktop-RSS-Reader für Windows (Direct2D/DirectWrite), der auf maximale Informationsdichte, verzögerungsfreie Bedienung und vollen Lesekomfort ausgelegt ist. Alle Inhalte werden lokal in einer performanten SQLite-Datenbank mit FTS5-Volltextsuche gespeichert – 100 % offline verfügbar.

---

## Inhaltsverzeichnis

1. [Einführung & Philosophie](#1-einführung--philosophie)
2. [Schnellstart & Installation](#2-schnellstart--installation)
3. [Die Benutzeroberfläche: Das 3-Spalten-Layout](#3-die-benutzeroberfläche-das-3-spalten-layout)
4. [100 % Mausbedienung (Der Maus-Modus `F11`)](#4-100--mausbedienung-der-maus-modus-f11)
5. [Blitzschnelle Volltextsuche & Navigation](#5-blitzschnelle-volltextsuche--navigation)
6. [Einstellungen, Personalisierung & Themes](#6-einstellungen-personalisierung--themes)
7. [Das integrierte Hilfesystem & Cheat-Sheet](#7-das-integrierte-hilfesystem--cheat-sheet)
8. [Vollständige Tastatur-Referenz](#8-vollständige-tastatur-referenz)
9. [Befehlszeile (`:`) im Detail](#9-befehlszeile--im-detail)
10. [Fortgeschrittene Konzepte, Workflows & Dateien](#10-fortgeschrittene-konzepte-workflows--dateien)

---

## 1. Einführung & Philosophie

Moderne Web- und Desktop-Reader neigen dazu, den Bildschirm mit überdimensionierten Bildkarten, unzähligen Leerräumen und trägen Animationen zu überfrachten. Oft sieht man auf einem 4K-Bildschirm gerade einmal drei bis vier Schlagzeilen gleichzeitig.

**FeedMatrix verfolgt den entgegengesetzten Ansatz:**
* **Maximale Informationsdichte:** 20 bis 30 Schlagzeilen auf einen Blick erfassen, ohne ständig scrollen zu müssen.
* **Keine Ladezeiten:** Entwickelt in reinem Nim mit nativer Win32- und Direct2D/DirectWrite-Beschleunigung. Startet in Millisekunden und belegt unter 50 MB Arbeitsspeicher.
* **Tastatur-First – aber 100 % Maus-fähig:** Vollständige Vim-Navigation für höchste Effizienz, gleichzeitig aber mit einer lückenlosen Ein-Hand-Mausbedienung ausgestattet.
* **Volltext im Lesebereich:** Befreit Artikel von Cookie-Bannern, Paywall-Overlays und ablenkendem Web-Layout.
* **Datenschutz & Offline-Fähigkeit:** Alle Feeds, Artikel und Volltexte liegen verschlüsselt bzw. lokal in Ihrer SQLite-Datenbank (`%APPDATA%\feedmatrix\feedmatrix.db`).

---

## 2. Schnellstart & Installation

FeedMatrix benötigt keine komplizierte Installation. Es ist eine eigenständige ausführbare Datei:

1. Platzieren Sie die `feedmatrix.exe` in einem beliebigen Verzeichnis Ihrer Wahl.
2. Starten Sie das Programm per Doppelklick.
3. **Bestehende Feeds importieren (OPML):**
   * Ziehen Sie eine `.opml`-Datei einfach per Drag & Drop auf das Fenster, **oder**
   * Geben Sie in FeedMatrix `:` ein und tippen Sie `:import C:\Pfad\zu\meine_feeds.opml`, **oder**
   * Rufen Sie in der Eingabeaufforderung auf:
     ```cmd
     feedmatrix.exe --import-opml feeds.opml
     ```
4. **Neuen Feed manuell abonnieren:**
   * Drücken Sie `:` und geben Sie `:add https://example.com/feed.xml MeinOrdner` ein (oder nutzen Sie im Mausmodus den Button **Add** in der linken Spalte).

---

## 3. Die Benutzeroberfläche: Das 3-Spalten-Layout

FeedMatrix gliedert Ihren Newsflow in drei natürliche, klar voneinander getrennte Arbeitsbereiche:

![FeedMatrix 3-Spalten-Layout im Überblick](docs/screenshots/01_feedmatrix_overview.png)
*Abbildung 1: Das klassische Drei-Spalten-Layout – Quellen (links), Artikelliste (Mitte) und Leseansicht (rechts).*

---

### Die Komponenten im Detail

#### A. Die obere Statusleiste (Top Strip)
Ganz oben liefert ein dezenter Balken in Echtzeit den Gesamtzustand Ihrer Nachrichten:
* **Uhrzeit / Ticker:** Aktuelle Uhrzeit und Systemstatus.
* **48h-Volumen-Sparkline:** Das Miniatur-Balkendiagramm `48h [ ▂▄▅█▆▃▂ ]` visualisiert das Nachrichtenaufkommen der letzten zwei Tage. Hohe Balken zeigen Spitzen (z. B. nachmittags oder bei Eilmeldungen).
* **Ungelesen-Zähler:** Gesamtzahl aller ungelesenen Beiträge (z. B. `UNREAD 161994`).
* **Feed-Zustand:** Aktive vs. abonnierte Feeds (z. B. `FEEDS 907/962`) und Anzahl fehlgeschlagener Abrufe (`55 err`).
* **Hintergrund-Daemon:** Status des Hintergrund-Abrufdienstes (z. B. `External feed daemon active` oder Abruffortschritt).

#### B. Spalte 1: SOURCES (Quellen & Ordner)
Links verwalten Sie Ihre Abonnements in übersichtlichen Kategorien:
* **Spezial-Ansichten:**
  * `ALL`: Alle Artikel aller Feeds chronologisch zusammengefasst.
  * `★ STARRED`: Gespeicherte Lesezeichen / Favoriten (gehen nie verloren).
  * `» READ LATER`: Temporäre Leseliste für Artikel, die Sie zeitnah lesen möchten.
  * `/ SUCHE`: Ihre gespeicherten Suchen (nur sichtbar, wenn es welche gibt).
  * `! ALERTS`: Neue ungelesene Artikel der Feeds mit eingeschaltetem Alert; verschwindet, sobald alle gelesen sind.
  * `⚠ ERRORS`: Zeigt nur Feeds, deren letzter Abruf fehlgeschlagen ist (automatisch ein-/ausblendbar).
  * `★ FEATURED`: Ihre am häufigsten gelesenen Feeds (automatisch ermittelt via Feed-Ranking).
* **Ordner & Feeds:** Ordner lassen sich mit `z` / `Z` bzw. Klick auf- und zuklappen.
* **Status-Punkt (Health Dot):** Ein grüner Punkt signalisiert fehlerfreie Aktualisierung; ein roter Punkt warnt vor Verbindungsproblemen oder ungültigen Feed-URLs.
* **24h-Aktivitätskurve (Sparkline):** Jeder Feed besitzt eine winzige Kurve, die anzeigt, wie viele Artikel in den letzten 24 Stunden erschienen sind.

#### C. Spalte 2: STORIES (Schlagzeilen-Liste)
Das Herzstück für das tägliche Scannen von Nachrichten:
* **Altersangaben mit Wärme-Farbcodierung (Heat-Coloring):** Das Alter der Nachricht (`12m`, `3h`, `1d`, `2w`) wechselt je nach Aktualität dezent die Farbe (wärmere Töne für brandaktuelle Meldungen, kühlere Töne für ältere Artikel).
* **Optische Trennung:** Ungelesene Artikel sind hell hervorgehoben (mit blauem Punkt); gelesene Meldungen werden automatisch abgedunkelt.
* **Favoriten- & Listenmarkierung:** Sterne (`★`) und Später-Lesen-Symbole (`»`) heben besondere Artikel sofort hervor.
* **Spaltensortierung:** Ein Klick auf die Spaltenköpfe sortiert nach Alter, Quelle oder Titel (erneut: umgekehrt). `t` schaltet die Sortierung weiter (Zeit → Alter → Quelle → Titel), `T` kehrt sie um.
* **Lange Listen:** Die Liste beginnt mit 300 Schlagzeilen und lädt weitere nach, sobald ihr Ende näher kommt. Ein `+` hinter der Anzahl (`12/300+`) heißt: Es gibt noch mehr. Nach Quelle oder Titel sortiert enthält sie nur die bis dahin geladenen.

#### D. Spalte 3: READ (Leseansicht mit Volltext)
Klicken Sie einen Artikel an oder steuern Sie ihn mit den Pfeiltasten an – der Inhalt erscheint augenblicklich:
* **Metadaten-Kopf:** Schlagzeile, Quelle, Autor, Veröffentlichungszeitpunkt, Original-Link sowie Lesezeit-Schätzung (z. B. `4 min · 1.058 Wörter`).
* **Lesefortschritt:** Eine Prozentanzeige am rechten Rand informiert beim Scrollen über den aktuellen Lesefortschritt im Artikel.
* **Nummerierte Referenzlinks `[n]`:** Externe Weblinks im Artikeltext werden automatisch durchnummeriert (z. B. `[1]`, `[2]`). Ein Klick oder das Tastaturkürzel `<n>o` (z. B. `2o`) öffnet diesen Link direkt im Webbrowser.
* **Panels ausblenden:** Mit `p` lässt sich das Lesepanel bei Bedarf ein- oder ausblenden, um der Artikelliste die volle Breite zu geben.

#### E. Die untere Statusleiste
* **Modus-Chip:** Zeigt den aktuellen Arbeitsmodus an (`NORMAL`, `SEARCH`, `COMMAND`).
* **Eingabezeile:** Dient der Live-Volltextsuche (`/`) oder der Eingabe von Befehlen (`:`).
* **Meldungen & Undo-Hinweise:** Bestätigungen für Aktionen und Anzeige des mehrstufigen Undo-Verlaufs (`Ctrl-z`).

---

## 4. 100 % Mausbedienung (Der Maus-Modus `F11`)

Obwohl FeedMatrix für Tastatur-Enthusiasten optimiert ist, lässt sich das Programm **vollständig und ohne eine einzige Taste zu berühren rein mit der Maus bedienen**.

Drücken Sie dazu **`F11`** oder klicken Sie unten links auf den Modus-Chip:

![Maus-Modus mit Werkzeugleisten](docs/screenshots/02_mouse_mode.png)
*Abbildung 2: Der Maus-Modus (F11) blendet interaktive Werkzeugleisten oben und unter jeder Spalte ein.*

---

### Die interaktiven Werkzeugleisten

Sobald der Mausmodus aktiv ist, erscheinen zusätzliche Button-Leisten:

#### 1. Die globale Hauptleiste (oben)
* **Refresh:** Sofortiger Neuabruf aller Feeds.
* **Search:** Aktiviert direkt das Suchfeld unten.
* **Unread only:** Filtert die Ansicht mit einem Klick so, dass nur noch ungelesene Beiträge sichtbar sind (leuchtet bei Aktivierung).
* **Undo:** Macht die letzte Lese- oder Verwaltungsaktion rückgängig.
* **Settings:** Öffnet das grafische Einstellungsmenü.
* **Help:** Blendet das Hilfe-Overlay ein.
* **Keyboard mode (rechts):** Schaltet zurück in die minimalistische Tastaturansicht.

#### 2. Spaltenspezifische Aktionsleisten (unten)

* **Unter SOURCES (Quellen):**
  * `Add`: Neuen Feed oder Ordner anlegen.
  * `Delete`: Ausgewählten Feed / Ordner nach Sicherheitsabfrage entfernen.
  * `Mark read`: Alle Beiträge der ausgewählten Quelle auf einen Schlag als gelesen markieren.

* **Unter STORIES (Artikelliste):**
  * `Prev` / `Next`: Zur vorherigen bzw. nächsten Nachricht springen.
  * `◀ Unread` / `▶ Unread`: Gezielt zum vorherigen bzw. nächsten ungelesenen Beitrag springen.
  * `Read`: Schaltet den Gelesen-Status der aktuellen Meldung um (leuchtet, wenn gelesen).
  * `Star`: Als Favorit markieren (`★`).
  * `Later`: Auf die Leseliste „Später lesen“ setzen (`»`).

* **Unter READ (Leseansicht):**
  * `View`: Schaltet die Volltextansicht durch (*Auto* → *Feed* → *Text* → *Story*).
  * `Open in browser`: Öffnet den Artikel im Standardbrowser.
  * `Copy link`: Kopiert die Webadresse des Artikels in die Windows-Zwischenablage.
  * `Pictures`: Schaltet Bilder im Lesebereich für diese Quelle ein oder aus.

#### Komfortable Maus-Gesten
* **Klick auf Ordner:** Klappt den Ordner sofort auf oder zu.
* **Doppelklick oder Klick auf Spaltenkopf:** Sortiert die Artikelliste.
* **Mausrad-Lesen (`markAboveRead`):** In den Einstellungen aktivierbar: Wenn Sie eine Schlagzeile anklicken, werden automatisch alle darüber liegenden Schlagzeilen als gelesen markiert.
* **Spaltenbreiten anpassen:** Fahren Sie mit dem Mauszeiger auf die vertikalen Trennlinien zwischen den Spalten und ziehen Sie sie per Drag & Drop auf die gewünschte Breite.

---

## 5. Blitzschnelle Volltextsuche & Navigation

FeedMatrix integriert SQLite mit der modernen **FTS5-Volltext-Engine**. Selbst bei Bibliotheken mit über 150.000 Artikeln liefert die Suche in Millisekunden Ergebnisse, noch während Sie tippen.

![FTS5-Echtzeit-Volltextsuche in Aktion](docs/screenshots/03_instant_search.png)
*Abbildung 3: Live-Volltextsuche über mehr als 160.000 Artikel – Suchtreffer werden sofort gefiltert und hervorgehoben.*

---

### So nutzen Sie die Suche

1. Drücken Sie **`/`** (oder **`Ctrl-f`**, oder klicken Sie im Mausmodus auf **Search**).
2. Geben Sie Ihren Suchbegriff ein (z. B. `release`, `security`, `kernel`, `ki`).
3. Nach einer winzigen Pause während des Tippens filtert FeedMatrix die gesamte Artikelliste in Echtzeit.
4. Mit **`j` / `k`** bzw. den Pfeiltasten navigieren Sie direkt durch die gefundenen Treffer.
5. Drücken Sie **`Esc`**, um die Suche zu beenden und zur normalen Übersicht zurückzukehren.

### Suche als Kategorie speichern
Hängen Sie an die Suche ` > Name` an und drücken Sie **`Enter`**, z. B. `/linux kernel > Kernel`:
* Links erscheint unter **`/ SUCHE`** die Zeile „Kernel“. Nach jeder Aktualisierung der Feeds laufen die gespeicherten Suchen erneut: Neue Treffer kommen automatisch dazu, die neuesten stehen oben. Die Zahl rechts zeigt die ungelesenen Treffer.
* Ohne Namen (`/linux kernel >`) heißt die Zeile wie die Suchwörter. Ein schon vergebener Name erhält die neuen Suchwörter.
* `R` markiert alle Treffer als gelesen, `:go Kernel` springt hin, `:ren` benennt um, `:del` löscht die Suche (nie die Artikel).
* `/ SUCHE` selbst zeigt die Treffer aller gespeicherten Suchen; `z` klappt die Gruppe zu.

### Schnelles Anspringen von Quellen mit `:go`
Wenn Sie Hunderte von Quellen abonniert haben, müssen Sie nicht mühsam durch den Baum scrollen:
* Tippen Sie `:` und dann `:go heise` oder `:go tech`.
* Bereits ab drei Buchstaben ergänzt die **Tabulatortaste** (`Tab`) automatisch den Feed- oder Ordnernamen.
* Ein Druck auf `Enter` springt direkt in die gewünschte Quelle.

---

## 6. Einstellungen, Personalisierung & Themes

FeedMatrix passt sich nahtlos Ihren visuellen und ergonomischen Vorlieben an. Das Einstellungsfenster öffnen Sie mit der Taste **`,`** (Komma), über den Befehl `:settings` oder über den Button **Settings** im Mausmodus.

![Grafischer Einstellungsdialog](docs/screenshots/04_settings_display.png)
*Abbildung 4: Das Einstellungsfenster mit Optionen für Schrift, Zeilendichte, Ansichten und Feed-Verhalten.*

---

### Layout-Dichte & Typografie

* **Zeilenabstand / Layout-Dichte (`F9` oder `:layout`):**
  * `light`: Großzügige Abstände für entspanntes Lesen.
  * `normal`: Ausgewogenes Verhältnis zwischen Übersicht und Zeilenhöhe.
  * `dense`: Kompakte Profi-Ansicht (Standard).
  * `insane`: Höchstmögliche Dichte für Monitore mit extrem vielen Datenzeilen.
* **Schriftart & Schriftgröße (`+`, `-`, `Ctrl+Mausrad`):**
  * Wählen Sie im Einstellungsdialog beliebige installierte Windows-Schriften (z. B. *Cascadia Mono*, *JetBrains Mono*, *Consolas*, *Segoe UI*).
  * `Ctrl-0` setzt die Schriftgröße sofort auf den Standardwert zurück.
* **Automatische Titel-Umbrüche (`wrapHeadlines`):** Lange Schlagzeilen können wahlweise einzeilig abgeschnitten oder mehrzeilig umgebrochen werden.

---

### Farbthemen (Themes)

FeedMatrix unterstützt zehn fein abgestimmte Farbthemen (basierend auf *Radix Colors*):
* `amber-dark` (Warmer Bernstein-Klassiker – Standard) & `amber-light`
* `teal-dark` (Modernes Petrol – siehe Abbildung 5) & `teal-light`
* `blue-dark` & `blue-light`
* `violet-dark` & `violet-light`
* `grass-dark` & `grass-light`
* `auto`: Übernimmt automatisch das Hell-/Dunkel-Schema von Windows.

Wechseln Sie das Theme jederzeit blitzschnell über die Befehlszeile, z. B. `:theme teal-dark` oder `:theme amber-dark`.

![Teal-Dark Farbschema](docs/screenshots/06_theme_teal.png)
*Abbildung 5: Das Farbschema „Teal-Dark“ bietet kühlen, augenschonenden Kontrast für lange Leseabende.*

---

### Volltext-Extraktion & Bildersteuerung

Jeder RSS-Feed liefert unterschiedlich detaillierte Daten. FeedMatrix passt sich per Taste **`v`** (oder Befehl `:view`) an:

* **Auto (Standard):** Erkennt intelligent, ob der Feed bereits vollständigen Text liefert (≥ 1200 Zeichen mit Absätzen). Falls nicht, extrahiert FeedMatrix im Hintergrund den sauberen Webseiten-Volltext.
* **Feed:** Zeigt ausschließlich den vom Feed-Betreiber mitgelieferten Text an (kein Webseiten-Download).
* **Text:** Lädt die originale Webseite im Hintergrund und extrahiert den bereinigten Volltext ohne Bilder.
* **Story:** Lädt den Webseiten-Volltext inklusive eingebetteter Originalbilder.
* **Bilder ein-/ausschalten (`i` oder `:images on|off`):** Bilder werden im Hintergrund geladen und lokal gecacht (bis zu 150 MB Ringspeicher). Mit `i` können Sie Bilder für bandbreitenschonendes Lesen pro Feed ein- oder ausschalten.

---

### Intelligentes Feed-Ranking (`rankFeeds`)

FeedMatrix analysiert auf Wunsch lokal Ihr Leseverhalten:
* Feeds, deren Schlagzeilen Sie häufig anklicken oder länger lesen, steigen im jeweiligen Ordner automatisch nach oben.
* Aufgestiegene Feeds werden dezent in der Akzentfarbe hervorgehoben.
* Unter der Gruppe **`★ FEATURED`** fasst FeedMatrix die Top-Feeds der letzten 30 Tage zusammen. Mit `:settings featured 10` bestimmen Sie die maximale Anzahl der Top-Quellen (0 blendet die Gruppe aus).

---

## 7. Das integrierte Hilfesystem & Cheat-Sheet

Sie müssen keine Tastenkürzel auswendig lernen: Drücken Sie jederzeit einfach **`?`** oder **`F1`** (oder klicken Sie auf **Help**), um das transparente interaktive Hilfe-Overlay direkt über der Programmoberfläche einzublenden.

![Integriertes Hilfe-Overlay](docs/screenshots/05_help_overlay.png)
*Abbildung 6: Das Hilfe-Overlay (F1 oder ?) blendet alle relevanten Shortcuts direkt auf dem Bildschirm ein.*

Ein Druck auf **`Esc`** schließt das Hilfefenster augenblicklich wieder.

---

## 8. Vollständige Tastatur-Referenz

### Ziffern-Präfixe (Wiederholungen & Zeilensprünge)
Fast jedem Befehl kann eine Zahl vorangestellt werden:
* `5j`: Springt 5 Zeilen nach unten.
* `12G`: Springt direkt zu Zeile 12.
* `3o`: Öffnet den im Text mit `[3]` nummerierten Link direkt im Browser.
* `7R`: Markiert alle Artikel, die älter als 7 Tage sind, als gelesen.

Faustregel: Kleinbuchstabe = die Auswahl, Großbuchstabe = das Größere davon (`r` / `R`, `s` / `S`, `x` / `X`, `z` / `Z`).

---

### Übersicht der Tastaturkürzel

| Bereich | Taste(n) | Funktion |
|---|---|---|
| **Bewegen** (in jeder Spalte gleich) | `j` / `k` oder `↓` / `↑` | Nächste / vorherige Zeile (Feed, Schlagzeile oder Textzeile) |
| | `gg` / `G` oder `Home` / `End` | Zum Anfang / zum Ende der aktuellen Liste springen |
| | `<n>G` | Direkt zu Zeile n springen |
| | `Space` / `Shift-Space` oder `PgDn` / `PgUp` | Seitenweise vor- / zurückblättern. Am Ende des Lesetexts springt `Space` zur nächsten ungelesenen Meldung |
| | `Ctrl-d` / `Ctrl-u` | Halbe Seite nach unten / nach oben |
| | `H` / `M` / `L` | Oberste / mittlere / unterste sichtbare Schlagzeile |
| | `Ctrl-e` / `Ctrl-y` | Text in der Leseansicht scrollen, ohne den Fokus zu wechseln |
| **Spalten & Quellen** | `h` / `l`, `←` / `→` oder `Tab` / `Shift-Tab` | Fokus zwischen den Spalten wechseln (Quellen → Schlagzeilen → Leseansicht) |
| | `Alt-1` / `Alt-2` / `Alt-3` | Direkt Quellen (1), Schlagzeilen (2) oder Leseansicht (3) fokussieren |
| | `J` / `K` | Zur nächsten / vorherigen Quelle springen |
| | `n` / `N` | Zum nächsten / vorherigen ungelesenen Artikel springen |
| | `Ctrl-o` oder `Backspace` / `Ctrl-i` | Zurück / vor durch die Quellen, in denen du gelesen hast |
| | `z` / `Z` | Ausgewählten Ordner zu-/aufklappen (`Z`: alle Ordner) |
| **Lesestatus** | `r` | Gelesen-Status umschalten (Ungelesen ↔ Gelesen) |
| | `R` | Gesamten ausgewählten Feed (Ordner, ALL) als gelesen markieren |
| | `<n>R` | Alle Artikel älter als n Tage als gelesen markieren |
| | `s` / `S` | Artikel favorisieren (`★`) / Zur Favoriten-Ansicht wechseln |
| | `x` / `X` | Auf die Leseliste „Später lesen“ (`»`) setzen / Zur Leseliste wechseln |
| | `V` (in den Schlagzeilen) | Bereich markieren: Bewegungen erweitern ihn, `r`/`s`/`x` wirken auf alle, `Esc` beendet |
| | `5r` / `5s` / `5x` | Gelesen / Stern / Später lesen für 5 Artikel ab dem gewählten (ein Rückgängig-Schritt) |
| | `Enter` oder `o` | Artikel im Standardbrowser öffnen (markiert ihn als gelesen) |
| | `<n>o` | Nummerierten Weblink `[n]` im Browser öffnen |
| | `Ctrl-z` | Mehrstufiges Undo (letzte 100 Aktionen, eine davon gezielt rückgängig machen) |
| **Ansicht** | `u` | Nur ungelesene Artikel anzeigen (Ein / Aus) |
| | `e` | Quellen ohne ungelesene Artikel ausblenden / einblenden |
| | `p` | Leseansicht (Spalte 3) ein- oder ausblenden |
| | `t` / `T` | Nächste Sortierung (Zeit → Alter → Quelle → Titel) / umkehren; oder Klick auf den Spaltentitel |
| | `v` | Volltextmodus des Feeds umschalten (*Auto* → *Feed* → *Text* → *Story*) |
| | `i` | Bilderanzeige für den aktuellen Feed ein-/ausschalten |
| | `+` / `-` / `Ctrl+Mausrad`, `Ctrl-0` | Schrift vergrößern / verkleinern, Standardgröße |
| | `F9` | Zeilenabstand wechseln (*light* → *normal* → *dense* → *insane*) |
| | `F11` | 100 % Mausmodus an-/ausschalten |
| **Kopieren** | `y` oder `Ctrl-c` | Linkadresse kopieren (`Ctrl-c` mit markiertem Text im Lesebereich: den Text) |
| | `V` (im Lesebereich) | Zeilen-Markiermodus: mit `j`/`k` erweitern, `y`/`Ctrl-c` kopiert den Text, `Esc` beendet |
| **Feeds** | `F5` oder `Ctrl-r` | Sofortige Aktualisierung / Refresh |
| | `F2` (in SOURCES) | Ausgewählten Feed umbenennen |
| | `Del` (in SOURCES) | Ausgewählten Feed oder Ordner löschen (mit Sicherheitsabfrage) |
| **Suche & Befehle** | `/` oder `Ctrl-f` | FTS5-Echtzeit-Volltextsuche starten |
| | `:` | Befehlszeile aktivieren |
| | `↑` / `↓` in `:` und `/` | Frühere Eingaben dieser Sitzung; `Ctrl-w` löscht ein Wort, `Ctrl-u` die Zeile |
| | `,` (Komma) | Einstellungsfenster öffnen |
| | `?` oder `F1` | Hilfe-Overlay einblenden |
| | `Esc` | Schließt Menüs/Hilfe, leert Suchfeld, hebt Markierungen auf, sonst zurück zu den Schlagzeilen |

---

## 9. Befehlszeile (`:`) im Detail

Drücken Sie **`:`**, um die Befehlszeile am unteren Fensterrand zu aktivieren. FeedMatrix unterstützt intelligente Autovervollständigung: Wenn Sie die ersten Buchstaben tippen, ergänzt die **Tabulatortaste** (`Tab`) Befehle sowie Feed- und Ordnernamen automatisch.

| Befehl | Parameter | Beschreibung |
|---|---|---|
| `:add` | `<url> [ordner]` | Neuen Feed abonnieren. Eine Webseiten-URL wird automatisch nach Feed-Links durchsucht. Ohne Ordnerangabe wird der aktuell markierte Ordner genutzt. |
| `:del` | – | Löscht den aktuell markierten Feed (inklusive seiner Artikel) oder den markierten Ordner. Sicherheitsabfrage mit `y` bestätigen. Heißen mehrere Feeds gleich (auch bei `:del <Name>`), erscheint zuerst eine Liste mit Ordner und Adresse zur Auswahl. |
| `:ren` | `[alter_name] <neuer_name>` | Benennt den aktuellen Feed bzw. den Feed mit `alter_name` um. |
| `:mv` | `<feed> <ordner>` | Verschiebt einen Feed in einen anderen Ordner (wird bei Bedarf erstellt; via `Ctrl-z` widerrufbar). |
| `:folder` | `<name>` | Erstellt einen neuen Ordner in der Quellenliste. |
| `:import` | `<datei.opml>` | Importiert eine OPML-Abonnementliste. |
| `:export` | `<datei.opml>` | Exportiert alle Feeds und Ordner in eine standardkonforme OPML-Datei. |
| `:go` | `<name>` | Springt direkt zum Feed, Ordner oder der Spezialkategorie (`ALL`, `STARRED`, `READ LATER`, `ERRORS`). Autovervollständigung via `Tab`. |
| `:mute` | `<wort>` | Filtert alle Schlagzeilen heraus, die das angegebene Wort enthalten, und markiert sie im Hintergrund automatisch als gelesen. `:mute` ohne Parameter listet alle aktiven Filterwörter auf. |
| `:unmute` | `<wort>` | Entfernt das Stummschalten für das angegebene Suchwort. |
| `:stale` | `[tage]` | Listet inaktive Feeds auf, die seit n Tagen (Standard: 90) keinen neuen Artikel geliefert haben. `Enter` springt direkt zum Feed. |
| `:view` | `auto\|feed\|text\|story` | Ändert den Leseansichts-Modus für den aktuellen Feed. Mit `:view default <typ>` ändern Sie den globalen Standard. |
| `:images` | `on\|off` | Schaltet Bilder für den aktuellen Feed ein/aus. `:images all on\|off` ändert dies global für alle Feeds. |
| `:alert` | `[name] [on\|off]` | Schaltet Systemmeldungen für den Feed ein/aus (auch per Rechtsklick auf den Feed: „Alert“): Neue Artikel werden mit Feed- und Artikeltitel gemeldet, solange FeedMatrix läuft (auch minimiert); gleichzeitig eingetroffene stehen in einer gemeinsamen Meldung. Was in der ersten Minute nach dem Programmstart geladen wird, erscheint stattdessen in einem Fenster mit Feeds und Artikeln (`Enter` oder Klick springt zum Artikel, `Esc` schließt). Ohne `on`/`off` wird umgeschaltet. |
| `:layout` | `light\|normal\|dense\|insane` | Setzt die Zeilendichte der Benutzeroberfläche. |
| `:language` | `<name>` | Schaltet die Programmsprache sofort um (`auto`, `en`, `de`, …). Tab öffnet die Liste der verfügbaren Sprachen. |
| `:theme` | `<name>` | Setzt das Farbschema (z. B. `teal-dark`, `amber-dark`, `blue-light`, `auto`). |
| `:mouse` | `on\|off` | Schaltet den 100 % Maus-Modus ein oder aus. |
| `:read` | – | Markiert die aktuelle Ansicht als gelesen. In „READ LATER“ leert es die Leseliste. |
| `:stats` | `[name]` | Zeigt detaillierte Abrufstatistiken und Artikelraten des Feeds an. |
| `:site` | `[name]` | Öffnet die Homepage des Feeds direkt im Browser. |
| `:log` | – | Öffnet das detaillierte Netzwerk- und Abruf-Logfenster mit Filterfunktion. |
| `:settings` | `[name] [wert]` | Ohne Parameter: Einstellungsfenster. Mit Name: Einstellung direkt setzen, ohne Wert wird der aktuelle angezeigt. Namen: `wrap`, `bars`, `rank`, `markabove`, `errors`, `images`, `mouse` (on/off), `featured`, `navcols`, `readpct`, `workers` (Zahl), `blindsearch`, `font`, `theme`, `layout`, `view`. Tab vervollständigt. |
| `:help` | – | Blendet die Hilfe ein. |
| `:q` | – | Beendet FeedMatrix sicher. |

---

## 10. Fortgeschrittene Konzepte, Workflows & Dateien

### Favoriten (`★`) vs. Später lesen (`»`)

FeedMatrix unterscheidet bewusst zwischen zwei Arten des Aufbewahrens:

| Eigenschaft | ★ Favoriten (`s`, Ansicht `S`) | » Später lesen (`x`, Ansicht `X`) |
|---|---|---|
| **Zweck** | Dauerhaftes Lesezeichen, Referenz, Archiv | Temporäre Leseliste für die nächsten Tage |
| **Automatisches Entfernen** | **Nein:** Bleibt dauerhaft erhalten, bis Sie den Stern manuell entfernen. | **Ja:** Verschwindet automatisch von der Liste, sobald Sie den Artikel vollständig gelesen oder im Browser geöffnet haben. |
| **Sortierung** | Neueste Artikel zuerst (wie in normalen Feeds). | In der Reihenfolge des Hinzufügens (älteste Markierung zuerst). |
| **Gelesen-Status** | Unabhängig: Ein Favorit kann gelesen oder ungelesen sein. | Gelesene Artikel verlassen automatisch die Leseliste. |

*Beide Aktionen lassen sich jederzeit mit `Ctrl-z` rückgängig machen.*

---

### Der „Inbox Zero“-Workflow für Power-Reader

1. Wählen Sie mit `J` / `K` oder per Klick Ihren Lieblingsordner oder `ALL`.
2. Drücken Sie **`u`**, um nur ungelesene Artikel anzuzeigen.
3. Überfliegen Sie die Schlagzeilen mit **`j` / `k`**:
   * Interessante kurze Artikel lesen Sie sofort im Lesebereich rechts.
   * Wichtige Artikel, die Sie später in Ruhe vertiefen wollen, markieren Sie mit **`x`** („Später lesen“).
   * Herausragende Artikel oder Zitate speichern Sie mit **`s`** („Favorit“).
4. Wenn Sie am Ende einer Liste angekommen sind, drücken Sie **`R`**, um den verbleibenden Rest des Feeds als gelesen zu markieren.
5. Wechseln Sie abends mit **`X`** in Ihre vorbereitete Leseliste – jeder Artikel, den Sie lesen, hakt sich von selbst ab!

---

### Mehrstufiges Undo (`Ctrl-z`)
Haben Sie versehentlich einen ganzen Feed als gelesen markiert oder eine Nachricht gelöscht?
* Drücken Sie **`Ctrl-z`**.
* FeedMatrix führt ein Protokoll der letzten **100 Aktionen** (gelesen, ungelesen, Favoriten, Leseliste, Ordnerwechsel, Feed-Abonnements).
* Es öffnet sich eine Schnellauswahlliste: Wählen Sie die rückgängig zu machende Aktion aus und bestätigen Sie mit `Enter`.

---

### Speicherorte & Hot-Reloading

FeedMatrix speichert alle Konfigurationen und Datenbanken standardmäßig unter:
```
%APPDATA%\feedmatrix\
```

Dort finden Sie folgende Dateien:
* **`feedmatrix.db`:** SQLite-Datenbank mit sämtlichen abonnierten Feeds, Artikeln und dem FTS5-Volltextsuchindex.
* **`settings.json`:** Sämtliche Programmeinstellungen im lesbaren JSON-Format (Theme, Schriftarten, Breiten, Ranking-Optionen).
* **`feeds.json`:** Die Liste aller Abonnements und Ordnerstrukturen.
* **`images/`:** Lokaler Cache für Artikelbilder (LRU-Cache bis 150 MB).

**Echtzeit-Synchronisation (Hot-Reloading):**
FeedMatrix überwacht `settings.json` und `feeds.json` über Windows-Dateisystem-Hooks (`ReadDirectoryChangesW`). Wenn Sie diese Dateien in einem externen Editor bearbeiten und speichern, übernimmt FeedMatrix alle Änderungen **sofort und im laufenden Betrieb**, ohne dass Sie das Programm neu starten müssen!
