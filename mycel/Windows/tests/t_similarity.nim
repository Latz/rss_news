import std/unittest
import ../similarity

proc vecs(texts: seq[string]): seq[SparseVec] =
  var toks: seq[seq[string]]
  for t in texts: toks.add tokenize(t)
  let idf = buildIdf(toks)
  for t in toks: result.add vectorize(t, idf)

suite "Aehnlichkeit":
  test "Tokenisierung: Stoppwoerter, Umlaute, Akronyme":
    # Terme sind gestemmt (Umlaute gefaltet); Jahreszahlen und 1-2-stellige Zahlen entfallen
    check tokenize("Die Bundesregierung plant eine KI-Strategie für die EU") ==
      @["bundesregier", "plant", "ki", "strategi", "eu"]
    check tokenize("Größe Übung 2024") == @["gross", "ubung"]

  test "Term-IDs sind deterministisch":
    check termId("haushalt") == termId("haushalt")
    check termId("haushalt") != termId("haushalte")

  test "Kosinus: identisch, verwandt, fremd":
    let v = vecs(@["Bundestag beschließt Haushalt für 2025",
      "Bundestag beschließt den Haushalt 2025 nach langer Debatte",
      "Sturm über Norddeutschland sorgt für Chaos auf Autobahnen"])
    check abs(cosine(v[0], v[0]) - 1.0'f32) < 1e-5
    check cosine(v[0], v[1]) > 0.5'f32
    check cosine(v[0], v[2]) < 0.05'f32
    check cosine(v[0], v[1]) == cosine(v[1], v[0])

  test "Leerer Text":
    let v = vecs(@["und der die", "Haushalt"])
    check v[0].len == 0
    check cosine(v[0], v[1]) == 0

  test "Blob-Roundtrip":
    let v = vecs(@["Haushalt Bundestag Debatte", "Sturm Wetter"])
    check fromBlob(toBlob(v[0])) == v[0]

suite "Wortstamm und Filter":
  test "Flexionsformen werden gleich":
    check stem("Hinrichtung") == stem("Hinrichtungen")
    check stem("Bundestag") == stem("Bundestages")
    check stem("Rakete") == stem("Raketen")
    check stem("Flughäfen") == stem("Flughafen")
    check stem("ukrainische") == stem("Ukraine")
    check stem("Reiche") == stem("Reiches")

  test "Kurze Woerter bleiben unveraendert":
    check stem("EU") == "eu"
    check stem("Iran") == "iran"
    check stem("Trump") == "trump"

  test "Fuellwoerter und Zahlen ohne Aussage entfallen":
    check tokenize("tagesschau 20:00 Uhr") == newSeq[string]()
    check tokenize("Liveblog: Video zum Jahr 2026") == @["jahr"]
    check tokenize("Boeing 737 stuerzt ab") == @["boeing", "737", "stuerzt"]

  test "Gemeinsame Terme werden gezaehlt":
    let toks = @[tokenize("Papst Leo kuendigt Lungenoperation an"),
      tokenize("Papst Leo XIV. kuendigt Operation an"), tokenize("Sturm in Florida")]
    let idf = buildIdf(toks)
    let a = vectorize(toks[0], idf)
    let b = vectorize(toks[1], idf)
    let c = vectorize(toks[2], idf)
    check similarityStats(a, b).shared >= 3
    check similarityStats(a, c).shared == 0
    check abs(similarityStats(a, b).sim - cosine(a, b)) < 1e-5

  test "Zeichen-4-Gramme bleiben im Wort und falten Umlaute":
    check charGrams("Lunge Tag Größe") == @["lung", "unge", "gros", "ross", "osse"]
    check charGrams("Die 2026 und 12") == newSeq[string]()

  test "Gramme verbinden Wortvarianten, die der Stemmer trennt":
    let words = @[tokenize("Lungenoperation"), tokenize("Operation an der Lunge")]
    let grams = @[charGrams("Lungenoperation"), charGrams("Operation an der Lunge")]
    let wi = buildIdf(words)
    let gi = buildIdf(grams)
    let w = [vectorize(words[0], wi), vectorize(words[1], wi)]
    let g = [vectorize(grams[0], gi), vectorize(grams[1], gi)]
    check cosine(g[0], g[1]) > cosine(w[0], w[1])

  test "Blend: Kosinus ist der gewichtete Mittelwert, nur Woerter zaehlen als Begriffe":
    let words = @[tokenize("Papst Leo Operation"), tokenize("Papst Leo Lunge")]
    let grams = @[charGrams("Papst Leo Operation"), charGrams("Papst Leo Lunge")]
    let wi = buildIdf(words)
    let gi = buildIdf(grams)
    let wv = [vectorize(words[0], wi), vectorize(words[1], wi)]
    let gv = [vectorize(grams[0], gi), vectorize(grams[1], gi)]
    let a = blend(wv[0], gv[0], 0.5)
    let b = blend(wv[1], gv[1], 0.5)
    let st = similarityStats(a, b)
    check abs(st.sim - (0.5 * cosine(wv[0], wv[1]) + 0.5 * cosine(gv[0], gv[1]))) < 1e-4
    check st.shared == similarityStats(wv[0], wv[1]).shared
