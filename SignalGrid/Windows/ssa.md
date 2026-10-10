# SignalGrid – ein Nachrichtenterminal für Menschen, die keine Zeit verschwenden wollen

## Die Idee

Wer heute Nachrichten verfolgt, hat ein Überangebot: Dutzende Blogs, Newsseiten und Sicherheitsmeldungen produzieren pro Tag Hunderte von Überschriften. Klassische Feed-Reader behandeln das Problem wie ein Postfach: Sie zeigen Eintrag für Eintrag an, mit viel Weißraum, großen Vorschaubildern und der Maus als Hauptwerkzeug. SignalGrid geht den entgegengesetzten Weg. Das Programm ist ein RSS/Atom-Leser für Windows, der Information so dicht wie möglich darstellt und sich ausschließlich über die Tastatur bedienen lässt – eher ein Terminal als eine Zeitungs-App. Sein Name beschreibt das Programm gut: Es soll aus dem Rauschen der Feeds das *Signal* herausfiltern und es in einem *Raster* anordnen.

## Aufbau der Oberfläche

Das Fenster ist in vier Zonen gegliedert, wie man es von Tiling-Fenstermanagern oder Bloomberg-Terminals kennt:

- **Kopfzeile:** Uhrzeit, eine Sparkline des Meldungsvolumens der letzten 48 Stunden sowie Summen für Stories, ungelesene Einträge und den Gesundheitszustand der Feeds.
- **Links – SOURCES:** Kategorien und einzelne Feeds, jeweils mit Statuspunkt (neu, lädt, ok, Fehler), Zähler für Ungelesenes und einer kleinen 24-Stunden-Sparkline, die zeigt, wie aktiv eine Quelle gerade ist.
- **Mitte – STORIES:** Die eigentliche Liste. Jede Zeile enthält das Alter der Meldung (nach „Hitze“ eingefärbt: frisch ist auffällig, alt verblasst), die Quelle, die Zahl der Quellen, die dasselbe Thema aufgreifen (`×N`), und die Überschrift. Treffer der Beobachtungsliste erscheinen orange.
- **Rechts – INTEL:** Details zur gewählten Meldung, eine Zusammenfassung, weitere Quellen zum selben Thema und die Aktivität des Feeds.
- **Unten:** Modusanzeige, Such- und Befehlszeile, Statusmeldungen.

Die Gestaltung ist bewusst dunkel und monospaced (standardmäßig Cascadia Mono); die Schriftgröße lässt sich per `+`/`-` oder `Strg`+Mausrad ändern.

## Bedienung: Vim statt Maus

Die Steuerung ist an Vim angelehnt. `j` und `k` bewegen die Auswahl, `gg` und `G` springen an Anfang und Ende, Zählpräfixe wie `5j` oder `12G` funktionieren ebenso wie `Strg-d`/`Strg-u` für halbe Seiten. Mit `h`, `l` oder `Tab` wechselt man zwischen den Bereichen. `Enter` öffnet einen Artikel im Browser und markiert ihn als gelesen; `m` schaltet den Gelesen-Status um, `s` setzt einen Stern, `u` blendet alles Gelesene aus, `n`/`N` springen zur nächsten bzw. vorigen ungelesenen Meldung, `y` kopiert den Link. Mit `/` filtert man live, mit `:` gibt man Befehle ein – etwa `:add <url> [KAT] [name]` für neue Feeds, `:watch` für Schlüsselwörter, `:sort hot|time` oder `:interval`. `?` zeigt die Hilfe. Das Ziel ist, dass die Hände nie die Tastatur verlassen und jede Aktion nur einen oder zwei Tastendrücke kostet.

## Das Herzstück: Themenabdeckung

Was SignalGrid von einem schlichten Reader unterscheidet, ist die Analyse in `analytics.nim`. Wenn mehrere unabhängige Quellen über dasselbe Ereignis berichten, ist das ein starkes Indiz für Relevanz. Das Programm macht diesen Effekt sichtbar, ganz ohne KI oder Cloud-Dienst (eine optionale KI-Bewertung kann zusätzlich zugeschaltet werden, siehe README; standardmäßig ist sie aus):

1. Jede Überschrift wird in aussagekräftige Wörter zerlegt (mindestens vier Zeichen, ohne Füllwörter wie „about“, „after“ oder „report“).
2. Zwei Meldungen gelten als zum selben Thema gehörig, wenn sie **mindestens zwei** solcher Wörter teilen – ein einzelnes gemeinsames Wort reicht bewusst nicht aus, um Zufallstreffer zu vermeiden. Über einen invertierten Index werden die Kandidaten schnell gefunden; sehr häufige Wörter (mehr als 60 Vorkommen) werden als zu generisch ignoriert.
3. Die Zahl der *verschiedenen Feeds* mit einer solchen Überschrift ergibt den `×N`-Wert. Gezählt werden nur Meldungen der letzten 48 Stunden und die neuesten 1.500 Einträge, damit der Aufwand begrenzt bleibt.
4. Für die Detailansicht („andere Quellen zum selben Thema“) kommt zusätzlich eine 256-Bit-Signatur pro Überschrift als billiger Vorfilter zum Einsatz, bevor exakt nachgeprüft wird.

Mit `w` lässt sich die Liste nach dieser Abdeckung sortieren – so landen die Themen oben, die gerade überall besprochen werden. Ergänzt wird das durch die **Watch-Liste** (`@watch nim rust cve zero-day ransomware openssl`): Meldungen, die eines der eigenen Stichwörter enthalten, werden hervorgehoben, sodass persönlich wichtige Nachrichten nicht im Strom untergehen.

## Technik und Datenhaltung

SignalGrid ist in Nim geschrieben und spricht direkt mit Win32, Direct2D und DirectWrite; es gibt keine GUI-Bibliothek, kein Framework und keine Laufzeitumgebung. Das Ergebnis ist eine einzelne ausführbare Datei von etwa 330 KB. Vier Worker-Threads holen Feeds parallel ab (mit ETag- und Last-Modified-Unterstützung, damit unveränderte Feeds nichts kosten) und melden ihre Ergebnisse per Nachricht an den UI-Thread. Der eigene Parser (`feedparse.nim`) liest RSS und Atom, und `http.nim` kümmert sich um den Netzwerkzugriff.

Konfiguration und Zustand liegen in einfachen Textdateien unter `%APPDATA%\SignalGrid`: `feeds.txt` enthält Feeds im Format `KATEGORIE | NAME | URL` sowie Direktiven für Intervall, Schrift und Watch-Liste; `cache.tsv` speichert Meldungen samt Gelesen- und Stern-Status (bis zu 5.000 Stories). Das ist transparent, versionierbar und von Hand editierbar. Die mitgelieferte Standardliste deckt Technik (Hacker News, Lobsters, Ars Technica), Entwicklung (GitHub Blog, Nim- und Rust-Blog), IT-Sicherheit (Krebs, Schneier, BleepingComputer) und Weltnachrichten (BBC, Guardian, Al Jazeera) ab.

Eine Besonderheit ist die Anbindung an den **feeddaemon**: Statt selbst Feeds zu laden, kann SignalGrid die Artikel aus der Datenbank eines gemeinsamen Hintergrunddienstes beziehen. Die Story-IDs sind dabei so gebildet, dass ein Wechsel zwischen eigenem Abruf und Daemon keine Duplikate erzeugt, und die Feed-Liste wird in beide Richtungen abgeglichen. So können mehrere Programme dieselben Quellen teilen, ohne sie doppelt abzufragen.

## Leistung als Feature

Die Geschwindigkeit ist ein erklärtes Designziel und wird in der README gemessen belegt: Ein Tastendruck braucht im Median 10 ms pro Frame – selbst mit 5.000 Stories, also unter dem Budget von 16 ms. Im Leerlauf verbraucht das Programm praktisch keine CPU-Zeit (nur ein Housekeeping-Timer alle 30 Sekunden). Der Speicherbedarf liegt bei rund 25 MB im Extremfall und bei etwa 16 MB mit einer realistischen Last. Ehrlich vermerkt ist auch, was nicht gelang: Der Kaltstart von unter 80 ms wird verfehlt (ca. 180–270 ms), da schon ein leeres Win32-Fenster hier rund 100 ms braucht. Effekte wie Acrylic oder Mica wurden bewusst weggelassen, weil sie den Speicher- und Startzeitrahmen sprengen würden. Zum Debuggen gibt es Schalter wie `--offline`, `--timing` und `--synth N`, der künstliche Meldungen erzeugt, um die Leistung unter Last zu testen.

## Fazit

SignalGrid ist ein Werkzeug mit klarer Haltung: Es will kein bequemes „Lesevergnügen“ bieten, sondern einen schnellen Überblick. Durch hohe Informationsdichte, Tastaturbedienung, Themenabdeckung über mehrere Quellen und eine persönliche Beobachtungsliste beantwortet es in Sekunden die Frage, die ein Nachrichtenleser eigentlich beantworten sollte: *Was ist gerade wichtig, und was davon betrifft mich?* Dass all das in einer winzigen, schnellen und abhängigkeitsarmen Windows-Anwendung steckt, macht den Reiz des Projekts aus – es ist ein Beispiel dafür, wie viel Nutzen sich mit wenig Code und einer konsequenten Designentscheidung erreichen lässt.
