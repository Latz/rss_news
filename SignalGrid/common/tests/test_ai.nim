## Offline tests of the AI rating logic.  nim c -r tests/test_ai.nim
import std/[json, strutils, os]
import ../src/[ai, types, analytics]

proc story(id: uint64, title: string, time: int64 = 1000, feed: int32 = 0, cover: uint8 = 0): Story =
  Story(id: id, title: title, t: time, feed: feed, cover: cover, summary: "")

proc reply(items: string): string =
  $(%*{"choices": [{"message": {"content": items}}],
       "usage": {"prompt_tokens": 100, "completion_tokens": 20, "prompt_tokens_details": {"cached_tokens": 64}}})

block clipping:
  doAssert clip("short", 50) == "short"
  doAssert clip("one two three four five six", 12).endsWith("...")
  doAssert clip("First sentence. Second sentence here.", 18) == "First sentence."
  let cut = clip("ääääääääää", 5)          # never splits a UTF-8 sequence
  doAssert cut.endsWith("...") and cut.len <= 8

block junk:
  doAssert isAdvertising("Anzeige: Neue Matratzen", "")
  doAssert isAdvertising("[Werbung] Rabatt", "")
  doAssert isAdvertising("Tolle Uhr (Anzeige)", "")
  doAssert not isAdvertising("Anzeigenmarkt wächst", "")
  doAssert not isAdvertising("ChatGPT-Werbung kommt", "")
  var cfg = defaultAiCfg()
  var stories2 = @[story(1, "Anzeige: Kaufen"), story(2, "Regierung beschließt Gesetz")]
  doAssert markJunk(stories2, cfg, 1000) == 1
  doAssert stories2[0].aiDone and stories2[0].ctype == CtSponsored and stories2[0].score == 100
  doAssert not stories2[1].aiDone

block exclusion:
  doAssert isExcluded("Bundesliga: Fußball heute", ["fußball"])
  doAssert isExcluded("FUSSBALL", ["fussball"])
  doAssert not isExcluded("Wirtschaft", ["fußball"])
  doAssert not isExcluded("Wirtschaft", [])
  doAssert isExcluded("Show HN: my tool", ["/^show hn/"])           # regex entries, case-insensitive
  doAssert isExcluded("Bitcoin and cryptocurrency", [r"/\bcrypto(currency)?\b/"])
  doAssert not isExcluded("Cryptography news", [r"/\bcrypto(currency)?\b/"])
  doAssert validIgnore("/^ok$/").len == 0 and validIgnore("word").len == 0 and validIgnore("/(/").len > 0
  doAssert not isExcluded("anything", ["/(/"])                      # an invalid regex never matches

block excludedCategory:
  var cfg = defaultAiCfg()
  cfg.excluded = @["sports"]
  var sample = story(1, "Team wins final")
  sample.cat = "Sports"
  doAssert not hiddenByAi(sample, cfg, 1000)                   # not rated yet: no category to match
  sample.aiDone = true
  doAssert hiddenByAi(sample, cfg, 1000)                       # AI category matches the ignore list
  sample.cat = "Politics"
  doAssert not hiddenByAi(sample, cfg, 1000)
  cfg.excluded = @["/^spor/"]
  sample.cat = "Sports"
  doAssert hiddenByAi(sample, cfg, 1000)                       # regex entries work on the category too

block pending:
  var cfg = defaultAiCfg()
  cfg.maxBatch = 2
  cfg.maxAgeHours = 1
  cfg.excluded = @["sport"]
  let now = 10_000'i64
  var stories2 = @[story(1, "a", now - 10), story(2, "Sport heute", now - 20), story(3, "c", now - 30),
             story(4, "d", now - 40), story(5, "old", now - 7200)]
  stories2[2].aiDone = true
  doAssert pendingForAi(stories2, cfg, now) == @[0, 3]          # excluded, rated skipped, capped at 2
  cfg.maxBatch = 10
  stories2[3].aiTries = MaxAiTries.uint8
  stories2[0].lead = 99
  doAssert pendingForAi(stories2, cfg, now).len == 0            # folded, out of retries, rated, excluded, too old

block requestBody:
  var cfg = defaultAiCfg()
  cfg.model = "m1"
  cfg.interests = "nim\nrust"
  let items = @[AiItem(id: 1, source: "BBC", age: "1 h ago", title: "T1", snippet: "S1"),
                AiItem(id: 2, source: "Heise", age: "2 h ago", title: "T2", snippet: "")]
  let known = @[AiItem(id: 1001, source: "BBC", age: "3 h ago", title: "K1")]
  let body = parseJson(buildRequestBody(items, @["Tech", ""], cfg, known, "2026-10-10 12:00 Saturday"))
  doAssert body["model"].getStr == "m1"
  doAssert body["temperature"].getInt == 0
  doAssert body["response_format"]["json_schema"]["strict"].getBool
  doAssert body["response_format"]["json_schema"]["schema"]["properties"]["items"]["items"]["required"].len == 9      # incl. the keywords field
  let user = body["messages"][1]["content"].getStr
  doAssert user.startsWith("Categories: [Tech]\nInterests: nim rust\n")
  doAssert "Sources: S1=BBC, S2=Heise" in user
  doAssert "Known (story_ref only):\n1001|S1|3 h ago|K1" in user
  doAssert "New:\n1|S1|1 h ago|T1|S1\n2|S2|2 h ago|T2|" in user
  doAssert "{lang}" notin body["messages"][0]["content"].getStr
  doAssert "English" in body["messages"][0]["content"].getStr

block parsing:
  let good = reply("""{"items":[{"i":1,"c":"Tech","s":15,"u":"sum","r":0,"h":"","t":true,"k":"breaking"},
    {"i":2,"c":"other","s":0.4,"u":"","r":1001,"h":"head","t":false,"k":"bogus"},
    {"i":9,"c":"X","s":5,"u":"","r":0,"h":"","t":false,"k":"standard"},
    {"i":3,"s":"x"}]}""")
  let outcome = parseAiResponse(good, @[1, 2, 3], @["tech"], @[1001])
  doAssert outcome.ok and outcome.ratings.len == 2                    # unknown id and non-numeric score dropped
  doAssert outcome.ratings[0].score == 10.0 and outcome.ratings[0].category == "tech" and outcome.ratings[0].timeless
  doAssert outcome.ratings[0].contentType == CtBreaking
  doAssert outcome.ratings[1].score == 1.0 and outcome.ratings[1].category == FallbackCategory
  doAssert outcome.ratings[1].storyRef == 1001 and outcome.ratings[1].contentType == CtStandard
  doAssert outcome.promptTokens == 100 and outcome.cachedTokens == 64 and outcome.completionTokens == 20

  let fenced = reply("```json\n{\"items\":[{\"i\":1,\"c\":\"A\",\"s\":5}]}\n```")
  doAssert parseAiResponse(fenced, @[1], @[]).ok

  let cutOff = reply("""{"items":[{"i":1,"c":"A","s":5,"u":"x"},{"i":2,"c":"B","s":6,"u":"unfin""")
  let salvaged = parseAiResponse(cutOff, @[1, 2], @[])
  doAssert salvaged.ok and salvaged.ratings.len == 1 and salvaged.ratings[0].id == 1

  doAssert not parseAiResponse("""{"error":{"message":"bad key\nmore"}}""", @[1], @[]).ok
  doAssert parseAiResponse("""{"error":{"message":"bad key\nmore"}}""", @[1], @[]).error == "bad key"
  let refusal = $(%*{"choices": [{"message": {"content": "", "refusal": "no"}}]})
  doAssert parseAiResponse(refusal, @[1], @[]).error == "refused"
  doAssert not parseAiResponse("not json", @[1], @[]).ok
  doAssert not parseAiResponse(reply("""{"items":[]}"""), @[1], @[]).ok

block applying:
  var stories2 = @[story(10, "lead", 900), story(11, "follower", 800), story(12, "unrated", 700),
             story(13, "known lead", 600)]
  stories2[3].aiDone = true
  stories2[3].score = 600
  let outcome = AiOutcome(ok: true, ratings: @[
    AiRating(id: 1, category: "Tech", score: 8, summary: "s", headline: "h", storyRef: 0, contentType: CtAnalysis),
    AiRating(id: 2, category: "Tech", score: 5, storyRef: 1),
    AiRating(id: 3, category: "Tech", score: 4, storyRef: 1001)])
  # batch = stories 0,1,2 ; known context 1001 = story 3
  applyRatings(stories2, @[0, 1, 2], outcome, @[3])
  doAssert stories2[0].aiDone and stories2[0].score == 800 and stories2[0].ctype == CtAnalysis and stories2[0].cat == "Tech"
  doAssert stories2[1].lead == 10                               # folded into story 0
  doAssert stories2[2].lead == 13                               # folded into the known lead
  doAssert stories2[0].lead == 0

  var ss2 = @[story(1, "a"), story(2, "b")]
  applyRatings(ss2, @[0, 1], AiOutcome(ok: false, error: "boom"))
  doAssert ss2[0].aiTries == 1 and ss2[1].aiTries == 1 and not ss2[0].aiDone
  applyRatings(ss2, @[0, -1], AiOutcome(ok: true, ratings: @[AiRating(id: 1, score: 3, category: "X")]))
  doAssert ss2[0].aiDone and ss2[1].aiTries == 1          # vanished story (-1) is skipped safely

block ranking:
  let now = 100_000'i64
  proc near(first, second: float): bool = abs(first - second) < 0.001
  var sample = story(1, "x", now - 600, cover = 1)
  sample.aiDone = true
  sample.score = 635                                           # AI score 6.35 (kept in hundredths)
  doAssert near(aiScore(sample), 6.35)
  doAssert near(effScore(sample, now), 6.35 + (1.0 - 3.0 * 600 / 172800))  # fresh: +1 falling to -2 at 48 h
  doAssert effInt(sample, now) == 7
  sample.t = now - 30 * 3600
  doAssert near(effScore(sample, now), 6.35 - 0.875)           # 30 h: already a penalty
  doAssert effInt(sample, now) == 5
  sample.t = now - 60 * 3600
  doAssert near(effScore(sample, now), 4.35)                   # -2 at most
  sample.timeless = true
  doAssert near(effScore(sample, now), 6.35)                   # timeless: no age penalty
  sample.timeless = false
  sample.t = now - 10 * 3600
  sample.cover = 5
  doAssert near(effScore(sample, now), 8.725) and effInt(sample, now) == 9     # +2 for the sources (capped), +0.375 fresh
  sample.ctype = CtBreaking
  doAssert near(effScore(sample, now), 8.725) and effInt(sample, now) == 9     # sources + breaking: bonuses together capped at +2
  sample.t = now - 600
  doAssert near(effScore(sample, now), 8.35 + (1.0 - 3.0 * 600 / 172800))  # freshness is outside the cap: new stories gain
  sample.t = now - 30 * 3600
  doAssert near(effScore(sample, now), 6.35 + 2.0 - 0.875)     # the staleness penalty is not capped away
  sample.t = now - 10 * 3600
  sample.ctype = CtRoundup
  doAssert near(effScore(sample, now), 5.0)                    # roundups never exceed 5
  sample.score = 1000
  sample.ctype = CtAnalysis
  doAssert near(effScore(sample, now), 12.375)                 # no clamp at 10: top stories keep their order
  doAssert effInt(sample, now) == 10                           # the interface still shows 1..10
  # the fine value ranks stories that the interface shows with the same whole number
  var first = story(10, "a", now - 3600, cover = 1)
  var second = story(11, "b", now - 7200, cover = 1)
  for item in [addr first, addr second]:
    item[].aiDone = true
    item[].score = 600
  doAssert effInt(first, now) == effInt(second, now) and effScore(first, now) > effScore(second, now)
  second.score = 620
  doAssert effScore(second, now) > effScore(first, now)            # 0.20 more AI score outweighs one hour of freshness (0.17)
  var unrated = story(2, "unrated", now - 600, cover = 4)
  doAssert effScore(unrated, now) >= 1.0 and effScore(unrated, now) <= HeuristicMax.float   # heuristic stays below confident AI ratings
  doAssert effScore(story(3, "u", now - 600, cover = 1), now) <= effScore(unrated, now)
  doAssert heuristicScore(2, 600) > heuristicScore(3, 30 * 3600)    # without the AI: new beats old with one source more

block hidden:
  var cfg = defaultAiCfg()
  var sample = story(1, "Sport heute")
  doAssert not hiddenByAi(sample, cfg, 2000)
  cfg.excluded = @["sport"]
  doAssert hiddenByAi(sample, cfg, 2000)
  cfg.excluded = @[]
  sample.aiDone = true
  sample.score = 200
  sample.ctype = CtSponsored
  doAssert hiddenByAi(sample, cfg, 2000)
  sample.ctype = CtStandard
  cfg.minScore = 5
  doAssert hiddenByAi(sample, cfg, 1000 + 7200)
  sample.score = 900
  doAssert not hiddenByAi(sample, cfg, 1000 + 7200)

block decimals:
  let dec = parseAiResponse(reply("""{"items":[{"i":1,"c":"A","s":7.346},{"i":2,"c":"B","s":3}]}"""), @[1, 2], @[])
  doAssert dec.ok and dec.ratings[0].score == 7.35 and dec.ratings[1].score == 3.0   # two decimals kept
  var stories = @[story(1, "a"), story(2, "b")]
  applyRatings(stories, @[0, 1], dec)
  doAssert stories[0].score == 735 and stories[1].score == 300

block usage:
  doAssert fmtTok(0) == "0" and fmtTok(999) == "999"
  doAssert fmtTok(1000) == "1.0k" and fmtTok(1234) == "1.2k" and fmtTok(999_999) == "1.0M"
  doAssert fmtTok(1_500_000) == "1.5M"
  doAssert usageLine(0, 0, 0) == "in 0  out 0"
  doAssert usageLine(12_300, 0, 1200) == "in 12.3k  out 1.2k"
  doAssert usageLine(10_000, 6_400, 500) == "in 10.0k (64% cached)  out 500"
  doAssert usageLine(100, 500, 1) == "in 100 (100% cached)  out 1"   # never above 100 %

block providers:
  # nothing is built in: an empty config is unusable and says what is missing
  var config = defaultAiCfg()
  config.enabled = true
  doAssert config.baseUrl == "" and config.model == "" and config.api == "openai"
  doAssert aiProblem(config) == "no url" and not aiAvailable(config)
  config.baseUrl = "https://x.test/v1"
  doAssert aiProblem(config) == "no model"
  config.model = "m"
  doAssert aiProblem(config) == "no key"
  config.keyEnv = "SIGNALGRID_TEST_KEY_XYZ"
  putEnv("SIGNALGRID_TEST_KEY_XYZ", "")
  doAssert aiProblem(config) == "no key"
  putEnv("SIGNALGRID_TEST_KEY_XYZ", "k-env")
  doAssert effectiveKey(config) == "k-env" and aiAvailable(config)
  config.apiKey = "k-file"
  doAssert effectiveKey(config) == "k-file"                    # the file wins over the environment
  delEnv("SIGNALGRID_TEST_KEY_XYZ")

  # openai style: bearer token, structured-output modes
  let items = @[AiItem(id: 1, source: "S", age: "1 h ago", title: "T")]
  var outcome = config
  outcome.headers = @[("X-Title", "SignalGrid")]
  var (bearer, hdrs) = requestHeaders(outcome, "k1")
  doAssert bearer == "k1" and hdrs == @[("X-Title", "SignalGrid")]
  (bearer, hdrs) = requestHeaders(outcome, "none")
  doAssert bearer == ""                                    # local server: no credentials
  doAssert parseJson(buildRequestBody(items, @[], outcome))["response_format"]["type"].getStr == "json_schema"
  outcome.jsonMode = "object"
  doAssert parseJson(buildRequestBody(items, @[], outcome))["response_format"]["type"].getStr == "json_object"
  outcome.jsonMode = "none"
  doAssert not parseJson(buildRequestBody(items, @[], outcome)).hasKey("response_format")

  # anthropic style: x-api-key + version header, system prompt on top level, max_tokens required
  var first = config
  first.api = "anthropic"
  first.maxTokens = 2000
  (bearer, hdrs) = requestHeaders(first, "ak")
  doAssert bearer == "" and ("x-api-key", "ak") in hdrs and ("anthropic-version", "2023-06-01") in hdrs
  let aiBody = parseJson(buildRequestBody(items, @["Tech"], first))
  doAssert aiBody["max_tokens"].getInt == 2000 and aiBody["model"].getStr == "m"
  doAssert aiBody["system"].getStr.startsWith("Editor: prioritises headlines")
  doAssert aiBody["messages"].len == 1 and aiBody["messages"][0]["role"].getStr == "user"
  doAssert not aiBody.hasKey("response_format")
  doAssert "New:\n1|S1|1 h ago|T|" in aiBody["messages"][0]["content"].getStr

  let aresp = $(%*{"content": [{"type": "text", "text": "```json\n{\"items\":[{\"i\":1,\"c\":\"Tech\",\"s\":6}]}\n```"}],
                   "stop_reason": "end_turn",
                   "usage": {"input_tokens": 100, "cache_read_input_tokens": 400, "cache_creation_input_tokens": 0,
                             "output_tokens": 30}})
  let aiResponse = parseAiResponse(aresp, @[1], @[])
  doAssert aiResponse.ok and aiResponse.ratings[0].score == 6
  doAssert aiResponse.promptTokens == 500 and aiResponse.cachedTokens == 400 and aiResponse.completionTokens == 30
  doAssert parseAiResponse($(%*{"type": "error", "error": {"type": "authentication_error", "message": "invalid x-api-key"}}),
                           @[1], @[]).error == "invalid x-api-key"
  doAssert parseAiResponse($(%*{"content": [], "stop_reason": "refusal"}), @[1], @[]).error == "refused"

block misc:
  var otherConfig = defaultAiCfg()
  otherConfig.baseUrl = " https://x.test/v1/ "
  doAssert endpointUrl(otherConfig) == "https://x.test/v1/chat/completions"
  otherConfig.baseUrl = "https://x.test/v1/chat/completions"
  doAssert endpointUrl(otherConfig) == "https://x.test/v1/chat/completions"     # full URL is kept
  otherConfig.api = "anthropic"
  otherConfig.baseUrl = "https://api.example.test/v1"
  doAssert endpointUrl(otherConfig) == "https://api.example.test/v1/messages"
  doAssert cleanCategory("   ", @[]) == FallbackCategory
  doAssert cleanCategory("tECH", @["Tech"]) == "Tech"
  doAssert ageLabel(30) == "1 min ago" and ageLabel(7200) == "2 h ago" and ageLabel(86400) == "1 day ago"
  doAssert not aiAvailable(defaultAiCfg())                # disabled by default

block languagesAndKeywords:
  var cfg = defaultAiCfg()
  let auto = systemPrompt(cfg.lang, cfg.textLang, cfg.keywords)
  doAssert "language of the story's title" in auto and "{tlang}" notin auto and "@@" notin auto
  doAssert "category in English" in auto.toLowerAscii or "the category in English" in auto
  doAssert "\"w\":\"keywords" in auto
  doAssert "English" in systemPrompt("English", "German", true) and "in German" in systemPrompt("English", "German", true)
  let off = systemPrompt("English", "", false)
  doAssert "\"w\"" notin off and "@@" notin off
  cfg.keywords = false
  let body = parseJson(buildRequestBody(@[AiItem(id: 1, source: "S", age: "1 h ago", title: "T")], @[], cfg))
  doAssert body["response_format"]["json_schema"]["schema"]["properties"]["items"]["items"]["required"].len == 8
  doAssert cleanKeywords(" Merz, BUDGET ;germany, merz, a, b, c") == "merz, budget, germany, a"
  doAssert cleanKeywords("") == "" and cleanKeywords("x" .repeat(30)) == ""
  let outcome = parseAiResponse(reply("""{"items":[{"i":1,"c":"Tech","s":7,"u":"","r":0,"h":"","t":false,"k":"standard","w":"Merz, Budget"},
    {"i":2,"c":"Tech","s":5,"u":"","r":0,"h":"","t":false,"k":"standard"}]}"""), @[1, 2], @["tech"], @[])
  doAssert outcome.ok and outcome.ratings[0].keywords == "merz, budget" and outcome.ratings[1].keywords == ""
  var stories2 = @[story(1, "Merz verteidigt Haushalt"), story(2, "German government defends budget")]
  applyRatings(stories2, @[0, 1], outcome)
  doAssert stories2[0].kw == "merz, budget"

block crossLanguage:
  var german = story(1, "Merz verteidigt Haushalt", feed = 0)
  var english = story(2, "German government defends spending plan", feed = 1)
  var stories2 = @[german, english]
  recomputeCover(stories2, 1000)
  doAssert stories2[0].cover == 0 and stories2[1].cover == 0          # no shared tokens: not recognised without keywords
  stories2[0].kw = "merz, budget, germany"
  stories2[1].kw = "merz, budget, germany"
  recomputeCover(stories2, 1000)
  doAssert stories2[0].cover == 2 and stories2[1].cover == 2          # the language-neutral keywords meet
  doAssert related(stories2, 0).len == 1

block duplicates:
  var list = @[story(1, "Haushalt  beschlossen", 900), story(2, "haushalt beschlossen", 800, feed = 1),
               story(3, "Anderes", 700), story(4, "Folge", 600), story(5, "Anderes", 700 - 49 * 3600)]
  list[3].lead = 3                                              # folded by the AI
  var view = @[0'i32, 1, 2, 3, 4]
  foldDuplicates(list, view, false)
  doAssert view == @[0'i32, 2, 4]                               # same title / AI fold gone, the recurring one stays
  list[0].read = true
  view = @[1'i32, 2]
  foldDuplicates(list, view, true)
  doAssert view == @[2'i32]                                     # the unread copy of a read story stays hidden
  doAssert sameStory(list[2], list[3]) and not sameStory(list[2], list[4])

block sameKeywords:
  var list = @[story(1, "Explosion in Serbien", 100_000), story(2, "Serbia blast", 90_000, feed = 1),
               story(3, "Serbia government", 80_000), story(4, "Follower", 70_000), story(5, "Old blast", 100_000 - 25 * 3600)]
  list[0].kw = "serbia, explosion, factory"
  list[1].kw = "serbia, factory, explosion, sabotage"
  list[2].kw = "serbia, factory, government"                    # only two shared
  list[3].lead = 2                                              # AI follower of the swallowed story
  list[4].kw = list[0].kw                                       # too old
  var view = @[0'i32, 1, 2, 3, 4]
  foldDuplicates(list, view, false)
  doAssert view == @[0'i32, 2, 4]
  doAssert sameStory(list[0], list[1]) and not sameStory(list[0], list[2]) and not sameStory(list[0], list[4])

block mixedLanguageKeywords:
  # the model writes the keywords now in English, now in German: the stems make them one story
  var list = @[story(1, "Staatstrauer nach Explosion", 100_000), story(2, "Serbia blast", 90_000),
               story(3, "Serbien: Regierung", 80_000)]
  list[0].kw = "serbien, sprengstofffabrik, explosion, belgrad"
  list[1].kw = "serbia, explosives factory, explosions, belgrade"
  list[2].kw = "serbien, regierung, belgrad"                  # only one keyword shared
  doAssert sameStory(list[0], list[1]) and not sameStory(list[0], list[2])
  var view = @[0'i32, 1, 2]
  foldDuplicates(list, view, false)
  doAssert view == @[0'i32, 2]
  doAssert keywordTokens(list[1]) == @[@["serbi"], @["explo", "facto"], @["explo"], @["belgr"]]
  # one-sided matches do not count: "explosives factory" hits "explosion", but not the other way round
  list[1].kw = "serbia, explosives factory, mourning"
  list[0].kw = "serbien, explosion, staatstrauer"
  doAssert not sameStory(list[0], list[1]) and not sameStory(list[1], list[0])

block mergeStep:
  var list: seq[Story]
  for i, kw in ["serbia, blast", "serbia, blast, factory", "football", "serbia, blast, injured"]:
    var s = story(uint64(i + 1), "Headline " & $i, 1000 - i)
    s.aiDone = true
    s.kw = kw
    s.score = uint16(700 + i * 10)
    list.add s
  let cfg = defaultAiCfg()
  let idx = clusterCandidates(list, cfg, 1000)
  doAssert idx == @[0, 1, 3]                                    # only rows that share a keyword
  let answer = parseClusterResponse(reply("""{"groups":[[1,2,3],[9]]}"""))
  doAssert answer.ok and answer.groups == @[@[1, 2, 3], @[9]]
  applyClusters(list, idx, answer)
  doAssert list[3].lead == 0 and list[0].lead == 4 and list[1].lead == 4       # best rated leads
  doAssert list[0].clustered and not list[2].clustered
  doAssert clusterCandidates(list, cfg, 1000).len == 0          # nothing is compared twice
  list[0].lead = 0                                              # wrong ids from the model: no shared keyword
  list[2].clustered = false
  applyClusters(list, @[0, 2], AiOutcome(ok: true, groups: @[@[1, 2]]))
  doAssert list[0].lead == 0 and list[2].lead == 0
  doAssert not parseClusterResponse("nope").ok
  doAssert "Headline 0" in buildClusterBody(@[AiItem(id: 1, title: "Headline 0")], cfg)
  # only rows that share two keyword words are sent ("israel" alone is not enough)
  var broad: seq[Story]
  for i, kw in ["israel, rain", "israel, fire", "israel, shutdown", "israel, shutdown, budget"]:
    var s = story(uint64(20 + i), "B" & $i, 1000 - i)
    s.aiDone = true
    s.kw = kw
    broad.add s
  doAssert clusterCandidates(broad, cfg, 1000) == @[2, 3]
  # a story that runs for more than a day is still compared, one older than two days is not
  var long: seq[Story]
  for i, age in [0, 30 * 3600, 50 * 3600]:
    var s = story(uint64(40 + i), "L" & $i, 200_000 - age)
    s.aiDone = true
    s.kw = "serbia, explosion, factory " & $i
    long.add s
  doAssert clusterCandidates(long, cfg, 200_000) == @[0, 1]
  # prepared lines: keywords + AI headline before the raw title
  var line = story(9, "tagesschau 20:00 Uhr", 1000)
  line.kw = "serbia, explosion"
  doAssert clusterLine(line) == "serbia, explosion|tagesschau 20:00 Uhr"
  line.hero = "Blast a|b in Serbia"
  doAssert clusterLine(line) == "serbia, explosion|Blast a/b in Serbia"
  # the guard compares single words: "shutdown" in "government shutdown", plural s
  var pair = @[story(11, "A", 1000), story(12, "B", 999), story(13, "C", 998)]
  pair[0].kw = "trump, shutdown, budget, usa"
  pair[1].kw = "trump, spending bill, government shutdowns, funding"
  pair[2].kw = "trump, cuba, turkey"                            # only one word shared
  applyClusters(pair, @[0, 1, 2], AiOutcome(ok: true, groups: @[@[1, 2, 3]]))
  doAssert pair[1].lead == 11 or pair[0].lead == 12
  doAssert pair[2].lead == 0
  # a two-word name is still one keyword: "new york" alone does not merge
  var city = @[story(31, "SantaCon", 1000), story(32, "Shen Yun raid", 999)]
  city[0].kw = "santacon, new york"
  city[1].kw = "shen yun, raid, new york"
  for s in city.mitems: s.aiDone = true
  doAssert clusterCandidates(city, cfg, 1000).len == 0
  applyClusters(city, @[0, 1], AiOutcome(ok: true, groups: @[@[1, 2]]))
  doAssert city[0].lead == 0 and city[1].lead == 0

block titleWords:
  # umlauts and ß are letters, typographic quotes are not
  doAssert tokens("Fußball-Bundesliga: Übergriff „Kein Leben“") == @["fußball-bundesliga", "übergriff", "kein", "leben"]
  doAssert titleStems("Fußball-Bundesliga: Explosionen in serbischer Fabrik 2026") ==
    @["fußba", "bunde", "explo", "serbi", "fabri"]

block foldByTitle:
  # without the AI: the same event in other words folds, two matches of the same league do not
  var list = @[story(1, "Explosion in serbischer Sprengstofffabrik: Elf Tote", 100_000),
               story(2, "Serbien: Elf Tote nach Explosion in Sprengstofffabrik", 99_000, feed = 1),
               story(3, "Fußball-Bundesliga: Dortmund siegt in Augsburg", 98_000),
               story(4, "Fußball-Bundesliga: Schalke siegt in Hamburg", 97_000, feed = 1),
               story(5, "Bundesliga: Leipzig siegt in Bremen", 96_000),
               story(6, "Wetter: Schnee und Glätte zum Advent", 95_000)]
  var view = @[0'i32, 1, 2, 3, 4, 5]
  foldDuplicates(list, view, false)
  doAssert view.len == 6                                        # off by default (the AI does it)
  foldDuplicates(list, view, false, byTitle = true)
  doAssert view == @[0'i32, 2, 3, 4, 5]

echo "test_ai: all passed"
