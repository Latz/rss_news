import unittest2
import ../[cluster, similarity]

proc build(texts: seq[string]): seq[SparseVec] =
  var toks: seq[seq[string]]
  for text in texts: toks.add tokenize(text)
  let idf = buildIdf(toks)
  for text in toks: result.add vectorize(text, idf)

const
  Hour = 3600'i64
  Texts = @[
    "Bundestag beschließt Haushalt 2025",            # 0  Thema A
    "Haushalt 2025: Bundestag stimmt zu",            # 1  A
    "Bundestag verabschiedet Haushalt nach Debatte", # 2  A
    "Sturm Orkan Norddeutschland Sturmflut",         # 3  Thema B
    "Orkan Sturm trifft Norddeutschland",            # 4  B
    "Sturmflut Norddeutschland Orkan Warnung",       # 5  B
    "Neuer Prozessor Chip vorgestellt"]              # 6  Einzelgaenger

suite "Clustering":
  let v = build(Texts)
  let t = @[0'i64, Hour, 2 * Hour, 0, Hour, 3 * Hour, Hour]

  test "Links respektieren Schwelle und Zeitfenster":
    let links = similarLinks(v, t, 0.3, 72 * Hour)
    for link in links:
      check link.a < link.b
      check link.sim >= 0.3'f32
    # Zeitfenster 30 Minuten: nur gleichzeitige Paare (3 und 0 etc. sind nie aehnlich)
    check similarLinks(v, t, 0.3, Hour div 2).len == 0

  test "Average-Linkage trennt Themen und markiert Rauschen":
    let labels = averageLinkage(v.len, similarLinks(v, t, 0.3, 72 * Hour), 0.15, 3)
    check labels[0] == labels[1]
    check labels[1] == labels[2]
    check labels[3] == labels[4]
    check labels[4] == labels[5]
    check labels[0] != labels[3]
    check labels[0] >= 0 and labels[3] >= 0
    check labels[6] == -1

  test "Deterministisch":
    check similarLinks(v, t, 0.3, 72 * Hour) == similarLinks(v, t, 0.3, 72 * Hour)

  test "Top-k-Pruning":
    let links = @[(a: 0'i32, b: 1'i32, sim: 0.9'f32), (a: 0'i32, b: 2'i32, sim: 0.8'f32),
      (a: 0'i32, b: 3'i32, sim: 0.4'f32)]
    let kept = pruneTopK(links, 4, 1)
    # Knoten 3 behaelt seine einzige Kante, Knoten 0 seine staerkste
    check kept.len == 3 or kept.len == 2
    check (a: 0'i32, b: 1'i32, sim: 0.9'f32) in kept

suite "Top-k je Knoten":
  test "Individuelles k pro Knoten":
    let links = @[(a: 0'i32, b: 1'i32, sim: 0.9'f32), (a: 0'i32, b: 2'i32, sim: 0.8'f32),
      (a: 0'i32, b: 3'i32, sim: 0.7'f32), (a: 1'i32, b: 2'i32, sim: 0.6'f32)]
    # Nur Knoten 0 behaelt Kanten: seine k staerksten
    check pruneTopK(links, 4, [3, 0, 0, 0]).len == 3
    check pruneTopK(links, 4, [1, 0, 0, 0]) == @[(a: 0'i32, b: 1'i32, sim: 0.9'f32)]
    check pruneTopK(links, 4, [0, 0, 0, 0]).len == 0
    # Jeder Knoten behaelt seine staerkste Kante: (1,2) faellt weg
    check pruneTopK(links, 4, [1, 1, 1, 1]).len == 3

suite "Average-Linkage":
  test "Vollstaendig verbundenes Dreieck wird ein Cluster":
    let links = @[(a: 0'i32, b: 1'i32, sim: 0.6'f32), (a: 0'i32, b: 2'i32, sim: 0.5'f32),
      (a: 1'i32, b: 2'i32, sim: 0.55'f32)]
    check averageLinkage(3, links, 0.15, 3) == @[0, 0, 0]

  test "Eine Kette A-B-C-D zerfaellt statt zu einem Cluster zu verschmelzen":
    # Jedes Nachbarpaar ist verwandt (0,35), entfernte Paare sind es nicht
    let links = @[(a: 0'i32, b: 1'i32, sim: 0.35'f32), (a: 1'i32, b: 2'i32, sim: 0.35'f32),
      (a: 2'i32, b: 3'i32, sim: 0.35'f32), (a: 3'i32, b: 4'i32, sim: 0.35'f32),
      (a: 4'i32, b: 5'i32, sim: 0.35'f32)]
    let labels = averageLinkage(6, links, 0.15, 3)
    # Single-Link (DBSCAN) haette alle 6 verbunden; hier darf kein Cluster 6 Mitglieder haben
    var counts: array[8, int]
    for label in labels:
      if label >= 0: inc counts[label]
    for count in counts: check count < 6

  test "Kleine Cluster unter der Mindestgroesse werden -1":
    let links = @[(a: 0'i32, b: 1'i32, sim: 0.8'f32)]
    check averageLinkage(3, links, 0.15, 3) == @[-1, -1, -1]
    check averageLinkage(3, links, 0.15, 2) == @[0, 0, -1]

  test "Deterministisch und nach kleinstem Mitglied nummeriert":
    let links = @[(a: 3'i32, b: 4'i32, sim: 0.7'f32), (a: 3'i32, b: 5'i32, sim: 0.6'f32),
      (a: 4'i32, b: 5'i32, sim: 0.65'f32), (a: 0'i32, b: 1'i32, sim: 0.7'f32),
      (a: 0'i32, b: 2'i32, sim: 0.6'f32), (a: 1'i32, b: 2'i32, sim: 0.65'f32)]
    let linkage = averageLinkage(6, links, 0.15, 3)
    check linkage == averageLinkage(6, links, 0.15, 3)
    check linkage == @[0, 0, 0, 1, 1, 1]

suite "Link-Test":
  test "Ein gemeinsamer Zufallsbegriff reicht nicht":
    let vectors = build(@["Trump besucht Fabrik in Ohio", "Trump kuendigt Zoelle fuer Stahl an"])
    let stats = similarityStats(vectors[0], vectors[1])
    check stats.shared == 1
    check not isMeaningfulLink(stats, 0.1)

  test "Drei gemeinsame Begriffe genuegen":
    let vectors = build(@["Trump meldet Energie Waffenruhe", "Trump verkuendet Energie Waffenruhe Ukraine"])
    check similarityStats(vectors[0], vectors[1]).shared >= 3
    check isMeaningfulLink(similarityStats(vectors[0], vectors[1]), 0.3)

  test "Zwei gemeinsame Namen brauchen deutlich hoehere Aehnlichkeit":
    let stats = (sim: 0.32'f32, shared: 2, strongest: 0.39'f32)
    check not isMeaningfulLink(stats, 0.30)                 # "Donald Trump" in zwei Geschichten
    check isMeaningfulLink((sim: 0.42'f32, shared: 2, strongest: 0.39'f32), 0.30)
    check not isMeaningfulLink((sim: 0.45'f32, shared: 1, strongest: 0.40'f32), 0.30)
