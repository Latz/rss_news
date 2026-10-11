# SignalGrid

SignalGrid ist ein Nachrichtenleser für Windows. Es sammelt die Schlagzeilen vieler Webseiten, Blogs und Nachrichtendienste an einem Ort und zeigt sie in einer einzigen, sehr dichten Liste. Ziel ist, in wenigen Sekunden zu sehen, was neu ist und was gerade wirklich wichtig ist, ohne zwischen vielen Seiten zu wechseln.

## Was das Programm macht

- **Sammelt Meldungen.** Es holt in regelmäßigen Abständen die neuesten Beiträge aller eingerichteten Quellen und sortiert sie nach Zeit, die neuesten oben.
- **Zeigt, was viele melden.** Berichten mehrere unabhängige Quellen über dasselbe Thema, ist das ein Hinweis auf Bedeutung. SignalGrid macht das sichtbar: Neben jeder Schlagzeile steht, von wie vielen Quellen das Thema aufgegriffen wird.
- **Merkt sich, was du gelesen hast.** Gelesene Meldungen werden blasser, ungelesene tragen einen Punkt. Wichtige Beiträge lassen sich mit einem Stern markieren und später gesammelt ansehen.
- **Hebt deine Themen hervor.** Für Wörter, die dich interessieren, etwa ein Produkt oder ein Schlagwort, leuchten passende Schlagzeilen orange auf.
- **Bewertet auf Wunsch mit KI.** Optional kann ein Sprachmodell jede Meldung nach Wichtigkeit bewerten und einordnen. Das ist standardmäßig aus. Ohne KI arbeitet das Programm rein mit der Zahl der Quellen und der Aktualität.
- **Bedienung.** Das Programm lässt sich komplett mit der Tastatur bedienen, aber auch mit der Maus.

## Was auf dem Bildschirm zu sehen ist

Der Bildschirm ist dunkel gehalten und in vier Bereiche geteilt.

### Kopfzeile oben

Sie zeigt auf einen Blick den Gesamtzustand:

- den Namen **SIGNALGRID** und die Uhrzeit,
- eine kleine Balkengrafik, wie viele Meldungen in den letzten 48 Stunden eingetroffen sind (höhere Balken heißen mehr los),
- die Zahl aller Meldungen (**STORIES**) und der ungelesenen (**UNREAD**),
- den Zustand der Quellen (**FEEDS**): wie viele funktionieren, und in Rot, wie viele gerade einen Fehler melden,
- ganz rechts einen Hinweis, wenn gerade Meldungen geholt werden.

### Links: die Quellen

Eine Liste aller Quellen, nach Themen gruppiert, zum Beispiel Technik, Entwicklung, Sicherheit und Weltgeschehen.

- Ganz oben steht **ALL** für alles und **STARRED** für die mit Stern markierten Meldungen.
- Jede Quelle hat einen farbigen Punkt als Zustandsanzeige (grün: in Ordnung, rot: Fehler, gelb: wird gerade geholt), die Zahl ihrer ungelesenen Meldungen und eine winzige Balkengrafik der letzten 24 Stunden.
- Ein Klick auf einen Eintrag zeigt nur diese Quelle, dieses Thema oder alles.

### Mitte: die Meldungen

Das ist die Hauptliste, eine Schlagzeile pro Zeile. Von links nach rechts:

- **Ungelesen-Punkt und Stern.** Ein Punkt markiert Ungelesenes. Ist ein Thema von mindestens drei Quellen aufgegriffen, ist er orange statt blau.
- **AGE.** Wie alt die Meldung ist, in Minuten, Stunden oder Tagen. Die Farbe verrät die Frische: ganz neu leuchtet orange, dann gelb, grün, blaugrün und bei Älterem ein gedämpftes Grau.
- **SOURCE.** Der Name der Quelle, jede in ihrer eigenen Farbe.
- **×.** Wie viele Quellen über dasselbe Thema berichten. Bei drei oder mehr leuchtet die Zahl orange.
- **AI.** Nur wenn die KI eingeschaltet ist: die Wichtigkeit als ganze Zahl von 1 bis 10. Ab 8 wird sie orange und fett.
- **HEADLINE.** Die Schlagzeile. Gelesene sind gedämpft, Treffer deiner Merkwörter orange.

Die ausgewählte Zeile hebt sich blau ab. Oben rechts am Rand der Liste steht, die wievielte Meldung gerade ausgewählt ist und wie viele es insgesamt gibt. Neben dem Titel der Liste erscheinen kurze Hinweise, etwa wenn nur Ungelesenes gezeigt wird, ein Suchbegriff aktiv ist oder nach einer Spalte sortiert wird.

**Sortieren.** Ein Klick auf einen Spaltentitel sortiert die Liste nach dieser Spalte, ein zweiter Klick kehrt die Reihenfolge um. Ein kleiner Pfeil zeigt, nach welcher Spalte und in welche Richtung sortiert ist. Alternativ geht es mit Tasten.

### Rechts: die Details

Zur ausgewählten Meldung erscheint hier ein Steckbrief:

- die vollständige Schlagzeile, die Quelle mit ihrem Thema, Zeitpunkt und Alter, die Webadresse,
- wie viele Quellen das Thema melden und welches Merkwort getroffen wurde,
- bei eingeschalteter KI: Wichtigkeit, Kategorie, Art der Meldung (zum Beispiel Eilmeldung oder Analyse), eine neutral umformulierte Schlagzeile und eine kurze Zusammenfassung,
- der Kurztext der Meldung,
- eine Liste **ALSO COVERED BY** mit anderen Quellen, die über dasselbe Thema berichten,
- zuunterst eine Balkengrafik, wie aktiv diese Quelle in den letzten 24 Stunden war.

Bei schmalen Fenstern verschwindet dieser Bereich zuerst, dann die Quellenliste. Mit einer Taste lässt er sich auch von Hand aus- und einblenden.

### Fußzeile unten

Ganz links steht die Betriebsart (Normal, Suche oder Befehl), daneben Meldungen des Programms wie „12 neue Meldungen“ oder ein Kurzhinweis zur Bedienung. Wird die KI genutzt, steht rechts, welches Modell arbeitet, wie viele Meldungen schon bewertet sind und wie viel Verbrauch heute angefallen ist, getrennt nach Eingabe und Ausgabe.

### Hilfe

Ein Druck auf das Fragezeichen blendet eine Übersicht aller Tasten und Befehle ein.

## Wie man damit arbeitet

Man bewegt sich mit wenigen Tasten durch die Liste, öffnet eine Meldung im Browser, markiert sie als gelesen oder mit Stern, filtert live nach einem Suchwort oder schaltet auf nur Ungelesenes um. Neue Quellen fügt man mit einem kurzen Befehl hinzu. Schriftgröße und Merkwörter lassen sich ebenfalls im Programm ändern, und alle Einstellungen bleiben beim nächsten Start erhalten.
