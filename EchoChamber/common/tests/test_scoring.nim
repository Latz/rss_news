import unittest2
import ../src/[scoring, lexicon]

suite "tone (X)":
  test "alarmist German headline is more negative than a constructive one":
    let negative = scoreText("Katastrophe droht: Krise eskaliert!!", "Das Desaster ist nicht mehr aufzuhalten.", "")
    let positive = scoreText("Einigung erzielt: Lösung für den Streit in Sicht", "Der Fortschritt gibt Hoffnung auf Erfolg.", "")
    check negative.x < -0.5
    check positive.x > 0.3
    check negative.x < positive.x
  test "English tone":
    let negative = scoreText("Markets plunge as crisis deepens", "Experts warn of disaster.", "")
    let positive = scoreText("Breakthrough deal brings hope for peace", "Progress and growth expected.", "")
    check negative.lang == lgEn
    check negative.x < -0.4
    check positive.x > 0.4
  test "neutral text stays near zero":
    let n = scoreText("Der Bundestag tagt am Mittwoch", "Die Sitzung beginnt um 9 Uhr.", "")
    check abs(n.x) < 0.2
  test "alarm framing amplifies negative tone":
    let calm = scoreText("Krise im Land", "", "")
    let loud = scoreText("KRISE im Land!!! Katastrophe droht", "", "")
    check loud.x < calm.x
  test "bounds":
    let shouting = scoreText("KATASTROPHE DESASTER KOLLAPS!!!!", "Panik Chaos Untergang Horror", "")
    check shouting.x >= -1.0 and shouting.x <= 1.0

suite "fact density (Y)":
  test "data-heavy beats opinion":
    let neutral = scoreText("Bundesbank: Inflation sinkt auf 2,3 Prozent",
      "Laut Statistischem Bundesamt stiegen die Preise um 2,3 Prozent. „Der Trend ist klar“, sagte Minister Müller am 12.05.2024.", "")
    let exclamation = scoreText("Ist das nicht skandalös?", "Eine absurde, unglaubliche und empörende Entscheidung? Wirklich?", "")
    check neutral.y > 0.6
    check exclamation.y < 0.15
    check neutral.y > exclamation.y
  test "counts":
    let shouting = scoreText("", "Am 12.05.2024 sagte er: „Wir liefern 40 Prozent mehr.“ und »Das stimmt genau«.", "")
    check shouting.quotes == 2
    check shouting.nums >= 3
  test "bounds and empty":
    let empty = scoreText("", "", "")
    check empty.x == 0 and empty.y == 0
    let numbers = scoreText("1 2 3 4 5 6 7 8 9 10 11 12 13 14 15", "", "")
    check numbers.y <= 1.0
