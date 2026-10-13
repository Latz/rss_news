# Bewertung: zu viele Headlines mit 8, 9 und 10

## Problem

Sehr viele Headlines stehen bei 10, 9 oder 8. Oben in der Liste lässt sich die Rangfolge kaum noch unterscheiden.

## Ursachen (Stand `src/ai.nim`)

- **Boni stapeln sich.** `effScore` (ca. Z. 555) addiert zum KI-Score (1–10, zwei Dezimalen) mehrere Boni:
  Cross-Source bis +2, Frische bis +1 (neue Story, nach 6 h abgebaut) und +1 für Breaking/Analysis.
  Ein KI-Score von 7–8 landet damit leicht bei 10.
- **Harter Clamp bei 10** (Z. 564). Alle Stories, die rechnerisch 10 oder mehr erreichen, sind exakt gleich bewertet.
  Es entsteht ein Plateau; die Reihenfolge entscheidet dort nur noch Quellenzahl und Zeit.
- **Grobe Anzeige.** `effInt` (Z. 568) rundet auf ganze Zahlen 1–10. Die Oberfläche hat nur zehn Stufen,
  und die obersten sind überfüllt.
- **Hohe KI-Werte plus Mehrfachabdeckung.** Die KI vergibt oft hohe Werte (Prompt-Bänder 9–10 und 7–8).
  Viele Feeds, auch mehrsprachige, melden dieselben Ereignisse, deshalb greift der Cross-Source-Bonus häufig.
- **Mindestscore.** Mit `@aiminscore 7` bleibt in der sichtbaren Liste fast nur 7–10 übrig.

## Lösungsrichtung

- **Intern feiner rechnen:** den Clamp bei 10 entfernen und den Rohwert (bis etwa 14) zum Sortieren nutzen.
  Damit gibt es keine Gleichstände mehr.
- **Anzeige auf 1–100:** eine monotone, weiche Kompression des Rohwerts.
  `raw <= 8` bleibt unverändert, darüber gilt `8 + 2 * (1 - exp(-(raw - 8) / 2.5))`, danach mal 10 gerundet.
  Die Asymptote liegt bei 100, es entsteht kein Plateau.
  Beispiele: Rohwert 10 → 91, 12 → 96, 14 → 98.
- **Unverändert bleiben:** KI-Skala (1–10), Prompt, `Story.score` und `.cache.tsv`. Es gibt keine Cache-Migration.
- **Mindestscore auf 0–100:** `@aiminscore`, `:ai min` und `--min-ai` (aus 7 wird 70).

## Verworfene Alternativen

- Prompt mit harter Quote (z. B. höchstens 5 % mit 9 oder mehr). Wirkt nur auf neu bewertete Stories.
- Quellen- und Themenmix per Re-Ranking in den Top-Plätzen.
- Perzentil-Anzeige (Zahl aus dem Rang unter den sichtbaren Stories).

## Betroffene Stellen

`src/ai.nim` (`effScore`, `effInt`, neue `displayScore`), `src/signalgrid.nim` (Mindestscore-Bereich,
Listenspalte, INTEL), `tests/test_ai.nim`, `README.md`, `build/feeds.txt`.

## Status

Beschrieben, noch nicht umgesetzt. Branch: `ai-score-100`.
