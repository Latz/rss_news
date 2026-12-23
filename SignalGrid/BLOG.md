# SignalGrid statt klassischer Feedreader: Eine funktionale und methodische Analyse

Herkömmliche Feedreader basieren auf dem Paradigma des E-Mail-Posteingangs: Eingehende Meldungen werden als chronologische, voneinander isolierte Listenelemente dargestellt. Bei einer geringen Zahl von Quellen ist dieses Modell zweckmäßig. Bei Dutzenden oder Hunderten Feeds skaliert der Ansatz jedoch nicht: Der Zeitaufwand zur Sichtung wächst linear mit der Anzahl der Abonnements, während das Signal-zu-Rausch-Verhältnis sinkt.

SignalGrid ersetzt das Posteingangsmodell durch ein spezialisiertes Triage-System. Es dient nicht dem Lesen von Texten, sondern der zeitkritischen Selektion relevanter Ereignisse.

---

## 1. Das Problem herkömmlicher Reader: Lineare Redundanz

Wenn ein relevantes Ereignis eintritt, berichten mehrere abonnierten Quellen zeitgleich darüber. In einem Standard-Reader erzeugt dies $N$ separate Einträge für ein einziges Ereignis:

```
[Klassischer Reader]
09:15  Quelle A: "Unternehmen X kündigt Produkt Y an"
09:20  Quelle B: "Produkt Y von Unternehmen X vorgestellt"
09:22  Quelle C: "Neues Produkt Y angekündigt"
09:30  Quelle D: "Details zu Produkt Y"
```

Der Nutzer muss vier Einträge lesen, geistig abgleichen und manuell als gelesen markieren. 

SignalGrid aggregiert diese Meldungen auf der Darstellungsebene:
- Identische Ereignisse werden zu einem Haupteintrag zusammengefasst.
- Ein Indikator dokumentiert die Anzahl der berichtenden Quellen (`×4`).
- Im Detailbereich werden alle beteiligten Quellen und Zeitpunkte referenziert.

Der Bearbeitungsaufwand sinkt pro Ereignis von $O(N)$ auf $O(1)$.

---

## 2. Relevanz durch Quellenkonvergenz statt Chronologie

Standard-Reader ordnen Artikel rein nach Veröffentlichungszeitpunkt. Wichtige Strukturbrüche und triviale Füllartikel stehen auf derselben Hierarchiestufe.

SignalGrid nutzt die Quellenabdeckung als objektiven Indikator für Relevanz:
1. **Konvergenz:** Wenn unabhängige Publikationen denselben Sachverhalt aufgreifen, steigt die statistische Wahrscheinlichkeit einer übergeordneten Relevanz.
2. **Gewichtete Sortierung:** Ein integriertes Ranking kombiniert die Quellenanzahl mit der zeitlichen Frische. Das System priorisiert Ereignisse, die sowohl neu sind als auch von mehreren Seiten bestätigt werden.
3. **Visuelle Dekodierung:** Das Alter einer Meldung wird über einen Farbverlauf codiert, nicht über Text. Das Auge erfasst Aktualität und Dringlichkeit ohne Leseprozess.

---

## 3. Informationsdichte vs. Leseansicht

Klassische Reader verwenden kartenbasierte Oberflächen mit Vorschaubildern, Zusammenfassungen und großzügigen Abständen. Dadurch passen selten mehr als 5 bis 8 Einträge gleichzeitig auf den Bildschirm. Dies erzwingt permanentes Scrollen.

SignalGrid trennt **Triage** (Auswahl) strikt vom **Konsum** (Lesen):
- Die Übersicht zeigt ausschließlich Schlagzeilen in einem dichten, einzeiligen Raster.
- Bis zu 50 Schlagzeilen sind ohne Scrollbewegung gleichzeitig im Blickfeld.
- Das Lesen des Volltexts wird vollständig an den Webbrowser ausgelagert. SignalGrid hält keine internen Leseansichten vor und vermeidet jeden Kontextwechsel innerhalb der Übersicht.

---

## 4. Tastaturgesteuerte Arbeitsabläufe

Die Interaktion mit GUI-basierten Readern basiert primär auf Mausbewegungen: Zielen auf Listenelemente, Öffnen von Menüs, Klicks auf Schaltflächen zum Schließen oder Markieren. Bei Hunderten Meldungen summiert sich dieser motorische Aufwand zu einer signifikanten Latenz.

SignalGrid folgt dem modalen Bedienkonzept strukturierter Editoren:
- **Navigation:** Bewegung erfolgt zeilen- oder seitenweise über Richtungs- und Zifferntasten (`j`, `k`, `5j`, `Ctrl-d`, `gg`, `G`).
- **Triage-Aktionen:** Ein Tastendruck öffnet den Artikel extern (`Enter`), markiert den Status (`m`), schaltet auf Ungelesenes um (`u`) oder verwirft alle sichtbaren Meldungen (`M`).
- **Suche:** Ein Tastendruck (`/`) initiiert eine Echtzeit-Filterung über die gesamte Liste.

Der Nutzer steuert den Selektionsprozess unterbrechungsfrei über die Tastatur.

---

## 5. Deterministischer Ausschluss unerwünschter Muster

In herkömmlichen Readern müssen unerwünschte Themen (z. B. bestimmte Produktkategorien, Meinungsbeiträge oder Werbeformate) jedes Mal manuell übersprungen werden.

SignalGrid bietet konfigurierbare Ausschlussregeln auf Basis von Schlüsselwörtern und regulären Ausdrücken:
- Muster wie `/^Show HN:/` oder `/\b(krypto|gewinnspiel)\b/` entfernen passende Einträge vor dem Aufbau der Ansicht.
- Die gefilterten Meldungen erscheinen an keiner Stelle in der Arbeitsliste und beanspruchen weder Aufmerksamkeit noch Interaktionszeit.
- Gleichzeitig heben Watchlists relevante Fachbegriffe in der Ansicht farblich hervor.

---

## Zusammenfassung

| Dimension | Klassischer Feedreader | SignalGrid |
|---|---|---|
| **Zweck** | Artikel lesen und stöbern | Ereignisse filtern und priorisieren |
| **Organisation** | Chronologischer Posteingang | Dynamisches Relevanz- und Quellen-Clustering |
| **Bildschirmdichte** | Gering (5–8 Einträge/Viewport) | Hoch (30–60 Einträge/Viewport) |
| **Mehrfachmeldungen** | $N$ separate Einträge | 1 Eintrag mit Quellenzähler (`×N`) |
| **Steuerung** | Maus / Klicks | Modale Tastaturbefehle |
| **Verweildauer** | Lang (Lesen im Reader) | Minimal (Triage in Sekunden, Lesen im Browser) |

SignalGrid eignet sich für Nutzer, die RSS nicht als Magazin betrachten, sondern als unstrukturierten Datenstrom, der mit minimalem Zeitaufwand auf verifizierte Ereignisse reduziert werden muss.
