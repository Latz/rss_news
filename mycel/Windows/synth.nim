## Synthetische Artikel fuer Lasttests (Performance, Layout). Rein, deterministisch.
import graph

const
  Starts = ["Kor", "Mal", "Ben", "Tri", "Vel", "San", "Dro", "Pel", "Gar", "Nor",
    "Lin", "Zar", "Hel", "Bru", "Cas", "Fen", "Mor", "Quin", "Ros", "Tal"]
  Middles = ["a", "e", "o", "i", "u", "ar", "en", "or", "el", "an"]
  Ends = ["dor", "mir", "ton", "sen", "vik", "lan", "bur", "nes", "rod", "kai"]

type Rng = object
  state: uint32

func next(r: var Rng): uint32 =
  r.state = r.state * 1664525'u32 + 1013904223'u32
  r.state shr 8

func pick(r: var Rng, n: int): int = int(r.next() mod n.uint32)

func word(r: var Rng): string =
  Starts[r.pick(Starts.len)] & Middles[r.pick(Middles.len)] & Ends[r.pick(Ends.len)]

func syntheticArticles*(n: int, topics = 60, seed = 7'u32,
    nowUnix: int64 = 1_800_000_000): seq[ArticleRec] =
  ## `n` Artikel zu `topics` Themen (ungleich verteilt), ueber 5 Tage verstreut,
  ## mit 5 Quellen. Jedes Thema hat einen festen Wortschatz, damit Cluster entstehen.
  var r = Rng(state: seed)
  var vocab = newSeq[seq[string]](topics)
  var center = newSeq[int64](topics)
  for t in 0 ..< topics:
    for _ in 0 ..< 7: vocab[t].add word(r)
    center[t] = nowUnix - int64(r.pick(5 * 24 * 3600))
  for i in 0 ..< n:
    # quadratische Gewichtung: wenige grosse, viele kleine Themen
    let a = r.pick(topics)
    let b = r.pick(topics)
    let t = min(a, b)
    var title = ""
    for _ in 0 ..< 4: title.add vocab[t][r.pick(vocab[t].len)] & " "
    title.add word(r)
    var summary = ""
    for _ in 0 ..< 9: summary.add vocab[t][r.pick(vocab[t].len)] & " "
    summary.add "."
    result.add ArticleRec(id: 1000 + i, feedId: 1 + r.pick(5), title: title,
      summary: summary, link: "https://example.org/" & $i,
      published: center[t] + int64(r.pick(36 * 3600)) - 18 * 3600)
