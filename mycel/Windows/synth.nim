## Synthetische Artikel fuer Lasttests (Performance, Layout). Rein, deterministisch.
import graph

const
  Starts = ["Kor", "Mal", "Ben", "Tri", "Vel", "San", "Dro", "Pel", "Gar", "Nor",
    "Lin", "Zar", "Hel", "Bru", "Cas", "Fen", "Mor", "Quin", "Ros", "Tal"]
  Middles = ["a", "e", "o", "i", "u", "ar", "en", "or", "el", "an"]
  Ends = ["dor", "mir", "ton", "sen", "vik", "lan", "bur", "nes", "rod", "kai"]

type Rng = object
  state: uint32

func next(rng: var Rng): uint32 =
  rng.state = rng.state * 1664525'u32 + 1013904223'u32
  rng.state shr 8

func pick(rng: var Rng, n: int): int = int(rng.next() mod n.uint32)

func word(rng: var Rng): string =
  Starts[rng.pick(Starts.len)] & Middles[rng.pick(Middles.len)] & Ends[rng.pick(Ends.len)]

func syntheticArticles*(n: int, topics = 60, seed = 7'u32,
    nowUnix: int64 = 1_800_000_000): seq[ArticleRec] =
  ## `n` Artikel zu `topics` Themen (ungleich verteilt), ueber 5 Tage verstreut,
  ## mit 5 Quellen. Jedes Thema hat einen festen Wortschatz, damit Cluster entstehen.
  var rng = Rng(state: seed)
  var vocab = newSeq[seq[string]](topics)
  var center = newSeq[int64](topics)
  for topic in 0 ..< topics:
    for _ in 0 ..< 7: vocab[topic].add word(rng)
    center[topic] = nowUnix - int64(rng.pick(5 * 24 * 3600))
  for i in 0 ..< n:
    # quadratische Gewichtung: wenige grosse, viele kleine Themen
    let topicA = rng.pick(topics)
    let topicB = rng.pick(topics)
    let topic = min(topicA, topicB)
    var title = ""
    for _ in 0 ..< 4: title.add vocab[topic][rng.pick(vocab[topic].len)] & " "
    title.add word(rng)
    var summary = ""
    for _ in 0 ..< 9: summary.add vocab[topic][rng.pick(vocab[topic].len)] & " "
    summary.add "."
    result.add ArticleRec(id: 1000 + i, feedId: 1 + rng.pick(5), title: title,
      summary: summary, link: "https://example.org/" & $i,
      published: center[topic] + int64(rng.pick(36 * 3600)) - 18 * 3600)
