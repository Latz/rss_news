# EchoChamber – was das Programm macht

EchoChamber ist ein Windows-Programm für RSS/Atom-Feeds mit einer einzigen Frage:
**Wie unterschiedlich berichten Medien über dieselbe Geschichte?**

Statt eine lange Liste von Schlagzeilen zu zeigen, fasst es Artikel verschiedener Medien zu
*Geschichten* zusammen und legt offen, wie skeptisch oder optimistisch jedes Medium darüber schreibt.
Zusätzlich zeigt es, wie einseitig das eigene Leseverhalten ist.

Alles passiert lokal und ohne Internet-Dienste. Eine KI ist optional und wird nur für kurze
Titel der Geschichten benutzt.

## Die Grundidee

1. **Feeds laden.** Das Programm holt regelmäßig die Artikel der eingestellten Feeds
   (standardmäßig 18 deutsche und englische Medien quer durch das politische Spektrum, z. B.
   Tagesschau, Spiegel, FAZ, taz, NZZ, BBC, Guardian, Fox News, Al Jazeera).
2. **Jeden Artikel bewerten.** Aus Titel und Teaser entstehen zwei Werte (rein regelbasiert, ohne KI,
   für Deutsch und Englisch):
   - **Tonfall**: von −1 (skeptisch, alarmierend) bis +1 (optimistisch, konstruktiv).
     Berücksichtigt werden wertende Wörter, Alarm- und Aufregungssprache, Großschreibung, Ausrufezeichen
     und konstruktive Formulierungen.
   - **Faktendichte**: von 0 (Meinung, Rhetorik) bis 1 (Daten, Fakten). Berücksichtigt werden
     Zahlen, direkte Zitate, benannte Personen/Orte, subjektive Adjektive und rhetorische Fragen.
3. **Geschichten bilden.** Artikel, die dasselbe Ereignis behandeln, werden anhand ihrer Stichwörter
   zusammengefasst. Eine Geschichte braucht mindestens **zwei verschiedene Medien**. Einzelne Artikel,
   die kein anderes Medium aufgreift, stehen darunter als „Single articles“.
4. **Vergleichen.** Pro Geschichte wird gezeigt, wo die Medien auseinanderliegen.

## Die Oberfläche

Das Fenster hat zwei Spalten.

### Links: die Geschichten

Eine Zeile pro Geschichte, standardmäßig die **am stärksten gespaltene zuerst**:

- Titel der Geschichte, Anzahl der Quellen und Alter.
- Eine **Skala von „skeptisch“ bis „optimistisch“** mit einem Punkt pro Artikel. Der Balken hinter den
  Punkten zeigt, wie weit die Berichterstattung auseinanderliegt.
- Ein Etikett: **divided** (stark gespalten), **mixed** oder **consistent** (alle schreiben ähnlich).
- Ein Punkt vor der Zeile markiert Geschichten mit ungelesenen Artikeln.

### Rechts: die gewählte Geschichte

- Zwei Karten nebeneinander: der **skeptischste** und der **optimistischste** Artikel, mit Medium,
  Alter, Teaser und den beiden Werten.
- Die **Tonwörter**, die jede Seite benutzt, und die Begriffe, die **nur in dieser Hälfte** vorkommen.
  So sieht man, womit sich die Rahmung unterscheidet.
- Darunter **alle Artikel** der Geschichte, vom skeptischsten zum optimistischsten, mit Tonfall und Faktendichte.

### Leseverhalten (Taste H)

Ein Seitenfenster wertet aus, welche Artikel du tatsächlich öffnest, und vergleicht das mit dem Angebot:

- **Filterblasen-Index** von 0 (offen) bis 100 (eng). Er setzt sich aus Tonfall-Schieflage,
  Medienvielfalt und der Frage zusammen, wie oft du beide Seiten derselben Geschichte gelesen hast.
  Er erscheint ab 5 gelesenen Artikeln.
- Tonfall- und Faktenverteilung des Gelesenen gegenüber dem Angebot.
- Die Medien, die du am häufigsten liest, im Vergleich zu ihrem Anteil am Angebot.
- **Vorschläge von der anderen Seite**, um den Blick zu weiten.

## Bedienung

| Aktion | Wirkung |
|---|---|
| Klick auf eine Zeile | Geschichte auswählen |
| Klick auf einen Punkt | diesen Artikel markieren |
| Klick auf Artikel oder Karte | im Browser öffnen, als gelesen markieren |
| Rechtsklick | Lesezeichen setzen |
| Mausrad | Spalte unter dem Mauszeiger scrollen |
| ↑ ↓ Bild↑ Bild↓ Pos1 Ende | Auswahl bewegen |
| Enter | markierten Artikel öffnen |
| **S** | Sortierung wechseln: am stärksten gespalten, neueste, meiste Quellen, ungelesene zuerst |
| **H** | Leseverhalten ein- und ausblenden |
| **G** / Strg + Mausrad | Glaseffekt ein- und ausschalten bzw. seine Deckkraft ändern |
| **F5** | Feeds sofort aktualisieren |
| Esc | Fenster oder Menü schließen |

Das **Menü** oben links öffnet die Einstellungen, „About“ und „Quit“.

## Einstellungen

Änderungen gelten erst mit **OK** (oder Enter). Abbrechen, Esc oder ein Klick daneben verwirft sie.

- **Feeds**: Liste mit Ein/Aus-Haken, Name, Adresse und Löschen. Eine neue Adresse wird vor dem Hinzufügen
  geprüft (erreichbar, gültiges RSS/Atom) und übernimmt den Titel des Feeds. Die Änderung wirkt sofort.
- **FeedDaemon**: Optional kann ein separater Hintergrunddienst (`feeddaemon`) die Feeds laden und bewerten.
  Das Programm sucht einen lokalen Dienst oder verbindet sich per HTTP mit einem externen
  (Adresse und Zugangstoken, optional Zertifikatsfehler ignorieren, Verbindungstest). Ohne Dienst lädt das
  Programm selbst. Die Statuszeile unten zeigt, welcher Weg aktiv ist.
- **KI**: Anbieter (aus, Anthropic, OpenAI, Mistral oder lokal mit Ollama), Token und Modell mit Verbindungstest.
  Mit KI bekommen die ersten 40 Geschichten eine kurze, neutrale Überschrift statt der Stichwörter.
  Pro Geschichte wird nur einmal gefragt, und der Tokenverbrauch steht oben rechts. Die Bewertung der Artikel
  bleibt davon unberührt und läuft immer offline.

## Aussehen

Glas-Optik wie in Newsboard: ein halbtransparentes, unscharfes Fenster mit Glaskarten.
Hell oder dunkel folgt der Windows-Einstellung. Der Glaseffekt lässt sich mit **G** abschalten.

## Daten und Dateien

Alles liegt in `%APPDATA%\echochamber\` (oder in dem Ordner, den `ECHOCHAMBER_DATA` angibt):

| Datei | Inhalt |
|---|---|
| `feeds.json` | die Feed-Liste |
| `settings.json` | Aktualisierungsintervall, Altersgrenze, Daemon, KI, Glas |
| `matrix.db` | SQLite-Datenbank mit Artikeln, Bewertungen, Geschichten und Leselog |
| `titles.json` | die von der KI geschriebenen Titel |
| `usage.json` | Tokenverbrauch der KI |

Artikel älter als 14 Tage (einstellbar) werden weder geladen noch angezeigt. Das Leselog bleibt auch
nach dem Aufräumen der Datenbank erhalten.

## Grenzen

- Die Bewertung ist eine **Heuristik** auf Titel und Teaser, kein Urteil über Wahrheit oder Qualität.
  Sie zeigt, wie ein Text *klingt*, nicht ob er stimmt.
- Geschichten werden über gemeinsame Stichwörter erkannt. Das ist schnell und deterministisch,
  kann aber sehr verschieden formulierte Berichte übersehen.
- Der Tonfall misst Rahmung und Wortwahl. Eine nüchterne Meldung über ein schlimmes Ereignis kann
  daher neutral wirken.

## Technik in Kürze

Geschrieben in Nim, mit Win32-Fenster und Direct2D/DirectWrite. Das Programm läuft ohne
Hintergrund-Timer und verbraucht im Leerlauf nichts. SQLite ist fest eingebaut, es gibt keine
DLL-Abhängigkeiten. Aufbau und Build-Befehle stehen in [README.md](README.md).
