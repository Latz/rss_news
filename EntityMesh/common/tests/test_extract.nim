import std/[strutils, sequtils]
import unittest2
import entitymesh/[extract, model]

proc has(e: Extracted, name: string, kind: EntityType): bool =
  e.mentions.anyIt(it.name == name and it.kind == kind)

proc names(e: Extracted): seq[string] =
  for m in e.mentions: result.add m.name & ":" & typeNames[m.kind]

proc rel(e: Extracted, a, b: string, kind: RelKind): bool =
  e.relations.anyIt(it.kind == kind and ((it.a == a and it.b == b) or (kind == rkCo and it.a == b and it.b == a)))

suite "news tickers":
  test "titles and entity counts of tickers, live blogs and digests":
    check tickerFactor("News: Ukrainegespräche, US-Präsident Trump, AfD-Datenleak", 4) == TickerFactor
    check tickerFactor("Liveblog Ukrainekrieg: Selenskyj in Berlin", 3) == TickerFactor
    check tickerFactor("Thousands march in Greece over public education – live", 3) == TickerFactor
    check tickerFactor("Trump hails Russia's release of US teacher amid Witkoff's visit – live", 4) == TickerFactor
    check tickerFactor("Nahost-Konflikt im Liveticker", 2) == TickerFactor
    check tickerFactor("Siemens acquires Rheinmetall", 13) == TickerFactor      # names too many things
    check tickerFactor("Siemens acquires Rheinmetall", 3) == 1
    check tickerFactor("Live Nation sells more tickets", 2) == 1               # "Live" alone is no ticker

  test "New before a place belongs to the name; a live blog is no entity":
    check extract("The New York Knicks beat the Celtics", "").has("New York Knicks", etOrg)
    check extract("Fans of the New England Patriots", "").has("New England Patriots", etOrg)
    check extract("New Zealand votes", "").has("New Zealand", etLoc)
    check extract("Arsenal top the Premier League again", "").has("Premier League", etOrg)
    check extract("Bayern win the Champions League", "").has("Champions League", etOrg)
    check extract("Major League Baseball opens the season", "").has("Major League Baseball", etOrg)
    check not extract("Liveblog Ukrainekrieg: Selenskyj in Berlin", "").mentions.anyIt(it.name.startsWith("Liveblog"))

suite "contractions":
  test "I'm, Don't and We’re are no entities":
    for text in ["I'm sure Scholz agrees.", "Yesterday I’m told Scholz agrees.", "Don't ask Scholz.", "We’re with Scholz."]:
      let e = extract(text, "")
      check not e.mentions.anyIt("'" in it.name or "\xE2\x80\x99" in it.name)

  test "headline function words are no entities":
    check extract("Who Can See Everything?", "").mentions.len == 0
    check extract("Will Smith can see everything", "").names.anyIt(it.startsWith("Will Smith"))
    check not extract("Meta AI Can See Everything You Do", "").mentions.anyIt("See" in it.name)

suite "name particles":
  test "von joins a noble name, not a noun and a name":
    check extract("Ursula von der Leyen und Friedrich von Hohenzollern", "").has("Ursula von der Leyen", etPerson)
    check extract("Rücktritt von Bärbel Bas gefordert", "").has("Bärbel Bas", etPerson)
    check not extract("Rücktritt von Bärbel Bas gefordert", "").mentions.anyIt("Rücktritt" in it.name)
    check not extract("Sieg von Bayern München", "").mentions.anyIt(it.name.startsWith("Sieg"))
    check not extract("Ulrich Siegmund von Sachsen-Anhalt spricht", "").mentions.anyIt("von" in it.name)
    check extract("Bank of America reports", "").has("Bank of America", etOrg)

suite "entities (English)":
  test "types and canonical names":
    let e = extract("Rheinmetall AG wins order from Bundeswehr",
      "Chancellor Olaf Scholz said Rheinmetall will build the plant in Lower Saxony. The deal was welcomed by the " &
      "European Commission and by NATO. Nvidia and OpenAI also use Linux. Under the Digital Markets Act, Apple faces fines.")
    check e.has("Rheinmetall", etOrg)             # legal form stripped
    check e.has("Bundeswehr", etOrg)
    check e.has("Olaf Scholz", etPerson)          # title is not part of the name
    check e.has("European Commission", etOrg)
    check e.has("NATO", etOrg)
    check e.has("Linux", etTech)
    check e.has("Digital Markets Act", etLaw)
    check e.has("Apple", etOrg)
    check not e.mentions.anyIt(it.name in ["Chancellor", "The", "Under"])

  test "aliases collapse to one entity":
    let e = extract("US and U.S. allies meet in Washington", "The United States and the UK back Kyiv. Britain agrees.")
    check e.has("United States", etLoc)
    check e.has("United Kingdom", etLoc)
    check e.has("Kyiv", etLoc)
    check e.mentions.countIt(it.name == "United States") == 1

  test "surname resolves to the full name":
    let e = extract("Elon Musk sues OpenAI", "Musk said the company betrayed its mission. Tesla's chief Musk added more.")
    check e.has("Elon Musk", etPerson)
    check not e.mentions.anyIt(it.name == "Musk")
    check e.has("OpenAI", etOrg)
    check e.has("Tesla", etOrg)

  test "title case headlines do not turn every word into an entity":
    let e = extract("Stocks Rally As Investors Cheer Strong Earnings Report", "")
    check e.mentions.len == 0

  test "acronyms only in capitals":
    let e = extract("Who is WHO?", "Who knows. The IT department of the WHO.")
    check e.has("World Health Organization", etOrg)
    check not e.mentions.anyIt(it.name in ["Who", "IT"])

suite "entities (German)":
  test "nouns are not entities":
    let e = extract("Die Regierung prüft neue Maßnahmen", "Der Bundeskanzler sagte, die Wirtschaft brauche Entlastung. " &
      "Die Preise steigen weiter und die Verbraucher klagen über hohe Kosten.")
    check e.mentions.len == 0

  test "organisations, persons, places":
    let e = extract("Deutsche Bahn und Siemens kooperieren in Hamburg",
      "Bundeskanzler Olaf Scholz lobte die Zusammenarbeit. Die Deutsche Bank und die Europäische Union begrüßen das " &
      "Lieferkettengesetz. Scholz reist nach Frankreich.")
    check e.has("Deutsche Bahn", etOrg)
    check e.has("Siemens", etOrg)
    check e.has("Hamburg", etLoc)
    check e.has("Olaf Scholz", etPerson)
    check e.has("European Union", etOrg)
    check e.has("France", etLoc)
    check e.has("Lieferkettengesetz", etLaw)
    check e.mentions.countIt(it.name == "Olaf Scholz") == 1

suite "relations":
  test "verbs decide the kind and direction":
    let e = extract("Siemens acquires Rheinmetall", "")
    check e.rel("Siemens", "Rheinmetall", rkAcq)
    check not e.rel("Siemens", "Rheinmetall", rkCo)
    let p = extract("Rheinmetall acquired by Siemens", "")
    check p.rel("Siemens", "Rheinmetall", rkAcq)          # passive: the actor is the source
    let c = extract("Tesla criticizes Volkswagen", "")
    check c.rel("Tesla", "Volkswagen", rkCrit)
    let k = extract("Apple partners with Nvidia", "")
    check k.rel("Apple", "Nvidia", rkCoop)
    let g = extract("Siemens kooperiert mit Bosch", "")
    check g.rel("Siemens", "Bosch", rkCoop)

  test "a verb does not link entities with another one in between":
    let e = extract("Olaf Scholz says Rheinmetall will partner with Siemens", "")
    check e.rel("Rheinmetall", "Siemens", rkCoop)
    check not e.rel("Olaf Scholz", "Siemens", rkCoop)

  test "plain co-occurrence is symmetric and weighted by place":
    let e = extract("Apple and Google meet in Brussels", "Meta and Amazon also attended.")
    check e.rel("Apple", "Google", rkCo)
    check e.rel("Meta", "Amazon", rkCo)
    let wt = e.relations.filterIt(it.kind == rkCo and it.a == "Apple" and it.b == "Google")[0].weight
    let wb = e.relations.filterIt(it.kind == rkCo and it.a == "Amazon" and it.b == "Meta")[0].weight
    check wt > wb

  test "no self relations, names unique":
    let e = extract("Apple, Apple and Apple", "Apple again")
    check e.mentions.len == 1
    check e.relations.len == 0

  test "robust against odd input":
    discard extract("", "")
    discard extract("\xFF\xFE broken \xE2", "...?!. \n\n :: \"\" &&& ' ’s")
    discard extract("A" & ' '.repeat(10), "I. J. K. L. M. N.")
    check true

suite "model":
  test "decay halves every 14 days":
    check abs(effectiveWeight(1.0, 0, 14 * 86400) - 0.5'f32) < 1e-4
    check abs(effectiveWeight(2.0, 100, 100) - 2.0'f32) < 1e-6
    check effectiveWeight(1.0, 200, 100) == 1.0'f32          # events in the future do not grow

suite "genitive":
  test "a name with a genitive s is the same entity":
    let e = extract("Trumps Zölle treffen Europa", "Donald Trump kündigte an, Trumps Berater hätten die Zölle geplant. Trump bleibt hart.")
    check not e.mentions.anyIt(it.name == "Trumps")
    check e.mentions.anyIt(it.name == "Trump" or it.name == "Donald Trump")
  test "names that end in s stay as they are":
    let e = extract("Paris und Texas", "Paris liegt in Frankreich. Texas ist ein Bundesstaat der USA.")
    check e.mentions.anyIt(it.name == "Paris")
