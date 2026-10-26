## Qualitaet der Verbindungen: echte Schlagzeilen aus verschiedenen Quellen mit Soll-Gruppen.
## Kein Cluster darf Artikel verschiedener Gruppen mischen; gleiche Meldungen
## verschiedener Quellen sollen zusammenfinden.
import std/[sets, strutils, tables]
import unittest2
import ../graph

type Item = tuple[group: string, feed: int, title: string, summary: string]

const T0 = 1_800_000_000'i64

const Corpus: seq[Item] = @[
  # Saudi-Arabien / Riad / Huthis
  ("saudi", 5, "Donald Trump nach Angriff auf Saudi-Arabien: »Wir handeln schnell«", ""),
  ("saudi", 5, "Angriff auf Flughafen in Riad verhindert Katherina Reiches Rückreise", ""),
  ("saudi", 1, "Angriffe auf Saudi-Arabien: Huthis drohen mit weiterer Eskalation", ""),
  ("saudi", 2, "Saudi-Arabien: Katherina Reiche sitzt wegen Angriffen in Riad fest", ""),
  ("saudi", 1, "Krieg in der Golfregion: Tote bei Angriff auf Flughafen von Riad", ""),
  ("saudi", 4, "Krieg im Nahen Osten - Erneuter Angriff auf den Flughafen von Riad mit mehreren Verletzten, Huthi-Miliz bekennt sich zu Attacken", ""),
  ("saudi", 2, "Iran-Krieg: Huthi greifen erneut saudische Flughäfen mit Raketen an", ""),
  ("saudi", 5, "Saudi-Arabien: Huthis greifen erneut Flughäfen mit Raketen an", ""),
  # CDU-Klausur
  ("cdu", 5, "Friedrich Merz und die CDU-Präsidiumsklausur: Was folgt aus dem Wahl-»Desaster« im Osten?", ""),
  ("cdu", 1, "CDU berät in Präsidiumsklausur über Wege aus der Krise", ""),
  ("cdu", 4, "Berlin - CDU berät über Wege aus der Krise - Hoppermann: \"Klausur ist keine Wunderwaffe\"", ""),
  ("cdu", 1, "Klausur des CDU-Präsidiums: Kanzler Merz vor schwieriger Aufgabe", ""),
  # Energie-Waffenruhe
  ("waffenruhe", 1, "Trump meldet \"Energie-Waffenruhe\" zwischen Russland und Ukraine", ""),
  ("waffenruhe", 1, "US-Präsident Trump teilt angebliche \"Energie-Waffenruhe\" zwischen Ukraine und Russland mit", ""),
  ("waffenruhe", 1, "Russland greift trotz angeblicher \"Energie-Waffenruhe\" weiter Anlagen an", ""),
  ("waffenruhe", 2, "Donald Trump: Trump überrascht mit »Energiewaffenruhe« zwischen Russland und Ukraine", ""),
  # Sands / Friedenspreis
  ("sands", 1, "Friedenspreisträger Sands kritisiert deutsches Schweigen zu Vorgehen Israels", ""),
  ("sands", 1, "Jurist und Autor Philippe Sands erhält den Friedenspreis des Deutschen Buchhandels", ""),
  ("sands", 4, "Frankfurt - Philippe Sands erhält Friedenspreis des Deutschen Buchhandels", ""),
  # Die Toten Hosen
  ("hosen", 1, "Abschiedskonzert der Toten Hosen in Buenos Aires", ""),
  ("hosen", 4, "Buenos Aires - Die Toten Hosen verabschieden sich mit emotionalem Konzert von ihren Fans in Argentinien", ""),
  # Freiburg
  ("freiburg", 5, "Fußball-Bundesliga: SC Freiburg siegt gegen FC Schalke 04 und ist Tabellenführer", ""),
  ("freiburg", 1, "Keisuke Goto köpft SC Freiburg gegen Schalke an die Spitze", ""),
  ("freiburg", 4, "Fußball-Bundesliga - SC Freiburg gewinnt in Unterzahl und übernimmt die Tabellenführung", ""),
  # Formel 1
  ("f1", 1, "Formel 1: Max Verstappen mit Sieg-Premiere in Singapur", ""),
  ("f1", 5, "Formel 1 in Singapur: Max Verstappen gewinnt, Strategiepatzer bei Ferrari, Kimi Antonelli mit Matchball", ""),
  ("f1", 4, "Formel 1 - Verstappen gewinnt Grand Prix in Singapur", ""),
  # Einzelmeldungen derselben Zeit (duerfen mit niemandem verbunden sein)
  ("solo1", 1, "Der beste Staubsauger-Roboter für Allergiker im Test", ""),
  ("solo2", 2, "Neue Studie: Warum Katzen so viel schlafen", ""),
  # Uebersichts-Beitrag, dessen Beschreibung mehrere Themen nennt (Bruecken-Artikel)
  ("roundup", 1, "tagesschau 20:00 Uhr",
    "Angriff auf Riad, Friedenspreis für Sands, Abschied der Toten Hosen, CDU-Klausur."),
  # Serie mit gleichem Kopf: verschiedene Folgen duerfen sich nicht verbinden
  ("serie1", 3, "heise-Angebot: iX-Workshop: Aufgaben eines Informationssicherheitsbeauftragten", ""),
  ("serie2", 3, "heise-Angebot: iX-Workshop: Penetrationstests für Webanwendungen", ""),
  ("serie3", 3, "heise-Angebot: iX-Workshop: Docker und Kubernetes Grundlagen", ""),
  # Tagesuebersicht mit mehreren Themen (Sammelbeitrag)
  ("tag", 3, "Freitag: Angriff auf Riad, Verstappen in Singapur, Erbschaftsteuer", ""),
  # Wiederkehrende Sendung derselben Quelle
  ("show", 1, "tagesthemen", "Themen: CDU-Klausur, Angriff auf Riad"),
  ("show", 1, "tagesthemen", "Themen: Formel 1, Toten Hosen")]

proc buildCorpus(): tuple[g: Graph, group: Table[int64, string]] =
  var arts: seq[ArticleRec]
  for i, item in Corpus:
    let id = 100 + i.int64
    arts.add ArticleRec(id: id, feedId: item.feed, title: item.title, summary: item.summary,
      published: T0 + i.int64 * 600)
    result.group[id] = item.group
  result.g = buildGraph(arts, defaultParams())

suite "Qualitaet der Verbindungen":
  let (g, group) = buildCorpus()

  test "Kein Cluster mischt verschiedene Themen":
    check g.clusters.len >= 4
    for cluster in g.clusters:
      var groups = initHashSet[string]()
      for member in cluster.members: groups.incl group[g.nodes[member].id]
      check groups.len == 1

  test "Gleiche Meldungen verschiedener Quellen finden zusammen":
    for name in ["saudi", "waffenruhe", "freiburg", "f1"]:
      var clusters = initHashSet[int32]()
      var members = 0
      for n in g.nodes:
        if group[n.id] == name:
          inc members
          if n.cluster >= 0: clusters.incl n.cluster
      check clusters.len == 1   # alle Artikel des Themas in genau einem Cluster
      check members >= 3

  test "Bruecken-Artikel und Sendungen bleiben isoliert":
    for i, n in g.nodes:
      if group[n.id] in ["roundup", "show", "solo1", "solo2", "tag"]:
        check n.cluster < 0
        for edge in g.edges:
          check edge.a.int != i and edge.b.int != i

  test "Keine Kante verbindet verschiedene Themen":
    for edge in g.edges:
      check group[g.nodes[edge.a].id] == group[g.nodes[edge.b].id]

  test "Folgen einer Serie verbinden sich nicht durch den gemeinsamen Kopf":
    for edge in g.edges:
      check not group[g.nodes[edge.a].id].startsWith("serie")

  test "Netz ist schlank: hoechstens 3 Kanten je Knoten im Schnitt":
    check g.edges.len * 2 <= g.nodes.len * 3

  test "Eng verwandte Paare sind verbunden, auch wenn sie keinen Cluster bilden":
    proc linked(graph: Graph, group: Table[int64, string], name: string): bool =
      for edge in graph.edges:
        if group[graph.nodes[edge.a].id] == name and group[graph.nodes[edge.b].id] == name: return true
    check linked(g, group, "sands")   # "Philippe Sands erhaelt Friedenspreis" (zwei Quellen)
    check linked(g, group, "hosen")   # Toten Hosen in Buenos Aires (zwei Quellen)
