import std/unittest
import ../src/echochamber/[scoring, lexicon]

suite "tone (X)":
  test "alarmist German headline is more negative than a constructive one":
    let a = scoreText("Katastrophe droht: Krise eskaliert!!", "Das Desaster ist nicht mehr aufzuhalten.", "")
    let c = scoreText("Einigung erzielt: Lösung für den Streit in Sicht", "Der Fortschritt gibt Hoffnung auf Erfolg.", "")
    check a.x < -0.5
    check c.x > 0.3
    check a.x < c.x
  test "English tone":
    let a = scoreText("Markets plunge as crisis deepens", "Experts warn of disaster.", "")
    let c = scoreText("Breakthrough deal brings hope for peace", "Progress and growth expected.", "")
    check a.lang == lgEn
    check a.x < -0.4
    check c.x > 0.4
  test "neutral text stays near zero":
    let n = scoreText("Der Bundestag tagt am Mittwoch", "Die Sitzung beginnt um 9 Uhr.", "")
    check abs(n.x) < 0.2
  test "alarm framing amplifies negative tone":
    let calm = scoreText("Krise im Land", "", "")
    let loud = scoreText("KRISE im Land!!! Katastrophe droht", "", "")
    check loud.x < calm.x
  test "bounds":
    let s = scoreText("KATASTROPHE DESASTER KOLLAPS!!!!", "Panik Chaos Untergang Horror", "")
    check s.x >= -1.0 and s.x <= 1.0

suite "fact density (Y)":
  test "data-heavy beats opinion":
    let d = scoreText("Bundesbank: Inflation sinkt auf 2,3 Prozent",
      "Laut Statistischem Bundesamt stiegen die Preise um 2,3 Prozent. „Der Trend ist klar“, sagte Minister Müller am 12.05.2024.", "")
    let o = scoreText("Ist das nicht skandalös?", "Eine absurde, unglaubliche und empörende Entscheidung? Wirklich?", "")
    check d.y > 0.6
    check o.y < 0.15
    check d.y > o.y
  test "counts":
    let s = scoreText("", "Am 12.05.2024 sagte er: „Wir liefern 40 Prozent mehr.“ und »Das stimmt genau«.", "")
    check s.quotes == 2
    check s.nums >= 3
  test "bounds and empty":
    let e = scoreText("", "", "")
    check e.x == 0 and e.y == 0
    let m = scoreText("1 2 3 4 5 6 7 8 9 10 11 12 13 14 15", "", "")
    check m.y <= 1.0
