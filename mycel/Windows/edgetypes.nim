## Kantentypen und ihre Heuristik. Rein, deterministisch.
##
## Zwei verwandte Artikel (Aehnlichkeit ueber der Schwelle) sind
##  - CONFIRMS, wenn *verschiedene* Quellen dasselbe berichten (unabhaengige
##    Bestaetigung, hohe Aehnlichkeit),
##  - CONTRADICTS, wenn verschiedene Quellen sich widersprechen: eine Seite
##    enthaelt ein Dementi-/Widerspruchswort, die andere nicht, oder die
##    Negation im Titel ist gegenlaeufig (Quellen-Distanz-Heuristik),
##  - sonst RELATED (auch jede Verbindung innerhalb derselben Quelle).
import std/[strutils, unicode]

type
  EdgeKind* = enum
    ekRelated, ekConfirms, ekContradicts, ekDerivesFrom

const
  ConfirmMinSim* = 0.35'f32       ## Mindest-Aehnlichkeit fuer CONFIRMS
  ContradictMinSim* = 0.30'f32    ## Mindest-Aehnlichkeit fuer CONTRADICTS
  NegationMinSim = 0.40'f32       ## Negations-Gegensatz braucht engere Verwandtschaft

  DenialCues = ["dementiert", "dementi", "bestreitet", "bestreiten", "widerspricht",
    "widersprechen", "widerlegt", "weist zurück", "weisen zurück", "zurückgewiesen",
    "falsch", "gegenteil", "umstritten", "zweifel", "unwahr", "irreführend",
    "entgegen", "fake"]
  Negations = ["nicht", "kein", "keine", "keinen", "keiner", "keinem", "nie",
    "niemals", "ohne"]

func words(text: string): seq[string] =
  ## Kleingeschriebene Woerter (Buchstaben/Ziffern).
  var cur = ""
  for r in text.runes:
    if r.isAlpha or (r.int < 128 and char(r.int) in {'0' .. '9'}):
      cur.add r.toUTF8
    elif cur.len > 0:
      result.add cur.toLower
      cur.setLen(0)
  if cur.len > 0: result.add cur.toLower

func hasDenialCue(textLower: string): bool =
  for c in DenialCues:
    if c in textLower: return true

func negatedTargets(title: string): seq[string] =
  ## Woerter, die im Titel unmittelbar (bis zu zwei Woerter) hinter einer Negation
  ## stehen: "keine Waffenruhe" -> ["waffenruhe"]. Eine Negation, die nichts Gemeinsames
  ## verneint ("keine Wunderwaffe" im Zitat), ist kein Widerspruch zwischen den Quellen.
  let w = words(title)
  for i in 0 ..< w.len:
    if w[i] in Negations:
      for k in 1 .. 2:
        if i + k < w.len and w[i + k] notin Negations: result.add w[i + k]

func contradictsByNegation(titleA, titleB: string): bool =
  ## Ein Titel verneint ein Wort, das der andere ohne Verneinung enthaelt.
  let wa = words(titleA)
  let wb = words(titleB)
  let na = negatedTargets(titleA)
  let nb = negatedTargets(titleB)
  for t in na:
    if t in wb and t notin nb: return true
  for t in nb:
    if t in wa and t notin na: return true

func classifyEdge*(feedA, feedB: int, titleA, titleB, summaryA, summaryB: string,
    sim: float32): EdgeKind =
  ## Bestimmt den Kantentyp fuer ein verwandtes Artikelpaar.
  if feedA == feedB: return ekRelated   # gleiche Quelle: keine unabhaengige Aussage
  let ta = titleA.toLower
  let tb = titleB.toLower
  let ca = hasDenialCue(ta & " " & summaryA.toLower[0 ..< min(200, summaryA.len)])
  let cb = hasDenialCue(tb & " " & summaryB.toLower[0 ..< min(200, summaryB.len)])
  if sim >= ContradictMinSim and ca != cb: return ekContradicts
  if sim >= NegationMinSim and contradictsByNegation(titleA, titleB):
    return ekContradicts
  if sim >= ConfirmMinSim: return ekConfirms
  ekRelated
