import unittest2
import std/[strutils, sequtils, algorithm]
import newsgist/[tokenizer, scorer, pruner, gist, htmltext]

proc sents(t: string): seq[string] =
  for sp in splitSentences(t): result.add t[sp]

const Article = """Die Bundesregierung hat am Montag ein neues Klimapaket beschlossen. Das Paket sieht Investitionen von 3.5 Milliarden Euro vor, wie die Redaktion erfuhr. Dr. Müller von der Union kritisierte die Pläne, obwohl er sie zuvor gelobt hatte. Das Klimapaket soll bis 2030 u.a. den Ausbau der Windkraft fördern. Die Opposition spricht von einem Etikettenschwindel.

Am 3. Mai soll der Bundestag über das Klimapaket abstimmen. Laut Berichten rechnen Beobachter mit einer knappen Mehrheit. Das Wetter war schön. Die Kosten für das Klimapaket tragen die Länder zum Teil selbst. Experten halten das Klimapaket für überfällig."""

suite "tokenizer":
  test "abbreviations, decimals and ordinals do not split":
    let s = sents(Article)
    check s.len == 10
    check s[1].endsWith("erfuhr.")
    check s[2].startsWith("Dr. Müller")
    check "u.a." in s[3]
    check s[5].startsWith("Am 3. Mai")

  test "english":
    check sents("Mr. Smith met Dr. Jones. They talked! Was it good? Yes.") ==
      @["Mr. Smith met Dr. Jones.", "They talked!", "Was it good?", "Yes."]

  test "blank line splits headlines without period":
    check sents("Schlagzeile ohne Punkt\n\nDer erste Satz.") ==
      @["Schlagzeile ohne Punkt", "Der erste Satz."]

  test "spans reproduce source, none empty":
    for sp in splitSentences(Article):
      check Article[sp].len > 0
      check Article[sp] == Article[sp].strip

  test "quotes and umlaut capitals":
    check sents("Er sagte: \"Es ist vorbei.\" Österreich gewann.").len == 2

  test "empty":
    check splitSentences("").len == 0
    check splitSentences("  \n ").len == 0

  test "words":
    check toSeq(wordsLower("Größe: Über 3,5 Mio. Euro")) == @["größe", "über", "3", "5", "mio", "euro"]

suite "scorer":
  let a = analyze(Article)

  test "ratio 1.0 returns everything in order":
    check a.select(1.0) == toSeq(0 ..< a.sents.len)

  test "ratio 0.1 returns exactly one sentence":
    check a.select(0.1).len == 1

  test "half, chronological":
    let s = a.select(0.5)
    check s.len == 5
    check s == s.sorted

  test "deterministic":
    check analyze(Article).rank == a.rank
    check render(a, 0.4) == render(analyze(Article), 0.4)

  test "short filler sentence ranks low":
    let weather = a.sents.mapIt(Article[it]).find("Das Wetter war schön.")
    check weather >= 0
    check a.rank[^1] == weather or a.rank[^2] == weather

  test "lead sentence beats an identical later one":
    let b = analyze("Die Firma baut neue Fabriken in Bayern. " &
      "Die Firma baut neue Fabriken in Bayern. Der Himmel ist blau und weit.")
    check b.scores[0] > b.scores[1]

  test "title overlap lifts a sentence":
    let t = "Der Hafen wächst schnell im Norden. Die Brücke wurde saniert und neu gestrichen. " &
      "Die Werft baut Schiffe für Reedereien aus Asien."
    let plain = analyze(t)
    let titled = analyze(t, "Werft baut Schiffe")
    check titled.scores[2] > plain.scores[2]
    check titled.scores[0] == plain.scores[0]
    check analyze(t, "").scores == plain.scores

  test "paragraph break recorded":
    check a.paraBreak[5]
    check not a.paraBreak[1]

  test "empty text":
    let e = analyze("")
    check e.select(0.5).len == 0
    check render(e, 0.5) == ""

suite "pruner":
  test "attribution clause":
    check pruneSentence("Das Paket sieht Investitionen von 3,5 Milliarden Euro vor, wie die Redaktion erfuhr.") ==
      "Das Paket sieht Investitionen von 3,5 Milliarden Euro vor."
  test "obwohl clause":
    check pruneSentence("Müller kritisierte die Pläne, obwohl er sie zuvor gelobt hatte.") ==
      "Müller kritisierte die Pläne."
  test "wie am Freitag bekannt wurde":
    check pruneSentence("Der Minister tritt zurück, wie am Freitag bekannt wurde.") ==
      "Der Minister tritt zurück."
  test "laut Berichten":
    check pruneSentence("Laut Berichten rechnen Beobachter mit einer knappen Mehrheit.") ==
      "Rechnen Beobachter mit einer knappen Mehrheit."
  test "leading subordinate clause":
    check pruneSentence("Obwohl es regnete, gewann das Team das Spiel.") ==
      "Gewann das Team das Spiel."
  test "english":
    check pruneSentence("The company cut 500 jobs, although profits rose.") ==
      "The company cut 500 jobs."
  test "unchanged and too-short fallbacks":
    check pruneSentence("Das Team gewann.") == "Das Team gewann."
    check pruneSentence("Obwohl es regnete, ja.") == "Obwohl es regnete, ja."

  test "extreme slider prunes, mild does not":
    let a = analyze(Article)
    check "wie die Redaktion erfuhr" in render(a, 1.0)
    check "wie die Redaktion erfuhr" notin render(a, 0.3)

suite "htmltext":
  const Page = """<html><head><title>x</title><script>var a = "<p>no</p>";</script></head>
<body><nav><p>Menü Menü Menü Menü Menü Menü</p></nav>
<!-- <p>commented out paragraph that is long enough</p> -->
<article><h1>Titel</h1><p class="lead">Der erste Absatz &amp; mehr &auml;hnliche Dinge.</p>
<p>kurz</p><p>Zweiter Absatz mit <b>fettem</b> Text und &#228; sowie &#x4F;.</p></article>
<footer><p>Impressum Impressum Impressum Impressum</p></footer></body></html>"""

  test "article paragraphs only, entities decoded":
    check extractText(Page) ==
      "Der erste Absatz & mehr ähnliche Dinge.\n\nZweiter Absatz mit fettem Text und ä sowie O."

  test "no paragraphs falls back to page text":
    check extractText("<div>Ein längerer Text ohne Absatz-Tags im Dokument.</div>") ==
      "Ein längerer Text ohne Absatz-Tags im Dokument."

  test "nothing usable":
    check extractText("<html><body><p>x</p></body></html>") == ""
