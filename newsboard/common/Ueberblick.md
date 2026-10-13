# Newsboard – was das Programm macht

Newsboard ist eine ruhige Nachrichtentafel für Windows. Es holt Meldungen aus RSS-/Atom-Feeds und zeigt sie als feste Liste ohne Scrollen: eine große Hauptmeldung („Hero“), darunter 5–7 kompakte Zeilen und oben Kategorie-Tabs. Optional bewertet eine KI die Meldungen, sortiert sie nach Wichtigkeit und legt die Kategorien selbst an.

Das Programm ist in Nim geschrieben (Win32, Direct2D/DirectWrite, WinHTTP) und braucht keine Laufzeitumgebung. Eine einzelne `newsboard.exe` genügt.

## Der Ablauf

1. **Feeds abrufen.** Die Feeds aus `feeds.json` werden regelmäßig abgefragt, standardmäßig alle 10 Minuten. Feeds ohne Neuigkeiten werden seltener abgefragt, fehlerhafte noch seltener. Alternativ kann ein externer Feeddaemon die Feeds holen (Einstellung `feedDaemon`).
2. **Aufräumen.** Fast identische Kopien (Agenturmeldungen) werden zu einer Meldung zusammengefasst. Werbung („Anzeige:“, „[Werbung]“), leere Podcast-Folgen und Bezahlschranken-Hinweise werden lokal erkannt, ohne dass die KI gefragt wird.
3. **Bewerten.** Nur neue Meldungen gehen in einer einzigen Anfrage an die KI (OpenAI oder ein kompatibler Dienst). Pro Meldung kommt zurück:
   - eine **Kategorie**, die die KI selbst wählt oder neu anlegt,
   - ein **Wichtigkeitswert** von 1 bis 10,
   - bei hohen Werten ein **Ein-Satz-Text** und eine **neutrale Überschrift**,
   - ein **Verweis auf dieselbe Geschichte** in anderen Feeds,
   - die **Art** der Meldung: Eilmeldung, Analyse, Sammelartikel, Werbung oder Standard.
4. **Anzeigen.** Die wichtigste Meldung der letzten 24 Stunden wird zur Hauptmeldung und bleibt mindestens 3 Stunden, außer eine andere erreicht den Höchstwert. Die übrigen Zeilen werden nach Wichtigkeit, Alter und Themenvielfalt gewählt.

Antwortet die KI nicht oder ist kein Schlüssel eingetragen, sortiert das Programm lokal. Dabei zählen die Zahl unabhängiger Quellen, die Frische, die Platzierung im Feed und dein bisheriges Leseverhalten.

## Was man auf dem Bildschirm sieht

- **Hauptmeldung** mit Bild, Text, zehn Punkten und einem Balken für die Wichtigkeit. Ab Wert 8 werden beide orange.
- **Zeilen** mit Titel und Alter. Ein Tooltip zeigt die Quellen, den Kurztext und gegebenenfalls das Bild.
- **Markierungen:** orange „Eilmeldung“ beim Höchstwert, „N Quellen“ bei Meldungen mehrerer Verlage und ein ▲ für Meldungen, deren Wert um mindestens 2 gestiegen ist.
- **Tabs:** „Alle“ und bis zu acht Kategorien. Bevorzugte Kategorien stehen immer vorn.
- **Statuszeile** mit dem Zustand der KI, der Zahl ausgeblendeter Meldungen und dem Tokenverbrauch des Tages.
- Das Fenster ist halbtransparent mit Glaseffekt, in Dunkel, Hell oder automatisch nach Windows.

## Was die Leserin oder der Leser beeinflussen kann

- **Rechtsklick auf eine Meldung:** „Merken – mehr davon“ oder „Ausblenden – weniger davon“. Zusammen mit den Klicks lernt die KI daraus kurze Themenlisten, die in jede Bewertung einfließen.
- **Interessen** als Freitext, **bevorzugte Kategorien** (+1 Wichtigkeit) und **Seltener anzeigen** (−1).
- **Ausschließen:** Kategorien oder Titelwörter (Voreinstellung „Sport“, „Fußball“) blenden Meldungen ganz aus und halten sie von der KI fern.
- **Mindestwert,** unter dem bewertete Meldungen verschwinden, und eine Begründung („Warum“) pro Wert.
- **Feeds** hinzufügen, entfernen, deaktivieren und umbenennen. Eine neue Adresse wird zuerst geprüft und nur übernommen, wenn sie ein echter Feed ist.

## Mehrsprachigkeit

Die Oberfläche folgt der Windows-Sprache oder einer gewählten Sprache. Mitgeliefert sind Englisch und Deutsch. Weitere Sprachen sind eine einzelne `.po`-Datei im Ordner `lang` neben der exe, ohne Neubau. Die KI wird immer mit englischen Anweisungen angesprochen und schreibt Kategorien, Zusammenfassungen und Überschriften in der gewählten Oberfläche-Sprache. Näheres steht in `Translating.md`.

## Daten

Alles liegt in `%APPDATA%\newsboard\`:

| Datei | Inhalt |
|---|---|
| `settings.json` | Einstellungen, Fensterposition, KI-Block |
| `feeds.json` | die Feedliste |
| `articles.json`, `seen.json`, `feedstate.json` | Artikelspeicher mit Bewertungen, gesehene Meldungen, HTTP-Cache-Zustand |
| `categories.json`, `topics.json`, `signals.json`, `clicks.json`, `trend.json` | Tab-Reihenfolge, gelernte Themen, Merken/Ausblenden, Klicks, Wertverlauf |
| `usage.json`, `images\` | Tokenverbrauch des Tages, Bild-Cache |

## Weiterführend

- `Anleitung.md` (Deutsch) und `Manual.md` (Englisch): Bedienung Schritt für Schritt
- `README.md`: technische Einzelheiten zu Bewertung, Sortierung und Einstellungen
- `Translating.md`: neue Sprachen hinzufügen
