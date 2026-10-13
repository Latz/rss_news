# Einschätzung zum Plan in `sortierung.md`

Stand: Plan nur beschrieben, nichts umgesetzt. Umsetzung später. Branch: `ai-score-100`.

## Fazit

Der Plan ist solide, löst aber vermutlich nicht das eigentliche Problem. Gemeldet war: *sehr viele Headlines mit 10, 9 oder 8*
(siehe `bewertung.md`). Der Plan beseitigt Gleichstände in der Reihenfolge, nicht die Inflation hoher Bewertungen.

## Was gut ist

- Der harte Clamp bei 10 ist die Hauptursache für das Plateau und entfällt.
- Die Sortierung wird deterministisch (URL als letzter Anker).
- Prompt, `.cache.tsv` und Speicherformat bleiben unangetastet, das Risiko ist klein.

## Wo der Plan zu kurz greift

- **Die Anzahl hoher Bewertungen bleibt gleich.** Die weiche Kompression bildet Rohwerte von 8 bis 14 auf etwa 80 bis 98 ab.
  Das streut die Stories, aber es sind danach genauso viele „hoch“ wie vorher, nur mit feinerer Zahl.
  Ursache sind KI-Werte um 7–8 plus bis zu +4 gestapelte Boni (Cross-Source +2, Frische +1, Breaking/Analysis +1).
- **Gleichstände sind in der Praxis selten.** `effScore` ist ein Float mit sekundengenauer Frische. Außerhalb des Clamps gibt es
  kaum exakte Gleichstände. Score-Bucket und Comparator-Stufen 2–4 greifen daher meist nicht. Sie schaden nicht, sind aber Aufwand für einen seltenen Fall.
- **Abwärtskompatibilität unscharf.** „Werte unter 10 mal 10“ lässt offen, ob `@aiminscore 10` jetzt 10 oder 100 bedeutet.
  Besser ein klarer Schnitt: ab jetzt nur 0–100, und `build/feeds.txt` (`@aiminscore 7` → `70`) wird direkt angepasst.

## Empfehlung

1. **Boni deckeln:** zusammen höchstens +2 statt bis zu +4. Wirkt direkt gegen die Inflation.
2. **Erst messen:** Verteilung in `.cache.tsv` auswerten (Anteil über 8, jeweils KI-Score allein und mit Boni).
   Daran sieht man, ob die KI oder die Boni das Problem sind.
3. **Prompt kalibrieren:** Quote wie „höchstens 5 % mit 9 oder mehr“. Wirkt nur auf neu bewertete Stories.
4. Clamp entfernen und Anzeige auf 1–100 umstellen (wie in `sortierung.md`), den Comparator aber auf den reinen Score-Vergleich vereinfachen.

## Reihenfolge bei der Umsetzung

1. Verteilung im Cache messen.
2. Boni deckeln, Clamp entfernen, Anzeige 1–100 mit weicher Kompression.
3. `@aiminscore`, `:ai min`, `--min-ai` auf 0–100, `build/feeds.txt` anpassen.
4. Tests (`tests/test_ai.nim`) und `README.md` nachziehen.
5. Optional: Prompt-Quote, wenn die Messung zeigt, dass die KI selbst zu hoch bewertet.
