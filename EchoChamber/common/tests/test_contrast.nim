import std/[strutils]
import unittest2
import ../src/[contrast, model]

proc d(id, title, teaser, dom: string, x: float32): Dot =
  Dot(id: id, title: title, teaser: teaser, domain: dom, x: x, y: 0.5, publishedAt: 100)

suite "contrast":
  test "extremes, spread and wording":
    let dots = @[
      d("a", "Regierung warnt vor Katastrophe bei Haushalt", "Die Krise droht das Land zu lähmen, Haushalt Streit.", "a.de", -0.7),
      d("b", "Haushalt: Regierung meldet Einigung", "Die Einigung bringt Fortschritt und Hoffnung für den Haushalt.", "b.de", 0.6),
      d("c", "Haushalt der Regierung beschlossen", "Der Haushalt wurde heute beschlossen.", "c.de", 0.0),
      d("e", "Haushalt: Opposition spricht von Desaster", "Das Desaster beim Haushalt sei absehbar gewesen.", "e.de", -0.5)]
    let comparison = compareStory(dots)
    check comparison.left == 0
    check comparison.right == 1
    check abs(comparison.spread - 1.3) < 1e-5
    check comparison.order == @[0, 3, 2, 1]
    check "katastrophe" in comparison.leftTerms or "krise" in comparison.leftTerms or "desaster" in comparison.leftTerms
    check "fortschritt" in comparison.rightTerms or "einigung" in comparison.rightTerms or "hoffnung" in comparison.rightTerms
    check comparison.leftOnly.len > 0 and comparison.rightOnly.len > 0
  test "single article and empty":
    check compareStory(@[d("a", "x", "y", "a.de", 0.2)]).left == 0
    check compareStory(newSeq[Dot]()).left == -1
