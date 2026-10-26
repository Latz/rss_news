import unittest2
import ../similarity

proc vecs(texts: seq[string]): seq[SparseVec] =
  var toks: seq[seq[string]]
  for text in texts: toks.add tokenize(text)
  let idf = buildIdf(toks)
  for text in toks: result.add vectorize(text, idf)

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
    let vectors = vecs(@["Bundestag beschließt Haushalt für 2025",
      "Bundestag beschließt den Haushalt 2025 nach langer Debatte",
      "Sturm über Norddeutschland sorgt für Chaos auf Autobahnen"])
    check abs(cosine(vectors[0], vectors[0]) - 1.0'f32) < 1e-5
    check cosine(vectors[0], vectors[1]) > 0.5'f32
    check cosine(vectors[0], vectors[2]) < 0.05'f32
    check cosine(vectors[0], vectors[1]) == cosine(vectors[1], vectors[0])

  test "Leerer Text":
    let vectors = vecs(@["und der die", "Haushalt"])
    check vectors[0].len == 0
    check cosine(vectors[0], vectors[1]) == 0

  test "Blob-Roundtrip":
    let vectors = vecs(@["Haushalt Bundestag Debatte", "Sturm Wetter"])
    check fromBlob(toBlob(vectors[0])) == vectors[0]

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
    let vectorA = vectorize(toks[0], idf)
    let vectorB = vectorize(toks[1], idf)
    let vectorC = vectorize(toks[2], idf)
    check similarityStats(vectorA, vectorB).shared >= 3
    check similarityStats(vectorA, vectorC).shared == 0
    check abs(similarityStats(vectorA, vectorB).sim - cosine(vectorA, vectorB)) < 1e-5

  test "Zeichen-4-Gramme bleiben im Wort und falten Umlaute":
    check charGrams("Lunge Tag Größe") == @["lung", "unge", "gros", "ross", "osse"]
    check charGrams("Die 2026 und 12") == newSeq[string]()

  test "Gramme verbinden Wortvarianten, die der Stemmer trennt":
    let words = @[tokenize("Lungenoperation"), tokenize("Operation an der Lunge")]
    let grams = @[charGrams("Lungenoperation"), charGrams("Operation an der Lunge")]
    let wordIdf = buildIdf(words)
    let gramIdf = buildIdf(grams)
    let w = [vectorize(words[0], wordIdf), vectorize(words[1], wordIdf)]
    let gramVectors = [vectorize(grams[0], gramIdf), vectorize(grams[1], gramIdf)]
    check cosine(gramVectors[0], gramVectors[1]) > cosine(w[0], w[1])

  test "Blend: Kosinus ist der gewichtete Mittelwert, nur Woerter zaehlen als Begriffe":
    let words = @[tokenize("Papst Leo Operation"), tokenize("Papst Leo Lunge")]
    let grams = @[charGrams("Papst Leo Operation"), charGrams("Papst Leo Lunge")]
    let wordIdf = buildIdf(words)
    let gramIdf = buildIdf(grams)
    let wordVectors = [vectorize(words[0], wordIdf), vectorize(words[1], wordIdf)]
    let gramVectors = [vectorize(grams[0], gramIdf), vectorize(grams[1], gramIdf)]
    let vectorA = blend(wordVectors[0], gramVectors[0], 0.5)
    let vectorB = blend(wordVectors[1], gramVectors[1], 0.5)
    let stats = similarityStats(vectorA, vectorB)
    check abs(stats.sim - (0.5 * cosine(wordVectors[0], wordVectors[1]) + 0.5 * cosine(gramVectors[0], gramVectors[1]))) < 1e-4
    check stats.shared == similarityStats(wordVectors[0], wordVectors[1]).shared
