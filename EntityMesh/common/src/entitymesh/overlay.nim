## Layout of the story chain shown next to a found path: one card per hop with the article that joins the two entities.
## Pure text work (wrapping, clipping, heights) done once when the worker's answer arrives, so painting only reads it.
import std/[unicode, strutils]
import ./model

const
  LineH* = 16'f32
  HeadH* = 20'f32
  CardPad* = 9'f32
  CardGap* = 8'f32
  TitleLines* = 2
  CharW = 6.2'f32                ## estimated width of one character of the 11 px body font

type
  Card* = object
    y*, h*: float32              ## relative to the top of the chain area
    head*: string                ## "Apple  ->  Google"
    title*: seq[string]          ## the article title wrapped to at most TitleLines lines
    meta*: string                ## "heise.de · 3 days ago · +2 more articles"
    hop*: int                    ## index into the hops (the article to open)
    hasArticle*: bool

proc wrap*(text: string, maxRunes, maxLines: int): seq[string] =
  ## Greedy word wrap; what does not fit in maxLines is cut with an ellipsis.
  var line = ""
  var lineLen = 0
  var truncated = false
  for word in strutils.split(text, ' '):
    if word.len == 0: continue
    let wordLength = word.runeLen
    if lineLen > 0 and lineLen + 1 + wordLength > maxRunes:
      result.add line
      line = ""; lineLen = 0
      if result.len == maxLines:
        truncated = true
        break
    if lineLen > 0:
      line.add ' '
      inc lineLen
    var w = word
    if wordLength > maxRunes:                                      # a single word longer than a line
      w = word.runeSubStr(0, maxRunes - 1) & "…"
    line.add w
    lineLen += w.runeLen
  if not truncated and line.len > 0: result.add line
  if truncated and result.len > 0:
    let last = result[^1]
    result[^1] = (if last.runeLen >= maxRunes: last.runeSubStr(0, maxRunes - 1) else: last) & "…"

proc layoutChain*(names: seq[string], hops: seq[Headline], counts: seq[int32], ageText: seq[string],
                  width: float32): seq[Card] =
  ## names: the entities of the path (hops.len + 1 of them); ageText: "3 days ago" per hop.
  let maxRunes = max(8, int((width - 2 * CardPad - 6) / CharW))
  var y = 0'f32
  for k in 0 ..< hops.len:
    var card = Card(y: y, hop: k, hasArticle: hops[k].title.len > 0)
    card.head = (if k + 1 < names.len: names[k] & "  →  " & names[k + 1] else: names[k])
    if card.hasArticle:
      card.title = wrap(hops[k].title, maxRunes, TitleLines)
      card.meta = hops[k].domain & (if ageText.len > k: " · " & ageText[k] else: "")
      if k < counts.len and counts[k] > 1: card.meta.add " · +" & $(counts[k] - 1) & " more"
    else:
      card.title = @["no article found for this link"]
    card.h = CardPad * 2 + HeadH + LineH * float32(card.title.len) + LineH
    y += card.h + CardGap
    result.add card
