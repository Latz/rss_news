## Exclude/highlight keyword matching: turning an edit box's raw text into a
## keyword list, and applying global + per-feed keyword lists to a fetch
## result (hiding excluded headlines, flagging highlighted ones).

import std/[strutils, sequtils, unicode]
import ./feedconfig
import ../model

proc parseKeywords*(text: string): seq[string] =
  ## Turns an edit box's raw text (comma- and/or newline-separated) into a
  ## clean keyword list: trimmed, empties dropped.
  for line in text.split('\n'):
    for piece in line.split(','):
      let keyword = piece.strip()
      if keyword.len > 0: result.add(keyword)

proc joinKeywords*(k: seq[string]): string =
  ## Inverse of parseKeywords, for showing a list in an edit box.
  k.join(", ")

proc isWordRune(rune: Rune): bool =
  rune.isAlpha() or (rune.int < 128 and char(rune.int).isDigit())

proc matchesKeyword*(title: string, patterns: seq[string], wholeWord = false): bool =
  ## True if any pattern occurs in `title` (case-insensitive, Unicode-aware so
  ## "Ä" matches "ä"). With `wholeWord` the match must not touch a letter/digit
  ## on either side.
  let lower = title.toLower()
  for pattern in patterns:
    let needle = pattern.toLower()
    if needle.len == 0: continue   # an empty pattern would match everything
    if not wholeWord:
      if lower.contains(needle): return true
    else:
      # whole-word: scan every occurrence, since the first may be inside a longer word
      var searchFrom = 0
      while true:
        let idx = lower.find(needle, searchFrom)
        if idx < 0: break
        let beforeOk = idx == 0 or not isWordRune(lower.lastRune(idx - 1)[0])
        let afterIdx = idx + needle.len
        let afterOk = afterIdx >= lower.len or not isWordRune(lower.runeAt(afterIdx))
        if beforeOk and afterOk: return true
        searchFrom = idx + 1   # try the next occurrence

proc filterExcluded*(feeds: seq[FeedConfig], globalFilters: seq[string],
                      results: seq[FeedResult], wholeWord = false): seq[FeedResult] =
  ## Drops items whose title matches a global or (that feed's) specific
  ## exclusion keyword, case-insensitive substring (or whole-word) match.
  result = results   # work on a copy; the input stays untouched
  for feedResult in result.mitems:
    let patterns = globalFilters & excludeTitlesFor(feeds, feedResult.url)
    if patterns.len == 0: continue
    feedResult.items = feedResult.items.filterIt(not matchesKeyword(it.title, patterns, wholeWord))

proc markHighlights*(feeds: seq[FeedConfig], globalKeywords: seq[string],
                      results: seq[FeedResult], wholeWord = false): seq[FeedResult] =
  ## Sets isHighlighted on items whose title matches a global or (that feed's)
  ## specific highlight keyword in its title or summary, case-insensitive substring (or whole-word) match.
  result = results
  for feedResult in result.mitems:
    let patterns = globalKeywords & highlightTitlesFor(feeds, feedResult.url)
    if patterns.len == 0: continue
    for headline in feedResult.items.mitems:
      headline.isHighlighted = matchesKeyword(headline.title, patterns, wholeWord) or
                               matchesKeyword(headline.summary, patterns, wholeWord)
