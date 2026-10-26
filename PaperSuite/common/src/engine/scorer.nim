## Stage 2: relevance score of a paper, 0 .. 100. Pure and deterministic.
##
## raw = keywords + category + institution + recency + pdf bonus, squashed with 100 * (1 - exp(-raw / 25)):
## a couple of strong hits already read as "relevant", and no pile of weak hits can reach 100.
##   keyword      weight * (3 if it is in the title) + weight * (1 + ln(n)) for n hits in the abstract
##   category     weight of the primary category; further categories count half; "cs.*" matches a whole archive
##   institution  weight per match in the author/affiliation text (capped)
##   recency      up to 4 points, halving every `halfLifeDays`
import std/[math, strutils]
import ../types

type
  Weighted* = tuple[term: string, weight: float32]

  ScoreConfig* = object
    keywords*: seq[Weighted]      ## lower case words or phrases; negative weights demote
    categories*: seq[Weighted]    ## "cs.SE", or "cs.*" for every cs archive
    institutions*: seq[Weighted]  ## lower case substrings of the author/affiliation text
    halfLifeDays*: float32
    vaultThreshold*: float32      ## papers scoring at least this are downloaded into the vault

const
  TitleFactor = 3.0
  RecencyMax = 4.0
  PdfBonus = 0.5
  InstitutionCap = 6.0
  Squash = 25.0

func defaultScoreConfig*(): ScoreConfig =
  ScoreConfig(
    keywords: @[("compiler", 4'f32), ("static analysis", 4), ("type system", 4), ("type inference", 3),
                ("program synthesis", 3), ("fuzzing", 4), ("memory safety", 4), ("formal verification", 4),
                ("refactoring", 3), ("program repair", 3), ("code generation", 2), ("garbage collection", 3),
                ("rust", 3), ("webassembly", 3), ("sqlite", 3), ("incremental computation", 3),
                ("symbolic execution", 3), ("data race", 3), ("language model", 1), ("quantum", -1),
                # German (HAL and other German-language sources); "~" matches inside compound words
                ("statische analyse", 4), ("~typsystem", 4), ("typinferenz", 3), ("programmsynthese", 3),
                ("speichersicherheit", 4), ("formale verifikation", 4), ("refaktorisierung", 3),
                ("speicherbereinigung", 3), ("symbolische ausführung", 3), ("datenrennen", 3),
                ("~sprachmodell", 1), ("~programmiersprache", 3), ("~softwareentwicklung", 2),
                ("~softwarearchitektur", 2), ("~softwaretest", 3), ("~kompilier", 3), ("inkrementelle berechnung", 3)],
    categories: @[("cs.SE", 5'f32), ("cs.PL", 5), ("cs.CR", 3), ("cs.DB", 3), ("cs.OS", 3), ("cs.DC", 2),
                  ("cs.*", 1)],
    institutions: @[("mit", 1'f32), ("eth zurich", 1), ("inria", 1), ("microsoft research", 1.5), ("fraunhofer", 1),
                    ("max planck", 1), ("rwth", 1), ("helmholtz", 1)],
    halfLifeDays: 14, vaultThreshold: 50)

func isWordChar(character: char): bool = character in {'a'..'z', 'A'..'Z', '0'..'9'}

func countTerm*(hay, term: string): int =
  ## Occurrences of `term` in `hay` as whole words (a plural "s" is accepted). A term starting with "~" is a
  ## stem that also matches inside longer words (German compounds: "~typsystem" finds "Typsysteme"). Both lower case.
  if term.len == 0: return 0
  if term[0] == '~':
    return if term.len > 1: hay.count(term[1 .. ^1]) else: 0
  var i = 0
  while true:
    i = hay.find(term, i)
    if i < 0: break
    var termEnd = i + term.len
    let startOk = i == 0 or not hay[i - 1].isWordChar
    if termEnd < hay.len and hay[termEnd] == 's' and (termEnd + 1 >= hay.len or not hay[termEnd + 1].isWordChar): inc termEnd
    let endOk = termEnd >= hay.len or not hay[termEnd].isWordChar
    if startOk and endOk: inc result
    i += max(term.len, 1)

func categoryWeight(cfg: ScoreConfig, cat: string): float64 =
  for (term, w) in cfg.categories:
    if term == cat or (term.endsWith(".*") and cat.startsWith(term[0 .. ^2])):
      # an exact entry beats a wildcard: keep the largest weight
      result = max(result, w.float64)

func scorePaper*(cfg: ScoreConfig, paper: PaperItem, nowUnix: int64): float32 =
  let title = paper.title.toLowerAscii
  let abs = paper.abstractRaw.toLowerAscii
  var raw = 0.0
  for (term, w) in cfg.keywords:
    let titleHits = countTerm(title, term)
    let abstractHits = countTerm(abs, term)
    if titleHits > 0: raw += w.float64 * TitleFactor
    if abstractHits > 0: raw += w.float64 * (1.0 + ln(abstractHits.float64))
  var first = true
  for cat in paper.category.splitWhitespace:
    raw += cfg.categoryWeight(cat) * (if first: 1.0 else: 0.5)
    first = false
  if cfg.institutions.len > 0:
    let who = paper.authors.join(" ").toLowerAscii
    var inst = 0.0
    for (term, w) in cfg.institutions:
      if countTerm(who, term) > 0: inst += w.float64
    raw += min(inst, InstitutionCap)
  if paper.publishedAt > 0 and cfg.halfLifeDays > 0:
    let ageDays = max(0.0, (nowUnix - paper.publishedAt).float64 / 86400.0)
    raw += RecencyMax * pow(0.5, ageDays / cfg.halfLifeDays.float64)
  if paper.pdfUrl.len > 0: raw += PdfBonus
  result = float32(100.0 * (1.0 - exp(-max(raw, 0.0) / Squash)))

func shouldVault*(cfg: ScoreConfig, score: float32): bool = score >= cfg.vaultThreshold
