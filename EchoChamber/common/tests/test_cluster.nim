import std/[sequtils, strutils]
import unittest2
import ../src/[cluster, model]

proc d(id, title, teaser, dom: string, timestamp: int64, x = 0.0'f32): Dot =
  Dot(id: id, title: title, teaser: teaser, domain: dom, publishedAt: timestamp, x: x, y: 0.5)

suite "clustering":
  test "same story across publishers groups, unrelated stays out":
    let dots = @[
      d("a", "Tobias Rausch zum Landtagspräsident von Sachsen-Anhalt gewählt", "Der AfD-Politiker Rausch erhielt im ersten Wahlgang die nötige Mehrheit.", "tagesschau.de", 1000, -0.2),
      d("b", "AfD-Politiker Rausch wird Landtagspräsident in Sachsen-Anhalt", "Im Landtag in Magdeburg wurde Rausch gewählt.", "welt.de", 1100, 0.3),
      d("c", "Landtagspräsident Rausch: Streit um Wahl in Sachsen-Anhalt", "Kritik an der Wahl von Rausch.", "taz.de", 1200, -0.6),
      d("e", "Medizin-Nobelpreis für Optogenetik-Forscher", "Die Auszeichnung geht an Forscher aus Deutschland und den USA.", "zeit.de", 1050),
      d("f", "Nobelpreis Medizin: Optogenetik ausgezeichnet", "Forscher aus Deutschland und den USA erhalten die Auszeichnung.", "spiegel.de", 1150),
      d("g", "Neuer Infraplan für das Schienennetz", "Deutsche Bahn stellt Pläne vor.", "faz.net", 1300)]
    let clusters = clusterDots(dots)
    check clusters.len == 2
    check clusters[0].memberIds.toSeq.len == 3
    check clusters[0].publishers == 3
    check clusters[0].minX < -0.5 and clusters[0].maxX > 0.2
    check "Rausch" in clusters[0].name
    check clusters[1].memberIds.len == 2
  test "deterministic and order independent":
    let dots = @[d("a", "Iran Hormus Verhandlungen Lösung", "USA und Iran sprechen über die Straße von Hormus.", "x.de", 10),
                 d("b", "Straße von Hormus: Iran und USA verhandeln", "Verhandlungen über Hormus.", "y.de", 20)]
    check clusterDots(dots) == clusterDots(@[dots[1], dots[0]])
  test "stale stories do not absorb new articles":
    let dots = @[d("a", "Hochwasser Elbe Dresden Pegel steigt", "Pegel Elbe Dresden Hochwasser.", "x.de", 0),
                 d("b", "Hochwasser Elbe Dresden Pegel fällt", "Pegel Elbe Dresden Hochwasser.", "y.de", 10 * 86400)]
    check clusterDots(dots).len == 0
  test "one publisher's own series is not a story":
    let dots = @[d("a", "Exclusive: Tonnen Kraftstoff Südkorea Russland geliefert", "Analyse der Lieferungen von Kraftstoff.", "x.com", 10),
                 d("b", "Kraftstoff Südkorea Russland: Tonnen geliefert", "Lieferungen von Kraftstoff nach Russland.", "x.com", 20)]
    check clusterDots(dots).len == 0
  test "tiny input":
    check clusterDots(@[]).len == 0
