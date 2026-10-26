import std/[strutils, unittest]
import engine/summarizer

suite "sentence splitting":
  test "plain":
    check splitSentences("One thing. Two things! Three things?") == @["One thing.", "Two things!", "Three things?"]
  test "abbreviations and initials do not split":
    check splitSentences("Smith et al. showed this, e.g. in Fig. 3. Then J. Doe agreed.") ==
      @["Smith et al. showed this, e.g. in Fig. 3.", "Then J. Doe agreed."]
  test "decimals and versions":
    check splitSentences("Version 2.0 is 3.5 times faster. It helps.") == @["Version 2.0 is 3.5 times faster.", "It helps."]
  test "lowercase after a period continues the sentence":
    check splitSentences("We use approx. ten rules. Done.").len == 2
  test "closing quote and bracket stay with the sentence":
    check splitSentences("It is \"fast.\" Really (see below.) Yes.") == @["It is \"fast.\"", "Really (see below.)", "Yes."]
  test "empty and no terminator":
    check splitSentences("").len == 0
    check splitSentences("no end here") == @["no end here"]

suite "clean abstract":
  test "arxiv boilerplate, tags, entities":
    check cleanAbstract("arXiv:2410.01234v1 Announce Type: new \nAbstract: <p>We   study A &amp; B.</p>") == "We study A & B."
  test "plain Abstract prefix":
    check cleanAbstract("Abstract: Hello there.") == "Hello there."

const abs1 = "Memory safety bugs remain the dominant source of vulnerabilities in systems software. " &
  "Existing checkers are too slow for continuous integration, e.g. Valgrind costs 20x. " &
  "We propose a static analysis based on region inference that runs incrementally. " &
  "The tool integrates with the Rust compiler. " &
  "Our evaluation on 40 projects shows that it finds 93% of known bugs while being 12x faster than prior work. " &
  "Source code is available online."

suite "gist":
  test "problem, method, result in reading order":
    let summary = gist(abs1)
    check summary.len == 3
    check "remain the dominant" in summary[0]
    check "We propose" in summary[1]
    check "93%" in summary[2]
  test "short abstracts are returned whole":
    check gist("Only one sentence here.") == @["Only one sentence here."]
    check gist("").len == 0
    check gist("A. B c. D e.").len <= 3
  test "deterministic and never longer than the limit":
    check gist(abs1) == gist(abs1)
    for sentence in gist(abs1 & " " & "word ".repeat(200) & "."): check sentence.len <= MaxSentenceChars + 3
  test "fallback without cues keeps first, a middle and the last sentence":
    let summary = gist("Alpha beta gamma delta epsilon zeta eta theta. Iota kappa lambda mu nu xi omicron pi rho. " &
      "Sigma tau upsilon phi chi psi omega alpha beta. Gamma delta epsilon zeta eta theta iota kappa lambda. " &
      "Mu nu xi omicron pi rho sigma tau upsilon.")
    check summary.len == 3
    check summary[0].startsWith("Alpha")
    check summary[2].startsWith("Mu nu")

const deAbs = "Die Speichersicherheit von Systemsoftware bleibt nach wie vor eine Herausforderung, z. B. bei Treibern. " &
  "Bisherige Werkzeuge sind zu langsam für die kontinuierliche Integration (vgl. Abb. 3). " &
  "Wir stellen eine statische Analyse vor, die inkrementell arbeitet und bzw. Regionen ableitet. " &
  "Das Verfahren wurde am 3. Mai 2024 in den Compiler integriert. " &
  "Unsere Evaluation an 40 Projekten zeigt, dass 93 % der bekannten Fehler gefunden werden und das Werkzeug 12-mal schneller ist. " &
  "Der Quelltext ist öffentlich verfügbar."

suite "german":
  test "abbreviations, ordinal dates, percent signs do not split":
    let sentences = splitSentences(deAbs)
    check sentences.len == 6
    check sentences[0].endsWith("Treibern.")
    check sentences[1].endsWith("3).")
    check sentences[3].contains("3. Mai 2024")
  test "problem, method, result":
    let summary = gist(deAbs)
    check summary.len == 3
    check "Herausforderung" in summary[0]
    check "Wir stellen" in summary[1]
    check "Evaluation" in summary[2]
  test "a sentence starting after a number is still split":
    check splitSentences("Es gab 12 Fehler. Danach kam Ruhe.").len == 2
    check splitSentences("Seit 3. Dann kam es.").len == 2
