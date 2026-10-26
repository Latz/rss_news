## Local DE/EN dictionaries for the tone (X) and fact-density (Y) heuristics.
## Entries are base forms; `lookup` also tries with common inflection suffixes stripped.
## weight: tone in [-1,1]. flags: alarm / constructive / subjective opinion adjective / institution cue.
import std/[tables, strutils]

const
  fAlarm* = 1'u8
  fConstr* = 2'u8
  fOpinion* = 4'u8
  fEntity* = 8'u8

type
  Entry* = object
    w*: float32
    flags*: uint8
  Lexicon* = Table[string, Entry]
  Lang* = enum lgUnknown, lgDe, lgEn

const deTerms = [
  # alarmist / negative
  ("droh", -0.8'f32, fAlarm), ("bedroh", -0.8'f32, fAlarm), ("katastroph", -0.9'f32, fAlarm),
  ("desaster", -0.9'f32, fAlarm), ("krise", -0.7'f32, fAlarm), ("chaos", -0.8'f32, fAlarm),
  ("eskalation", -0.7'f32, fAlarm), ("eskalier", -0.7'f32, fAlarm), ("schock", -0.7'f32, fAlarm),
  ("alarm", -0.7'f32, fAlarm), ("warnung", -0.5'f32, fAlarm), ("warn", -0.4'f32, fAlarm),
  ("crash", -0.8'f32, fAlarm), ("kollaps", -0.9'f32, fAlarm), ("panik", -0.8'f32, fAlarm),
  ("angst", -0.6'f32, fAlarm), ("gefahr", -0.6'f32, fAlarm), ("gefährlich", -0.6'f32, fAlarm),
  ("bedrohlich", -0.7'f32, fAlarm), ("untergang", -0.9'f32, fAlarm), ("zerstör", -0.7'f32, fAlarm),
  ("skandal", -0.8'f32, fAlarm), ("horror", -0.8'f32, fAlarm), ("albtraum", -0.8'f32, fAlarm),
  ("eklat", -0.6'f32, fAlarm), ("absturz", -0.7'f32, fAlarm), ("pleite", -0.7'f32, fAlarm),
  ("debakel", -0.8'f32, fAlarm), ("vernichtend", -0.7'f32, fAlarm), ("explodier", -0.5'f32, fAlarm),
  ("drama", -0.5'f32, fAlarm), ("tragödie", -0.6'f32, fAlarm), ("terror", -0.8'f32, fAlarm),
  ("krieg", -0.6'f32, 0'u8), ("angriff", -0.5'f32, 0'u8), ("tote", -0.6'f32, 0'u8),
  ("tod", -0.5'f32, 0'u8), ("verlust", -0.4'f32, 0'u8), ("verlier", -0.4'f32, 0'u8),
  ("streit", -0.4'f32, 0'u8), ("konflikt", -0.4'f32, 0'u8), ("problem", -0.3'f32, 0'u8),
  ("scheiter", -0.5'f32, 0'u8), ("versagen", -0.5'f32, 0'u8), ("kritik", -0.3'f32, 0'u8),
  ("rückgang", -0.3'f32, 0'u8), ("einbruch", -0.5'f32, 0'u8), ("sorge", -0.4'f32, 0'u8),
  ("verbot", -0.3'f32, 0'u8), ("strafe", -0.3'f32, 0'u8), ("klage", -0.2'f32, 0'u8),
  ("rezession", -0.5'f32, 0'u8), ("inflation", -0.3'f32, 0'u8), ("arbeitslos", -0.4'f32, 0'u8),
  # constructive / positive
  ("fortschritt", 0.7'f32, fConstr), ("lösung", 0.6'f32, fConstr), ("loesung", 0.6'f32, fConstr),
  ("erfolg", 0.7'f32, fConstr), ("durchbruch", 0.8'f32, fConstr), ("einigung", 0.6'f32, fConstr),
  ("hoffnung", 0.6'f32, fConstr), ("chance", 0.5'f32, fConstr), ("verbesser", 0.5'f32, fConstr),
  ("gewinn", 0.5'f32, fConstr), ("wachstum", 0.5'f32, fConstr), ("aufschwung", 0.6'f32, fConstr),
  ("entlast", 0.4'f32, fConstr), ("förder", 0.4'f32, fConstr), ("unterstütz", 0.4'f32, fConstr),
  ("innovation", 0.6'f32, fConstr), ("zuversicht", 0.6'f32, fConstr), ("rettung", 0.5'f32, fConstr),
  ("gelingt", 0.6'f32, fConstr), ("gelung", 0.6'f32, fConstr), ("stärk", 0.4'f32, fConstr),
  ("friede", 0.7'f32, fConstr), ("frieden", 0.7'f32, fConstr), ("versöhn", 0.6'f32, fConstr),
  ("kompromiss", 0.5'f32, fConstr), ("rekord", 0.4'f32, fConstr), ("sieg", 0.5'f32, 0'u8),
  ("gewinnt", 0.5'f32, 0'u8), ("heilung", 0.6'f32, fConstr), ("impf", 0.2'f32, 0'u8),
  ("freude", 0.6'f32, 0'u8), ("glück", 0.5'f32, 0'u8), ("positiv", 0.4'f32, 0'u8),
  ("optimis", 0.5'f32, 0'u8), ("stabil", 0.3'f32, 0'u8), ("entwickl", 0.2'f32, 0'u8),
  ("zukunft", 0.2'f32, 0'u8), ("nachhaltig", 0.4'f32, 0'u8), ("gelungen", 0.5'f32, 0'u8),
  ("vorbildlich", 0.5'f32, 0'u8), ("hilfe", 0.3'f32, 0'u8), ("lob", 0.4'f32, 0'u8),
  # subjective opinion adjectives
  ("skandalös", -0.7'f32, fOpinion), ("unglaublich", 0.0'f32, fOpinion), ("empörend", -0.7'f32, fOpinion),
  ("unfassbar", -0.4'f32, fOpinion), ("absurd", -0.5'f32, fOpinion), ("peinlich", -0.5'f32, fOpinion),
  ("schockierend", -0.7'f32, fOpinion), ("katastrophal", -0.8'f32, fOpinion), ("lächerlich", -0.6'f32, fOpinion),
  ("verheerend", -0.7'f32, fOpinion), ("furchtbar", -0.6'f32, fOpinion), ("schrecklich", -0.6'f32, fOpinion),
  ("fatal", -0.6'f32, fOpinion), ("dreist", -0.5'f32, fOpinion), ("irrsinnig", -0.5'f32, fOpinion),
  ("verantwortungslos", -0.6'f32, fOpinion), ("großartig", 0.6'f32, fOpinion), ("fantastisch", 0.6'f32, fOpinion),
  ("wunderbar", 0.6'f32, fOpinion), ("genial", 0.6'f32, fOpinion), ("beeindruckend", 0.5'f32, fOpinion),
  ("sensationell", 0.4'f32, fOpinion), ("herrlich", 0.5'f32, fOpinion), ("gigantisch", 0.0'f32, fOpinion),
  ("traumhaft", 0.5'f32, fOpinion), ("erbärmlich", -0.7'f32, fOpinion), ("unerträglich", -0.6'f32, fOpinion),
  ("widerlich", -0.6'f32, fOpinion), ("grotesk", -0.5'f32, fOpinion), ("wahnsinn", -0.3'f32, fOpinion),
  # institutions, laws, official roles (entity cues)
  ("bundesregierung", 0'f32, fEntity), ("bundestag", 0'f32, fEntity), ("bundesrat", 0'f32, fEntity),
  ("ministerium", 0'f32, fEntity), ("minister", 0'f32, fEntity), ("kanzler", 0'f32, fEntity),
  ("präsident", 0'f32, fEntity), ("gericht", 0'f32, fEntity), ("gesetz", 0'f32, fEntity),
  ("verfassungsgericht", 0'f32, fEntity), ("staatsanwaltschaft", 0'f32, fEntity), ("polizei", 0'f32, fEntity),
  ("behörde", 0'f32, fEntity), ("kommission", 0'f32, fEntity), ("parlament", 0'f32, fEntity),
  ("regierung", 0'f32, fEntity), ("landtag", 0'f32, fEntity), ("bürgermeister", 0'f32, fEntity),
  ("universität", 0'f32, fEntity), ("studie", 0'f32, fEntity), ("institut", 0'f32, fEntity),
  ("bundesbank", 0'f32, fEntity), ("verordnung", 0'f32, fEntity), ("urteil", 0'f32, fEntity),
  ("sprecher", 0'f32, fEntity), ("chef", 0'f32, fEntity), ("abgeordnete", 0'f32, fEntity)]

const enTerms = [
  # alarmist / negative
  ("threat", -0.8'f32, fAlarm), ("disaster", -0.9'f32, fAlarm), ("catastroph", -0.9'f32, fAlarm),
  ("crisis", -0.7'f32, fAlarm), ("chaos", -0.8'f32, fAlarm), ("escalat", -0.7'f32, fAlarm),
  ("shock", -0.7'f32, fAlarm), ("alarm", -0.7'f32, fAlarm), ("warn", -0.5'f32, fAlarm),
  ("crash", -0.8'f32, fAlarm), ("collapse", -0.9'f32, fAlarm), ("panic", -0.8'f32, fAlarm),
  ("fear", -0.6'f32, fAlarm), ("danger", -0.6'f32, fAlarm), ("deadly", -0.7'f32, fAlarm),
  ("plunge", -0.7'f32, fAlarm), ("plummet", -0.7'f32, fAlarm), ("soar", -0.2'f32, fAlarm),
  ("slam", -0.5'f32, fAlarm), ("blast", -0.5'f32, fAlarm), ("scandal", -0.8'f32, fAlarm),
  ("nightmare", -0.8'f32, fAlarm), ("terror", -0.8'f32, fAlarm), ("devastat", -0.8'f32, fAlarm),
  ("meltdown", -0.8'f32, fAlarm), ("bombshell", -0.6'f32, fAlarm), ("outrage", -0.7'f32, fAlarm),
  ("war", -0.6'f32, 0'u8), ("attack", -0.5'f32, 0'u8), ("dead", -0.6'f32, 0'u8),
  ("death", -0.5'f32, 0'u8), ("killed", -0.6'f32, 0'u8), ("loss", -0.4'f32, 0'u8),
  ("fail", -0.5'f32, 0'u8), ("fall", -0.3'f32, 0'u8), ("conflict", -0.4'f32, 0'u8),
  ("problem", -0.3'f32, 0'u8), ("criticis", -0.3'f32, 0'u8), ("criticism", -0.3'f32, 0'u8),
  ("recession", -0.5'f32, 0'u8), ("inflation", -0.3'f32, 0'u8), ("ban", -0.3'f32, 0'u8),
  ("concern", -0.3'f32, 0'u8), ("fraud", -0.6'f32, 0'u8), ("lawsuit", -0.2'f32, 0'u8),
  ("cut", -0.2'f32, 0'u8), ("decline", -0.3'f32, 0'u8), ("risk", -0.4'f32, 0'u8),
  # constructive / positive
  ("progress", 0.7'f32, fConstr), ("solution", 0.6'f32, fConstr), ("success", 0.7'f32, fConstr),
  ("breakthrough", 0.8'f32, fConstr), ("agreement", 0.6'f32, fConstr), ("deal", 0.3'f32, fConstr),
  ("hope", 0.6'f32, fConstr), ("opportunity", 0.5'f32, fConstr), ("improv", 0.5'f32, fConstr),
  ("gain", 0.5'f32, fConstr), ("growth", 0.5'f32, fConstr), ("recover", 0.5'f32, fConstr),
  ("boost", 0.4'f32, fConstr), ("support", 0.3'f32, fConstr), ("innovat", 0.6'f32, fConstr),
  ("optimis", 0.5'f32, fConstr), ("rescue", 0.5'f32, fConstr), ("peace", 0.7'f32, fConstr),
  ("compromise", 0.5'f32, fConstr), ("record", 0.3'f32, fConstr), ("cure", 0.6'f32, fConstr),
  ("win", 0.5'f32, 0'u8), ("victory", 0.5'f32, 0'u8), ("joy", 0.6'f32, 0'u8),
  ("positive", 0.4'f32, 0'u8), ("stable", 0.3'f32, 0'u8), ("sustainab", 0.4'f32, 0'u8),
  ("help", 0.3'f32, 0'u8), ("praise", 0.4'f32, 0'u8), ("celebrat", 0.5'f32, 0'u8),
  ("benefit", 0.4'f32, 0'u8), ("launch", 0.2'f32, 0'u8), ("approve", 0.3'f32, 0'u8),
  # subjective opinion adjectives
  ("outrageous", -0.7'f32, fOpinion), ("shocking", -0.7'f32, fOpinion), ("incredible", 0.0'f32, fOpinion),
  ("absurd", -0.5'f32, fOpinion), ("disgraceful", -0.7'f32, fOpinion), ("ridiculous", -0.6'f32, fOpinion),
  ("scandalous", -0.7'f32, fOpinion), ("stunning", 0.2'f32, fOpinion), ("appalling", -0.7'f32, fOpinion),
  ("terrible", -0.6'f32, fOpinion), ("horrible", -0.6'f32, fOpinion), ("awful", -0.6'f32, fOpinion),
  ("pathetic", -0.6'f32, fOpinion), ("disastrous", -0.8'f32, fOpinion), ("reckless", -0.5'f32, fOpinion),
  ("shameful", -0.6'f32, fOpinion), ("insane", -0.4'f32, fOpinion), ("brilliant", 0.6'f32, fOpinion),
  ("fantastic", 0.6'f32, fOpinion), ("wonderful", 0.6'f32, fOpinion), ("amazing", 0.5'f32, fOpinion),
  ("magnificent", 0.6'f32, fOpinion), ("remarkable", 0.4'f32, fOpinion), ("great", 0.3'f32, fOpinion),
  ("heroic", 0.5'f32, fOpinion), ("ludicrous", -0.6'f32, fOpinion), ("unbelievable", 0.0'f32, fOpinion),
  # institutions, laws, official roles (entity cues)
  ("government", 0'f32, fEntity), ("congress", 0'f32, fEntity), ("senate", 0'f32, fEntity),
  ("parliament", 0'f32, fEntity), ("ministry", 0'f32, fEntity), ("minister", 0'f32, fEntity),
  ("president", 0'f32, fEntity), ("court", 0'f32, fEntity), ("commission", 0'f32, fEntity),
  ("police", 0'f32, fEntity), ("agency", 0'f32, fEntity), ("university", 0'f32, fEntity),
  ("study", 0'f32, fEntity), ("institute", 0'f32, fEntity), ("regulator", 0'f32, fEntity),
  ("spokesperson", 0'f32, fEntity), ("spokesman", 0'f32, fEntity), ("ruling", 0'f32, fEntity),
  ("legislation", 0'f32, fEntity), ("mayor", 0'f32, fEntity), ("governor", 0'f32, fEntity),
  ("prosecutor", 0'f32, fEntity), ("treasury", 0'f32, fEntity), ("pentagon", 0'f32, fEntity)]

const deTerms2 = [
  ("opfer", -0.5'f32, 0'u8), ("gewalt", -0.6'f32, 0'u8), ("explosion", -0.5'f32, 0'u8),
  ("unfall", -0.4'f32, 0'u8), ("brand", -0.3'f32, 0'u8), ("flucht", -0.3'f32, 0'u8),
  ("schaden", -0.4'f32, 0'u8), ("sanktion", -0.3'f32, 0'u8), ("schwach", -0.3'f32, 0'u8),
  ("ablehn", -0.3'f32, 0'u8), ("festnahme", -0.3'f32, 0'u8), ("verdacht", -0.3'f32, 0'u8),
  ("vorwurf", -0.4'f32, 0'u8), ("vorwürfe", -0.4'f32, 0'u8), ("betrug", -0.6'f32, 0'u8),
  ("korruption", -0.6'f32, 0'u8), ("hass", -0.6'f32, 0'u8), ("rassis", -0.6'f32, 0'u8),
  ("extrem", -0.4'f32, 0'u8), ("missbrauch", -0.7'f32, 0'u8), ("mord", -0.8'f32, 0'u8),
  ("verletzt", -0.5'f32, 0'u8), ("zweifel", -0.3'f32, 0'u8), ("schwierig", -0.3'f32, 0'u8),
  ("streik", -0.3'f32, 0'u8), ("protest", -0.3'f32, 0'u8), ("wut", -0.5'f32, 0'u8),
  ("wütend", -0.5'f32, 0'u8), ("befürcht", -0.4'f32, 0'u8), ("riskant", -0.4'f32, 0'u8),
  ("gefährd", -0.5'f32, 0'u8), ("abbau", -0.3'f32, 0'u8), ("kürzung", -0.3'f32, 0'u8),
  ("ausfall", -0.3'f32, 0'u8), ("ärger", -0.4'f32, 0'u8), ("kriminal", -0.4'f32, 0'u8),
  ("tödlich", -0.6'f32, 0'u8), ("sterben", -0.5'f32, 0'u8), ("starb", -0.5'f32, 0'u8),
  ("leid", -0.4'f32, 0'u8), ("schlecht", -0.4'f32, 0'u8), ("freispruch", 0.3'f32, 0'u8),
  ("gerettet", 0.5'f32, 0'u8), ("gesund", 0.3'f32, 0'u8), ("stark", 0.3'f32, 0'u8),
  ("besser", 0.3'f32, 0'u8), ("feier", 0.4'f32, 0'u8), ("sieger", 0.5'f32, 0'u8),
  ("einig", 0.4'f32, 0'u8), ("hilft", 0.3'f32, 0'u8), ("lockerung", 0.3'f32, 0'u8),
  ("entspann", 0.4'f32, 0'u8), ("gewonnen", 0.5'f32, 0'u8), ("gewinnen", 0.5'f32, 0'u8),
  ("erfreulich", 0.5'f32, 0'u8), ("willkommen", 0.4'f32, 0'u8), ("auszeichnung", 0.4'f32, 0'u8),
  ("preisträger", 0.4'f32, 0'u8), ("nobelpreis", 0.4'f32, 0'u8), ("gute", 0.3'f32, 0'u8),
  ("guten", 0.3'f32, 0'u8), ("liebe", 0.3'f32, 0'u8), ("lösen", 0.3'f32, 0'u8),
  ("rettet", 0.5'f32, 0'u8), ("zuwachs", 0.3'f32, 0'u8), ("kooperation", 0.4'f32, 0'u8),
  ("investition", 0.3'f32, 0'u8), ("anschlag", -0.7'f32, fAlarm), ("waffenruhe", 0.5'f32, fConstr),
  ("entwarnung", 0.5'f32, fConstr), ("aufatmen", 0.5'f32, fConstr)]

const enTerms2 = [
  ("victim", -0.5'f32, 0'u8), ("violence", -0.6'f32, 0'u8), ("shooting", -0.6'f32, 0'u8),
  ("explosion", -0.5'f32, 0'u8), ("accident", -0.4'f32, 0'u8), ("damage", -0.4'f32, 0'u8),
  ("sanction", -0.3'f32, 0'u8), ("weak", -0.3'f32, 0'u8), ("reject", -0.3'f32, 0'u8),
  ("arrest", -0.3'f32, 0'u8), ("suspect", -0.3'f32, 0'u8), ("accus", -0.4'f32, 0'u8),
  ("corrupt", -0.6'f32, 0'u8), ("resign", -0.2'f32, 0'u8), ("hate", -0.6'f32, 0'u8),
  ("racis", -0.6'f32, 0'u8), ("extrem", -0.4'f32, 0'u8), ("abuse", -0.7'f32, 0'u8),
  ("murder", -0.8'f32, 0'u8), ("injur", -0.5'f32, 0'u8), ("uncertain", -0.3'f32, 0'u8),
  ("doubt", -0.3'f32, 0'u8), ("difficult", -0.3'f32, 0'u8), ("struggl", -0.4'f32, 0'u8),
  ("worry", -0.4'f32, 0'u8), ("worries", -0.4'f32, 0'u8), ("tension", -0.4'f32, 0'u8),
  ("strike", -0.3'f32, 0'u8), ("protest", -0.3'f32, 0'u8), ("kill", -0.6'f32, 0'u8),
  ("crime", -0.5'f32, 0'u8), ("trouble", -0.4'f32, 0'u8), ("slump", -0.6'f32, 0'u8),
  ("drop", -0.3'f32, 0'u8), ("bad", -0.4'f32, 0'u8), ("worst", -0.6'f32, 0'u8),
  ("angry", -0.5'f32, 0'u8), ("anger", -0.5'f32, 0'u8), ("allegation", -0.4'f32, 0'u8),
  ("charged", -0.3'f32, 0'u8), ("best", 0.4'f32, 0'u8), ("better", 0.3'f32, 0'u8),
  ("strong", 0.3'f32, 0'u8), ("good", 0.3'f32, 0'u8), ("agree", 0.4'f32, 0'u8),
  ("welcome", 0.4'f32, 0'u8), ("relief", 0.4'f32, 0'u8), ("reopen", 0.3'f32, 0'u8),
  ("ease", 0.3'f32, 0'u8), ("boom", 0.5'f32, 0'u8), ("thrive", 0.5'f32, 0'u8),
  ("safe", 0.3'f32, 0'u8), ("healthy", 0.3'f32, 0'u8), ("save", 0.3'f32, 0'u8),
  ("award", 0.4'f32, 0'u8), ("honour", 0.4'f32, 0'u8), ("honor", 0.4'f32, 0'u8),
  ("hail", 0.4'f32, 0'u8), ("love", 0.4'f32, 0'u8), ("happy", 0.5'f32, 0'u8),
  ("resolv", 0.4'f32, 0'u8), ("wins", 0.5'f32, 0'u8), ("won", 0.5'f32, 0'u8),
  ("invest", 0.3'f32, 0'u8), ("cooperat", 0.4'f32, 0'u8), ("hopeful", 0.5'f32, 0'u8),
  ("ceasefire", 0.5'f32, fConstr), ("truce", 0.4'f32, fConstr)]

const
  deStop = ["der", "die", "das", "und", "ist", "nicht", "ein", "eine", "mit", "von", "zu", "den", "im",
            "für", "auf", "sich", "auch", "es", "dem", "wird", "sind", "bei", "nach", "dass", "wie", "aber"]
  enStop = ["the", "and", "of", "to", "in", "is", "that", "for", "it", "with", "as", "was", "on", "are",
            "by", "this", "be", "at", "from", "has", "have", "but", "not", "will", "said"]
  # inflection suffixes tried in order when an exact lookup misses
  deSuffix = ["en", "er", "es", "e", "n", "s", "t", "te", "ten", "st", "end", "ung", "lich", "isch"]
  enSuffix = ["ing", "ed", "es", "s", "ly", "d", "er", "ers"]
  # extra amount words that count as a number in the fact-density score
  amountWords* = ["prozent", "percent", "million", "millionen", "milliarde", "milliarden", "billion",
                  "billionen", "euro", "dollar", "mrd", "mio", "pounds", "cents", "cent", "dollars", "euros"]

proc build(src: openArray[(string, float32, uint8)]): Lexicon =
  for (w, wt, fl) in src: result[w] = Entry(w: wt, flags: fl)

proc buildMerged(first, second: openArray[(string, float32, uint8)]): Lexicon =
  result = build(first)
  for (w, wt, fl) in second:
    if not result.hasKey(w): result[w] = Entry(w: wt, flags: fl)

let
  deLex* = buildMerged(deTerms, deTerms2)
  enLex* = buildMerged(enTerms, enTerms2)

proc stopHits(words: openArray[string], low: string): bool =
  for w in words:
    if w == low: return true

proc isStop*(lang: Lang, low: string): bool =
  case lang
  of lgDe: stopHits(deStop, low)
  of lgEn: stopHits(enStop, low)
  else: false

proc isAmountWord*(low: string): bool = stopHits(amountWords, low)

proc lookupIn(lex: Lexicon, suffixes: openArray[string], compound: bool, low: string, entry: var Entry): bool =
  if lex.hasKey(low):
    entry = lex[low]; return true
  for suf in suffixes:
    if low.len >= suf.len + 3 and low.endsWith(suf):
      let stem = low[0 ..< low.len - suf.len]
      if lex.hasKey(stem):
        entry = lex[stem]; return true
  # prefix hit for entries stored as stems ("katastroph" matches "katastrophal")
  if low.len >= 7:
    for k in 0 ..< 3:
      let cut = low.len - 1 - k
      if cut >= 6 and lex.hasKey(low[0 ..< cut]):
        entry = lex[low[0 ..< cut]]; return true
  if compound and low.len >= 9:
    # German compounds: the head is the last element ("Schmerzensgeldklage" -> klage). End-anchored only,
    # so "Brandenburg" does not hit "brand". Weakened because the head is not the whole word.
    for k, value in lex:
      if k.len >= 5 and value.w != 0:
        if low.endsWith(k):
          entry = Entry(w: value.w * 0.8'f32, flags: value.flags and not fEntity); return true
        for suf in suffixes:
          if low.len > suf.len + k.len and low.endsWith(k & suf):
            entry = Entry(w: value.w * 0.8'f32, flags: value.flags and not fEntity); return true
  false

proc lookup*(lang: Lang, low: string, entry: var Entry): bool =
  ## Language-specific lookup; with an undetected language both dictionaries are tried.
  case lang
  of lgDe: lookupIn(deLex, deSuffix, true, low, entry)
  of lgEn: lookupIn(enLex, enSuffix, false, low, entry)
  else: lookupIn(deLex, deSuffix, true, low, entry) or lookupIn(enLex, enSuffix, false, low, entry)
