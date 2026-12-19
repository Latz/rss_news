# Newsboard – Anleitung

## 1. Die Grundidee

Newsboard ist eine **ruhige Nachrichtentafel** für den Windows-Desktop. Es ist kein Postfach voller ungelesener Meldungen und es gibt nichts zu scrollen. Sie sehen auf einen Blick:

- eine **Hauptmeldung** ganz oben (die wichtigste Nachricht der letzten Stunden),
- darunter **5 bis 7 kompakte Zeilen** mit weiteren wichtigen Meldungen,
- oben **Kategorie-Reiter** („Alle“, „Energie“, „Politik“ …), mit denen Sie nach Themen filtern.

Newsboard holt die Meldungen aus den **RSS-/Atom-Feeds** Ihrer Lieblingsseiten (Tagesschau, heise, Spiegel …). Eine **KI** (optional) übernimmt drei Aufgaben:

1. Sie **bewertet jede Meldung** nach Wichtigkeit (1 bis 10), damit das Wichtige oben steht.
2. Sie **ordnet die Meldungen Themen zu**. Daraus entstehen die Kategorie-Reiter.
3. Sie **erkennt, wenn mehrere Quellen über dasselbe Ereignis berichten**, und zeigt die Meldung dann nur einmal, mit allen Quellen.

Ohne KI funktioniert Newsboard weiter. Dann sortiert es selbst: Worüber berichten viele unabhängige Quellen? Was ist frisch? Was haben Sie früher angeklickt? Die Sortierung ist dann grober, aber brauchbar.

Newsboard **lernt Ihren Geschmack**: Was Sie anklicken oder mit „Merken“ markieren, wird künftig etwas höher eingestuft. Was Sie ausblenden, taucht seltener auf.

---

## 2. Die Arbeitsweise

### Erste Schritte

1. Newsboard starten. Sechs Beispiel-Feeds sind schon eingerichtet.
2. Auf das **Zahnrad** oben im Fenster klicken (oder Rechtsklick → „Einstellungen…“).
3. Im Reiter **Feeds** eigene Feeds ergänzen oder unerwünschte abhaken.
4. Im Reiter **KI & Bewertung** den **API-Key** Ihres KI-Anbieters eintragen und „Verbindung testen“ drücken.
5. Mit **OK** speichern. Die Feeds werden sofort geholt.

Ohne API-Key läuft Newsboard im Modus „KI aus – lokale Sortierung“. Das steht dann in der Statuszeile.

### Das Fenster

| Bereich | Was Sie dort sehen |
|---|---|
| **Reiterleiste** (oben) | „Alle“ und die Kategorien, rechts das Zahnrad und das Schließen-Kreuz. Eine leere Stelle der Leiste dient zum Verschieben des Fensters. |
| **Hauptmeldung** | Quelle, Alter, Überschrift, Textauszug, bei Bedarf ein Bild und die Wichtigkeit. |
| **Zeilen** | Quelle, Überschrift und Alter der weiteren Meldungen. |
| **Statuszeile** (unten) | Anzahl der Meldungen, letzte Aktualisierung, KI-Zustand. Auch hier lässt sich das Fenster verschieben. |

Das Fenster ziehen Sie an den Rändern auf die gewünschte Größe. Position und Größe werden gemerkt. Das **Kreuz** oben rechts beendet Newsboard.

### Bedienung

- **Klick auf die Hauptmeldung oder eine Zeile** öffnet den Artikel im Browser.
- **Maus kurz über einer Zeile ruhen lassen** zeigt eine Vorschau mit Quellen, Kurztext und, wenn vorhanden, einem Bild.
- **„N Quellen“** an der Hauptmeldung klappt die weiteren Quellen derselben Geschichte auf. Ein Klick auf eine Quelle öffnet deren Artikel.
- **Klick auf einen Reiter** zeigt nur die Meldungen dieser Kategorie.
- **Rechtsklick** öffnet das Menü. Über einer Meldung enthält es zusätzlich „Merken – mehr davon“ und „Ausblenden – weniger davon“.

### Was die Zeichen bedeuten

| Zeichen | Bedeutung |
|---|---|
| ●●●●●●●●●○ und der dünne Balken am oberen Rand der Hauptmeldung | Wichtigkeit von 1 bis 10 (hier 9). Ab 8 sind beide orange. |
| **Eilmeldung** (orange Pille oder Balken) | Höchste Wichtigkeit (10). |
| **N Quellen** | Mehrere unabhängige Medien berichten darüber. |
| **▲** | Die Meldung ist in den letzten Stunden deutlich wichtiger geworden. Fahren Sie mit der Maus darüber, dann sehen Sie die Zahlen („von 5 auf 7 gestiegen, seit ca. 2 Std“). |
| **Warum: …** | Eine Begründung der KI für die Bewertung (nur wenn Sie sie aktiviert haben). |

### Wie eine Meldung nach oben kommt

1. Newsboard ruft die Feeds regelmäßig ab (Standard: alle 10 Minuten) oder auf Wunsch sofort („Jetzt aktualisieren“).
2. **Dubletten und Werbung** werden aussortiert. Das gilt auch für Agentur-Kopien desselben Textes und „Anzeige“-Beiträge.
3. Die **neuen** Meldungen gehen gesammelt an die KI. Bereits bewertete werden nicht noch einmal geschickt.
4. Die Bewertung wird mit der Zeit angepasst. Frische Meldungen (unter 6 Stunden) bekommen einen Bonus. Meldungen, die älter als 24 Stunden sind, verlieren Punkte. Berichten mehrere Quellen, steigt die Wertung leicht. Ihre „bevorzugten“ und „seltener anzuzeigenden“ Themen wirken ebenfalls.
5. Die Meldung mit der höchsten Wertung wird **Hauptmeldung**. Sie bleibt mindestens 3 Stunden stehen, damit die Anzeige nicht ständig wechselt. Nur eine Meldung mit der Höchstwertung 10, die die bisherige übertrifft, verdrängt sie früher.
6. Bei den Zeilen darunter gilt: Bei ähnlicher Wichtigkeit gewinnt das Thema, das noch nicht auf dem Bildschirm ist. So bekommen Sie Abwechslung statt fünf Mal dasselbe.

### Wie die Kategorie-Reiter entstehen

Sie müssen die Reiter nicht pflegen. Sie werden **nach jedem Abruf neu zusammengestellt**:

1. **Ihre bevorzugten Kategorien** (Einstellungen → Kategorien) stehen immer zuerst.
2. Danach folgen die **Themen, die die KI in den letzten 48 Stunden gefunden hat**. Ein neuer Reiter braucht mindestens 2 Artikel.
3. Es gibt **höchstens 8 Reiter** neben „Alle“.
4. Die **Reihenfolge bleibt stabil**, die Leiste springt also nicht umher. Ein Reiter verschwindet erst, wenn 48 Stunden lang keine Meldung mehr dazukam.
5. „Sonstiges“ (alles, was nirgends passt; in der englischen Oberfläche „Other“) bekommt nie einen Reiter.

Ohne KI gibt es nur „Alle“ und Ihre bevorzugten Kategorien.

### Wie Newsboard von Ihnen lernt

- Jeder **Klick** auf eine Meldung zählt als Interesse. Neuere Klicks zählen mehr als alte.
- **„Merken – mehr davon“** und **„Ausblenden – weniger davon“** (Rechtsklick) sind ein deutlicheres Signal. Eine ausgeblendete Meldung verschwindet dauerhaft.
- Aus diesen Signalen bildet die KI kurze Listen („mehr davon“, „weniger davon“). Das geschieht nach einigen neuen Signalen und höchstens alle 6 Stunden.
- Sie können das Gelernte jederzeit ansehen und zurücksetzen (Einstellungen → Erweiterte Einstellungen → Gelerntes).

### Die Statuszeile

Dort stehen die Zahl der Meldungen und der Zeitpunkt der letzten Aktualisierung. Außerdem:

- **„KI aus – lokale Sortierung“**: Es ist keine KI aktiv (kein Key, ausgeschaltet oder ein Fehler).
- **„N ausgeblendet“**: Diese Meldungen sind wegen Ihrer Ausschlussliste oder des Mindest-Scores nicht sichtbar.
- **„heute 9,4k Tokens (62 % gecacht)“**: Ihr KI-Verbrauch heute. Daran sehen Sie, was die Nutzung kostet.

---

## 3. Alle Optionen

### 3.1 Das Einstellungsfenster (Zahnrad)

Änderungen gelten erst mit **OK**. **Abbrechen** verwirft sie.

#### Reiter „Feeds“

| Option | Wirkung |
|---|---|
| Haken links | Feed ein- oder ausschalten, ohne ihn zu löschen. |
| Name | Anzeigename der Quelle. Sie können ihn frei ändern. |
| Adresse | Die Adresse des Feeds. |
| **x** | Feed aus der Liste entfernen. |
| Adressfeld + **Hinzufügen** | Neuen Feed eintragen. Newsboard prüft ihn sofort und fügt ihn nur hinzu, wenn er ein echter RSS-/Atom-Feed ist. Der Name kommt dann vom Feed selbst. Andernfalls erscheint der Grund. |

Mindestens ein gültiger Feed muss in der Liste bleiben.

#### Reiter „KI & Bewertung“

| Option | Wirkung |
|---|---|
| **Anbieter** | Wer die Bewertung liefert (OpenAI oder ein anderer kompatibler Dienst). |
| **KI-Bewertung aktivieren** | Schaltet die KI ein oder aus. Aus = lokale Sortierung, es entstehen keine Kosten. |
| **API-Key** | Ihr Zugangsschlüssel beim Anbieter. Bleibt das Feld leer, wird die Umgebungsvariable `OPENAI_API_KEY` verwendet. |
| **Modell** | Welches KI-Modell bewertet. Der Standard (`gpt-4o-mini`) ist günstig und für diesen Zweck ausreichend. |
| **Interessen** | Freitext, z. B. „Energiewende, ÖPNV“. Passende Meldungen werden höher bewertet. |
| **Mindest-Score** | Bewertete Meldungen unter diesem Wert (0 bis 10) werden ausgeblendet. 0 = alles zeigen. |
| **Meine Klicks berücksichtigen** | Ihre Klicks fließen in die Bewertung ein. Ausschalten, wenn Sie das nicht möchten. |
| **Verbindung testen** | Prüft Key und Modell mit einer kleinen Testanfrage. |

#### Reiter „Kategorien“

Jeweils **eine Angabe pro Zeile**.

| Option | Wirkung |
|---|---|
| **Bevorzugte Kategorien** | Diese Themen sind immer die ersten Reiter. Die KI sortiert Meldungen bevorzugt dorthin, und sie bekommen +1 Punkt. |
| **Seltener anzeigen** | Das Gegenteil: −1 Punkt für Meldungen dieser Kategorien. Sie bekommen keinen Reiter-Vorrang. |
| **Ausschließen** | Meldungen dieser Kategorie oder mit diesem Wort im Titel werden **ganz ausgeblendet** und auch nicht an die KI geschickt. Voreingestellt sind „Sport“, „Sports“, „Fußball“ und „Soccer“. Titelwörter müssen mindestens 3 Zeichen haben und am Wortanfang passen („Sport“ trifft „Sportler“, nicht „Transport“). Wenn Sie einen Eintrag löschen, erscheinen die Meldungen wieder. |

#### Schaltflächen unten

| Schaltfläche | Wirkung |
|---|---|
| **Erweiterte Einstellungen…** | Selten gebrauchte Optionen (siehe 3.2). |
| **Debug** | Technischer Bericht über die Feeds, nützlich bei Problemen. |
| **OK / Abbrechen** | Speichern bzw. verwerfen. |

### 3.2 Erweiterte Einstellungen

Das Fenster öffnet sich über „Erweiterte Einstellungen…“. Seine Änderungen gelten erst, wenn Sie im Einstellungsfenster **OK** drücken. Ausnahme: Die Aktionen zum Löschen und Zurücksetzen wirken sofort.

| Reiter | Option | Wirkung |
|---|---|---|
| **Analyse** | Begründung zum Score anfordern | Die KI schreibt zu jeder Wertung einen Satz („Warum: …“). Das kostet etwas mehr. |
| | Alle Meldungen neu bewerten | Bewertet die neuesten Meldungen noch einmal mit den aktuellen Einstellungen. |
| **Gelerntes** | Mehr davon / Weniger davon | Zeigt, was Newsboard über Ihre Interessen gelernt hat. |
| | Klick-Verlauf löschen | Vergisst Ihre bisherigen Klicks. |
| | Gelernte Themen zurücksetzen | Vergisst die gelernten Themenlisten. |
| **Darstellung** | Farbschema | **Dunkel**, **Hell** oder **Automatisch** (folgt Windows). |
| | Sprache / Language | **Automatisch** oder eine der verfügbaren Sprachen (siehe unten). |
| | Deckkraft | 30 bis 100 %. Bei 100 % ist das Fenster undurchsichtig, bei niedrigeren Werten scheint der Hintergrund durch (Standard 74 %). Die Wirkung ist sofort sichtbar. |

#### Sprache

Unter **Sprache / Language** stellen Sie die Sprache des ganzen Programms ein: Hauptfenster, Menüs, Dialoge, Zeitangaben („vor 5 Min“) und die Texte, die die KI schreibt.

| Auswahl | Bedeutung |
|---|---|
| **Automatisch** (Standard) | Folgt der Windows-Anzeigesprache: deutsches Windows → Deutsch, jede andere Sprache → Englisch. |
| Eine Sprache aus der Liste (**English**, **Deutsch** und jede Übersetzung, die Sie ergänzt haben) | Immer diese Sprache, egal was Windows verwendet. |

Die Änderung ist im Hauptfenster **sofort sichtbar**, während der Dialog offen ist. **OK** behält sie, **Abbrechen** stellt die vorherige Sprache wieder her. Ein Hinweis zu den KI-Texten: Meldungen, die die KI schon bewertet hat, behalten Kategorie, Zusammenfassung und „Warum“-Text in der alten Sprache. Neue Bewertungen kommen in der neuen Sprache. Um die vorhandenen umzustellen, nutzen Sie **Alle Meldungen neu bewerten**. Kategorienamen, die Sie selbst eingetragen haben, bleiben unverändert. Die interne Auffangkategorie „Sonstiges“ erscheint in der englischen Oberfläche als „Other“.

**Weitere Sprachen.** Eine Übersetzung ist eine einzelne Textdatei, benannt nach dem Sprachcode, zum Beispiel `fr.po`. Legen Sie sie in einen Ordner `lang` neben `newsboard.exe` (oder nach `%APPDATA%\newsboard\lang`) und starten Sie Newsboard neu: Die Sprache erscheint in der Liste. Nicht übersetzte Teile bleiben englisch. Wie man eine solche Datei schreibt, steht in `Translating.md` (englisch).

### 3.3 Das Rechtsklick-Menü

| Eintrag | Wirkung |
|---|---|
| Merken – mehr davon | (nur über einer Meldung) Ähnliches künftig höher einstufen. |
| Ausblenden – weniger davon | (nur über einer Meldung) Meldung verschwindet dauerhaft, Ähnliches wird seltener. |
| Jetzt aktualisieren | Feeds sofort abrufen. |
| Immer im Vordergrund | Hält das Fenster über allen anderen. |
| Einstellungen… | Wie das Zahnrad. |
| feeds.json öffnen / settings.json öffnen | Öffnet die Konfigurationsdateien (siehe 3.4). |
| Beenden | Schließt Newsboard. |

### 3.4 Weitere Optionen in der Datei `settings.json`

Einige Optionen gibt es nur in der Datei. Sie öffnen sie über Rechtsklick → „settings.json öffnen“. Es ist eine Textdatei, die Sie mit dem Editor bearbeiten. **Beenden Sie Newsboard vor dem Bearbeiten** und starten Sie es danach neu. Sonst kann es Ihre Änderungen beim nächsten Speichern überschreiben. Ungültige Werte werden ignoriert, dann gilt der Standard.

| Name | Standard (Bereich) | Wirkung |
|---|---|---|
| `refreshMinutes` | 10 (1–1440) | Wie oft die Feeds abgerufen werden, in Minuten. |
| `feedTimeoutSec` | 15 (3–120) | Wie lange auf einen Feed gewartet wird. |
| `maxItemsPerFeed` | 30 (5–200) | Wie viele Meldungen pro Feed gelesen werden. |
| `minTeaserChars` | 0 (0–2000) | Meldungen mit kürzerem Beschreibungstext werden verworfen. 0 = aus. Vorsicht, manche Feeds liefern nur Überschriften. |
| `subRows` | 6 (5–7) | Anzahl der Zeilen unter der Hauptmeldung. |
| `perCategory` | 0 (0–30) | Höchstzahl Schlagzeilen einer Kategorie auf dem Board, Hauptmeldung eingerechnet. 0 = unbegrenzt (auch in den erweiterten Einstellungen, Tuning). |
| `heroMaxAgeHours` | 24 (1–336) | Die Hauptmeldung darf höchstens so alt sein. |
| `heroHoldHours` | 3 (0–24) | So lange bleibt eine Hauptmeldung mindestens stehen. 0 = sie darf sofort wechseln. |
| `heroBreakScore` | 10 (1–10) | Ab dieser Wertung darf eine Meldung die stehende Hauptmeldung früher verdrängen. |
| `heroAgePenaltyPct` | 25 (0–100) | Altersabzug der Hauptmeldung: Hundertstel Punkte pro Stunde ab 6 Std. Alter. Alle diese Werte sind auch unter Einstellungen → Erweitert → „Stellschrauben“ änderbar. |
| `alwaysOnTop` | false | Fenster immer im Vordergrund (auch im Menü schaltbar). |
| `theme` | `"auto"` | `"auto"`, `"dark"` oder `"light"` (auch in den erweiterten Einstellungen). |
| `language` | `"auto"` | `"auto"` (folgt Windows) oder ein Sprachcode wie `"en"`, `"de"`, `"fr"`, `"pt-BR"` (auch in den erweiterten Einstellungen). Ein unbekannter Code wirkt wie `"auto"`. |
| `windowOpacity` | 74 (30–100) | Deckkraft (auch in den erweiterten Einstellungen). |
| `feedDaemon` | `"auto"` | `"never"` schaltet die Suche nach dem optionalen Feed-Hintergrunddienst ab. Newsboard holt die Feeds dann nur selbst. |
| `ai.maxBatch` | 40 (1–100) | Höchstzahl der Meldungen pro KI-Anfrage. |
| `ai.timeoutSec` | 60 (5–300) | Wartezeit auf die KI. |
| `ai.maxAgeHours` | 36 (0–720) | Ältere Meldungen werden nicht mehr an die KI geschickt (bleiben aber sichtbar, unbewertet). 0 = keine Grenze. |
| `ai.snippetChars` | 200 (0–800) | Wie viel vom Anfang des Textes an die KI geht. 0 = nur die Überschrift. Weniger spart Kosten. |
| `ai.baseUrl` | OpenAI-Adresse | Adresse eines anderen, OpenAI-kompatiblen Dienstes. |
| `ai.embeddings`, `ai.embeddingModel`, `ai.clusterThreshold` | aus | Experimentell: erkennt gleiche Geschichten zusätzlich über Textähnlichkeit. Normalerweise nicht nötig. |

Die Datei `feeds.json` enthält Ihre Feed-Liste. Sie wird vom Einstellungsfenster verwaltet, Sie können sie aber auch von Hand bearbeiten.

### 3.5 Wo liegen meine Daten, und was geht an die KI?

- **Speicherort:** `%APPDATA%\newsboard\`. Dort liegen Einstellungen, Feed-Liste, bereits gesehene Meldungen, bewertete Artikel, Klick-Verlauf und gelernte Themen. Wenn Sie den Ordner löschen, fängt Newsboard wieder bei null an.
- **Portabler Betrieb:** Liegt eine `feeds.json` direkt neben `newsboard.exe`, wird diese statt der im Ordner `%APPDATA%\newsboard\` verwendet.
- **Was die KI erhält:** pro Meldung nur Quelle, Überschrift und der Textanfang (standardmäßig 200 Zeichen). Dazu kommen Ihre Interessen und die gelernten Themenlisten. Ausgeschlossene, doppelte und als Werbung erkannte Meldungen gehen nicht hin. Mit abgeschalteter KI verlässt nichts Ihren Rechner, außer den Feed-Abrufen.
- **Kosten:** Pro Abruf geht höchstens eine gesammelte Anfrage für die neuen Meldungen raus. Der Tagesverbrauch steht in der Statuszeile.
