## Watched topics: what the user wants to be told about. A topic is a name, one or more terms and an optional category;
## it is created in the program from a search (see `paperradar.nim`) or typed into PaperDesk's topic dialog.
##
## A term is a few words. It matches a paper when EVERY word occurs as the beginning of a word in the title or the
## abstract (case-insensitive, umlauts included), the same prefix rule the search box uses: "fuzz" finds "Fuzzing".
## A topic matches when ANY of its terms matches and, if a category is set, the paper lists that category.
## Pure and deterministic, like the scorer.
import std/strutils
from std/unicode import toLower

const
  MaxTopics* = 30
  MaxNameLen* = 40
  MaxTermLen* = 100

type
  Topic* = object
    name*: string
    terms*: seq[string]        ## each a few words, kept as typed (trimmed)
    category*: string          ## "" = any

func isWordByte(character: char): bool = character in {'a'..'z', 'A'..'Z', '0'..'9'} or character.ord >= 128

func hasWordPrefix*(hay, word: string): bool =
  ## `word` occurs at the start of a word of `hay`. Both must already be lower case.
  if word.len == 0: return false
  var i = 0
  while true:
    i = hay.find(word, i)
    if i < 0: return false
    if i == 0 or not hay[i - 1].isWordByte: return true
    inc i

func termMatches*(hayLower, term: string): bool =
  ## Every word of `term` starts a word in `hayLower` (lower case).
  let words = term.toLower.splitWhitespace
  if words.len == 0: return false
  for w in words:
    if not hayLower.hasWordPrefix(w): return false
  true

func matchTopics*(topics: openArray[Topic], title, abstractText, category: string): seq[string] =
  ## Names of the topics the paper matches.
  if topics.len == 0: return
  let hay = (title & " " & abstractText).toLower
  let cats = category.splitWhitespace
  for topic in topics:
    if topic.category.len > 0 and topic.category notin cats: continue
    for term in topic.terms:
      if hay.termMatches(term):
        result.add topic.name
        break

func cleanText(text: string, maxLen: int): string =
  ## Single spaces, at most `maxLen` bytes (not cutting a UTF-8 sequence).
  result = text.splitWhitespace.join(" ")
  if result.len > maxLen:
    var n = maxLen
    while n > 0 and (result[n].ord and 0xC0) == 0x80: dec n
    result.setLen(n)
    result = result.strip

func cleanTopicName*(text: string): string =
  ## A search text as a topic name: single spaces, at most MaxNameLen characters (not cutting a UTF-8 sequence).
  cleanText(text, MaxNameLen)

func parseTerms*(text: string): seq[string] =
  ## The terms typed into the topic dialog: one per line or separated by commas, single spaces, at most MaxTermLen
  ## each; empty ones and repeats (any case) are dropped, the order is kept.
  var seen: seq[string]
  for line in text.split({'\n', '\r', ','}):
    let term = cleanText(line, MaxTermLen)
    if term.len == 0 or term.toLower in seen: continue
    seen.add term.toLower
    result.add term
