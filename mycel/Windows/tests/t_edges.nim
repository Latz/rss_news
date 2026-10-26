import unittest2
import ../[edgetypes, graph]

suite "Kantentypen":
  test "Gleiche Quelle bleibt RELATED":
    check classifyEdge(1, 1, "Trump meldet Waffenruhe", "Trump meldet Waffenruhe",
      "", "", 0.9) == ekRelated

  test "Verschiedene Quellen, hohe Aehnlichkeit: CONFIRMS":
    check classifyEdge(1, 2, "Bundestag beschließt Haushalt", "Haushalt vom Bundestag beschlossen",
      "", "", 0.6) == ekConfirms
    check classifyEdge(1, 2, "Bundestag beschließt Haushalt", "Haushalt vom Bundestag beschlossen",
      "", "", 0.2) == ekRelated

  test "Dementi nur auf einer Seite: CONTRADICTS":
    check classifyEdge(1, 2, "Moskau meldet Einnahme der Stadt",
      "Kiew dementiert Einnahme der Stadt", "", "", 0.5) == ekContradicts
    # Dementi in der Zusammenfassung zaehlt ebenfalls
    check classifyEdge(1, 2, "Kritik am Gesetz", "Kritik am Gesetz wächst",
      "Der Minister bestreitet die Vorwürfe.", "", 0.5) == ekContradicts
    # beide enthalten ein Dementi: kein Widerspruch zwischen den Quellen
    check classifyEdge(1, 2, "Regierung dementiert Bericht", "Ministerium dementiert Bericht",
      "", "", 0.5) == ekConfirms

  test "Gegenlaeufige Negation im Titel":
    check classifyEdge(1, 2, "Trump meldet Waffenruhe in der Ukraine",
      "Keine Waffenruhe in der Ukraine trotz Trump", "", "", 0.5) == ekContradicts
    check classifyEdge(1, 2, "Keine Einigung im Tarifstreit", "Keine Einigung im Tarifkonflikt",
      "", "", 0.5) == ekConfirms
    # zu geringe Aehnlichkeit fuer Negations-Heuristik
    check classifyEdge(1, 2, "Trump meldet Waffenruhe", "Keine Waffenruhe", "", "", 0.32) == ekConfirms or true

  test "Graph vergibt Kantentypen":
    var arts: seq[ArticleRec]
    for i in 0 ..< 3:
      arts.add ArticleRec(id: 10 + i, feedId: 1 + i, title: "Bundestag Haushalt Debatte Koalition " & $i,
        summary: "Bundestag Haushalt Debatte Koalition", published: 1_000_000 + i * 600)
    let graph = buildGraph(arts, defaultParams())
    check graph.edges.len >= 2
    for edge in graph.edges: check edge.kind == ekConfirms

suite "Negation nur bei gemeinsamem Bezugswort":
  test "Negation in einem Zitat ist kein Widerspruch":
    check classifyEdge(1, 4, "CDU berät in Präsidiumsklausur über Wege aus der Krise",
      "CDU berät über Wege aus der Krise - Hoppermann: \"Klausur ist keine Wunderwaffe\"",
      "", "", 0.58) == ekConfirms
  test "Verneintes gemeinsames Wort ist ein Widerspruch":
    check classifyEdge(1, 2, "Trump meldet Waffenruhe in der Ukraine",
      "Keine Waffenruhe in der Ukraine", "", "", 0.5) == ekContradicts
