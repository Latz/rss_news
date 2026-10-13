# Aufgabe: Gleichstände bei der Headline-Bewertung beheben (`src/ai.nim`)

## Problemstellung

Bei der Bewertung und Sortierung der News-Headlines treten extrem viele Gleichstände (Ties) auf. Viele Stories
landen auf denselben Rohwerten (z. B. 9.2, 8.5) und stehen im UI auf denselben Stufen.

Die Skala auf 1–100 aufzubohren oder den harten Clamp aufzuheben, reicht nicht aus. Diskrete KI-Scores (1–10)
erzeugen in Kombination mit groben Boni (Cross-Source, Frische, Content-Type) weiterhin identische Werte.

## Ziel

Ein deterministisches, zweistufiges Sortier- und Skalierungssystem, das

1. **Gleichstände im Code vollständig eliminiert** (exakte, stabile Sortierung) und
2. **die visuelle Skala 1–100 fein abgestuft nutzt**, ohne dass der KI-Prompt oder der TSV-Cache geändert werden müssen.

---

## 1. Konzept

### A. Tie-Breaking und lexikografische Sortierung (intern)

Zur Sortierung dient ein zusammengesetztes Vergleichskriterium. Damit die Stufen 2–4 wirklich greifen, wird der
Score zuerst auf eine feste Genauigkeit gerundet (**Score-Bucket**, 0.01). Ohne Rundung wären zwei Float-Werte
praktisch nie exakt gleich, und Quellenzahl und Zeit würden nie entscheiden.

Die Prioritätenkette:

| Rang | Kriterium | Richtung |
|------|-----------|----------|
| 1 | Ungeclampter `effScore` (Float): `aiScore + crossSourceBonus + freshnessBonus + extraBonus`, gerundet auf 0.01 | absteigend |
| 2 | Anzahl der Cross-Source-Quellen | mehr Quellen = höherer Rang |
| 3 | Exakte Publikationszeit | jüngere Story = höherer Rang |
| 4 | URL (finaler Anker) | aufsteigend |

Stufe 4 ist rein deterministisch und macht die Ordnung total: Zwei verschiedene Stories haben nie dieselbe Position,
und die Reihenfolge ist bei jedem Lauf identisch. Ein Hash-Jitter ist nicht nötig, da er bei Gleichstand die
Stufen 2 und 3 überstimmen würde.

### B. Display-Skalierung (1–100 per weicher Kompression)

Für die Anzeige (`effInt` bzw. UI-Darstellung) wird der ungeclampte `effScore` (Rohwert bis ca. 14.0) durch eine
monotone, weiche Kompression auf 1–100 abgebildet:

- Für `raw <= 8.0`: linear, `raw * 10`.
- Für `raw > 8.0`: asymptotisch, `8.0 + 2.0 * (1 - exp(-(raw - 8.0) / 2.5))`.

Das Ergebnis wird mit 10 multipliziert, gerundet und auf `1..100` geclampt.

---

## 2. Implementierung in Nim

### Schritt 1: Ungeclampter `effScore` und Score-Bucket

Anpassung der Logik in `src/ai.nim` (ca. ab Zeile 555):

- Den harten Clamp `min(10.0)` beim Sortierwert entfernen (Untergrenze 1.0 bleibt).
- Den Score-Bucket für den Vergleich bereitstellen:

```nim
proc sortBucket(raw: float): int =
  ## Score auf 0.01 gerundet, damit Beinahe-Gleichstände in die Tie-Breaker fallen
  int(round(raw * 100.0))
```

### Schritt 2: Mehrstufiger Comparator

Der Sortieralgorithmus geht lexikografisch vor (ersetzt den Vergleich in `signalgrid.nim`, `eff[a] != eff[b]`):

```nim
proc compareStories*(a, b: Story, effA, effB: float): int =
  # 1. Hauptkriterium: Score-Bucket, absteigend
  let ba = sortBucket(effA)
  let bb = sortBucket(effB)
  if ba != bb:
    return cmp(bb, ba)

  # 2. Tie-Breaker: Anzahl der Quellen, absteigend
  if a.cover != b.cover:
    return cmp(b.cover, a.cover)

  # 3. Tie-Breaker: Frische/Zeitstempel, neuester zuerst
  if a.t != b.t:
    return cmp(b.t, a.t)

  # 4. Finaler Anker: URL-Vergleich
  return cmp(a.link, b.link)
```

Die Feldnamen entsprechen `Story` in `src/types.nim` (`cover`, `t`, `link`).

### Schritt 3: Mindestscore-Vergleich

`hiddenByAi` und `--min-ai` vergleichen weiter über `effInt`. Das Ausblenden bleibt vom Sortieren getrennt.

### Schritt 4: UI-Skalierung auf 1–100 (`formatDisplayScore`)

Rechenlogik für die visuelle Ausgabe:

```nim
import std/math

proc formatDisplayScore*(rawScore: float): int =
  ## Mappt den ungeclampten Rohwert (bis ~14.0) auf die UI-Skala 1..100
  let compressed = if rawScore <= 8.0:
                     rawScore
                   else:
                     8.0 + 2.0 * (1.0 - exp(-(rawScore - 8.0) / 2.5))

  result = clamp(round(compressed * 10.0).int, 1, 100)
```

### Schritt 5: Filter-Parameter anpassen

Konfigurationsparameter und CLI-Optionen (`@aiminscore`, `:ai min`, `--min-ai`) erwarten nun den Bereich 1–100.

**Abwärtskompatibilität:** Ist ein gelesener Wert kleiner als 10 (z. B. aus alten Configs), wird er automatisch
mit 10 multipliziert (z. B. 7 → 70).

---

## 3. Akzeptanzkriterien / Tests

- [ ] **Keine identischen Ränge:** Haben zwei Stories denselben Score-Bucket, entscheiden Quellenzahl, Zeit und
      zuletzt die URL. Die Reihenfolge ist eindeutig.
- [ ] **Tie-Breaker greifen:** Zwei Stories mit Roh-Scores, die sich erst nach der dritten Nachkommastelle
      unterscheiden, werden nach Quellenzahl und Zeit sortiert.
- [ ] **Keine Sprünge:** Bei mehrmaligem Ausführen bleibt die Sortierung identischer Feeds zu 100 % deterministisch.
- [ ] **Volle Skalenausnutzung:** Im UI werden Werte fein abgestuft angezeigt (z. B. 70 bis 100), statt dass viele
      Stories bei 10 klemmen.
- [ ] **Cache-Integrität:** KI-Prompt, `.cache.tsv` und die ursprüngliche KI-Bewertung bleiben unangetastet.
