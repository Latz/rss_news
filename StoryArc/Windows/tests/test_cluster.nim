## Title preprocessing and series handling of the clustering engine (no daemon, no network).
## Run: nim c -r tests/test_cluster.nim   (from StoryArc/Windows)
import std/[strutils]
import model, cluster, stream

var failures = 0
template check(cond: bool, msg: string) =
  if not (cond):
    echo "FAIL: ", msg
    inc failures

# --- cleanTitle: speaker preamble goes, the topic stays
check cleanTitle("Christoph Mestmacher, ARD Berlin, zum Rücktritt von Bas als SPD-Chefin") == "zum Rücktritt von Bas als SPD-Chefin",
      "name + broadcaster dropped"
check cleanTitle("Frank Bräutigam, SWR, zu weiterem Vorgehen nach Festnahme") == "zu weiterem Vorgehen nach Festnahme",
      "broadcaster without city"
check cleanTitle("\"Fördern wir mit zehn Milliarden\", Karin Prien, CDU, Bildungsministerin, zum Startchancengesetz") == "zum Startchancengesetz",
      "quote + name + party + role dropped"
check cleanTitle("Thorsten Frei, Fraktionsvorsitzender CDU/CSU, über den Rücktritt von Bärbel Bas") == "über den Rücktritt von Bärbel Bas",
      "name + role without quote"
check cleanTitle("Prof. Dr. Michael Broszka, Friedensforscher, zum Friedensnobelpreis für Pillay") == "zum Friedensnobelpreis für Pillay",
      "academic titles do not count as words"
check cleanTitle("\"Spektakulärer Fall\", ARD-Reporter zur Festnahme von Hanning") == "ARD-Reporter zur Festnahme von Hanning",
      "a quote alone is dropped, the rest stays"
check cleanTitle("Bas tritt als Arbeitsministerin und SPD-Chefin zurück") == "Bas tritt als Arbeitsministerin und SPD-Chefin zurück",
      "headline without comma unchanged"
check cleanTitle("Merz trifft Macron, Gespräche über Rüstung") == "Merz trifft Macron, Gespräche über Rüstung",
      "ordinary comma headline unchanged (lowercase preposition not at segment start)"
check cleanTitle("Ex-BND-Chef Hanning, 82, zu Haftbefehl") == "Ex-BND-Chef Hanning, 82, zu Haftbefehl",
      "a headline's own name with age is not mistaken for a speaker (digit segment, too few words)"
check cleanTitle("") == "", "empty title"
check cleanTitle("Nur ein Segment") == "Nur ein Segment", "single segment"

# --- isDigest: several short topics in one title
check isDigest("Ex-BND-Chef festgenommen, Kraftstoff-Diebstahl, Koffein-Shampoos"), "digest of three items"
check isDigest("15 Minuten: Festnahme Ex-BND-Chef, Spritklau, Koffein-Shampoos"), "podcast digest"
check not isDigest("Ex-BND-Chef festgenommen, Kraftstoff-Diebstahl"), "two items are no digest"
check not isDigest("Bas tritt zurück"), "plain headline"
check not isDigest("Merz, Klingbeil, Reiche und die Frage, ob die Koalition die Haushaltsberatungen übersteht"),
      "a long segment is no digest"
check not isDigest("Anna Müller, ARD Berlin, zum Haushalt"), "speaker line is no digest"
check not isDigest(""), "empty title"

# --- cluster(): effects on the story assignment

proc findBy(articles: seq[Article], word: string): int =
  ## Story index of the first article whose title contains `word` (after clustering a is sorted, story is stored on it).
  for x in articles:
    if word in x.title: return int(x.story)
  -1

proc art(timestamp: int64, title: string, snippet = ""): Article =
  Article(ts: timestamp, link: "http://x/" & title & $timestamp, title: title, snippet: snippet, parent: -1)

block:
  # one event reported by headline and two correspondent items -> a single story
  var articles = @[art(1000, "Rücktritt von Arbeitsministerin Bas: SPD-Chefin tritt zurück"),
            art(1100, "Reaktionen auf Rücktritt von Arbeitsministerin Bas"),
            art(1200, "Iris Sayram, ARD Berlin, zum Rücktritt von Arbeitsministerin Bas"),
            art(1300, "Nicole Kohnert, ARD Berlin, über den Rücktritt von Arbeitsministerin Bas")]
  let stories = cluster(articles)
  check stories.len == 1 and stories[0].arts.len == 4, "correspondent items join the headline story, got " & $stories.len & " stories"

block:
  # same reporter, different topics: the shared name must not merge them
  var articles = @[art(1000, "Anna Beck, ARD Berlin, zum Haushaltsstreit der Koalition"),
            art(1100, "Anna Beck, ARD Berlin, zum Streit über das Rentenpaket"),
            art(1200, "Anna Beck, ARD Berlin, zur Wahl des Landtagspräsidenten")]
  let stories = cluster(articles)
  check stories.len == 3, "shared reporter does not merge topics, got " & $stories.len & " stories"

block:
  # a title repeated over days is a series, not a story
  var articles: seq[Article]
  for day in 0 ..< 5: articles.add art(int64(day) * 86400 + 1000, "tagesschau in Einfacher Sprache")
  let stories = cluster(articles)
  check stories.len == 5, "series stays single articles, got " & $stories.len & " stories"

block:
  # the same title three times on one day is a news burst (live ticker headline), not a series
  var articles = @[art(1000, "Gedenken an Opfer des Hamas-Überfalls vor drei Jahren"),
            art(2000, "Gedenken an Opfer des Hamas-Überfalls vor drei Jahren"),
            art(3000, "Gedenken an Opfer des Hamas-Überfalls vor drei Jahren"),
            art(4000, "Israel gedenkt der Opfer des Hamas-Überfalls am 7. Oktober")]
  let stories = cluster(articles)
  check stories.len == 1, "same-day repeats still cluster, got " & $stories.len & " stories"

block:
  # digest titles do not pull their topics' stories together
  var articles = @[art(1000, "Festnahme Ex-BND-Chef Hanning wegen Spionageverdacht"),
            art(1100, "Ermittler nehmen Ex-BND-Chef Hanning fest, Spionageverdacht"),
            art(1200, "Ex-BND-Chef festgenommen, Kraftstoff-Diebstahl, Koffein-Shampoos"),
            art(1300, "Bundesverfassungsgericht prüft Erbschaftsteuer für Unternehmen")]
  let stories = cluster(articles)
  var digestAlone = false
  for story in stories:
    for i in story.arts:
      if articles[i].title.startsWith("Ex-BND-Chef festgenommen,"): digestAlone = story.arts.len == 1
  check digestAlone, "digest title stays a single article"

block:
  # two unrelated items that only share filler words ("zahl" is rare in this corpus, "deutlich" is common) must not join
  var articles = @[art(1000, "Zahl der Tankstellen mit Verstößen sinkt deutlich"),
            art(1100, "Zahl der Suizide in Deutschland deutlich gestiegen")]
  for i in 0 ..< 360:                      # corpus big enough that the filler words get an idf weight
    var topicTitle = "Thema alpha" & $i & " beta" & $i
    if i < 11: topicTitle.add " deutlich"
    if i == 11: topicTitle.add " zahl"
    articles.add art(2000 + int64(i) * 60, topicTitle)
  let stories = cluster(articles)
  check stories[articles.findBy("Tankstellen")].arts.len == 1, "filler words alone do not make a story"

block:
  # three shared informative terms are enough even when each is common (a big story keeps growing)
  var articles = @[art(1000, "Rücktritt Arbeitsministerin Bas"), art(1100, "Reaktionen Rücktritt Arbeitsministerin Bas")]
  for i in 0 ..< 360:
    var topicTitle = "Thema alpha" & $i & " beta" & $i
    if i < 12: topicTitle.add " rücktritt arbeitsministerin bas"   # df 14 = maxDf of 362 articles
    articles.add art(2000 + int64(i) * 60, topicTitle)
  let stories = cluster(articles)
  check stories[articles.findBy("Reaktionen")].arts.len >= 2, "three shared terms still join"

# --- streamgraph: bands stack without gaps around a centre line
block:
  check buildStream(@[], @[], @[]).order.len == 0, "empty input gives an empty stream"
  var articles = @[art(Bucket * 100, "eins"), art(Bucket * 100 + 10, "zwei"), art(Bucket * 110, "drei"), art(Bucket * 120, "vier")]
  let stories = @[Story(arts: @[0'i32, 1, 2], first: articles[0].ts, last: articles[2].ts), Story(arts: @[3'i32], first: articles[3].ts, last: articles[3].ts)]
  let story = buildStream(articles, stories, @[0'i32, 1])
  check story.order.len == 2, "one layer per shown story"
  check story.peak[0] <= story.peak[1], "layers ordered by their peak"
  var ok = true
  for bucket in 0 ..< story.nb:
    if abs((story.y0[0][bucket] + story.y1[^1][bucket])) > 0.001: ok = false          # centred: bottom edge of the first = -top edge of the last
    if abs(story.y1[0][bucket] - story.y0[1][bucket]) > 0.001: ok = false              # no gap between the layers
  check ok, "bands are stacked and centred"
  check story.total > 0, "thickest column measured"
  check sampleAt(story.y0[0], 0.5) == story.y0[0][0], "sampling at a bucket centre gives the bucket value"
  check sampleAt(story.y0[0], -3) == story.y0[0][0], "sampling clamps on the left"

if failures == 0: echo "test_cluster: all ok"
quit(if failures == 0: 0 else: 1)
