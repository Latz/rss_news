## Exclude/highlight keyword matching: turning an edit box's raw text into a
## keyword list, and applying global + per-feed keyword lists to a fetch
## result (hiding excluded headlines, flagging highlighted ones).

import std/[strutils, sequtils]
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
  k.join(", ")

proc matchesKeyword*(title: string, patterns: seq[string], wholeWord = false): bool =
  let lower = title.toLowerAscii()
  for pattern in patterns:
    let needle = pattern.toLowerAscii()
    if needle.len == 0: continue
    if not wholeWord:
      if lower.contains(needle): return true
    else:
      var searchFrom = 0
      while true:
        let idx = lower.find(needle, searchFrom)
        if idx < 0: break
        let beforeOk = idx == 0 or not lower[idx - 1].isAlphaNumeric()
        let afterIdx = idx + needle.len
        let afterOk = afterIdx >= lower.len or not lower[afterIdx].isAlphaNumeric()
        if beforeOk and afterOk: return true
        searchFrom = idx + 1

proc filterExcluded*(feeds: seq[FeedConfig], globalFilters: seq[string],
                      results: seq[FeedResult], wholeWord = false): seq[FeedResult] =
  ## Drops items whose title matches a global or (that feed's) specific
  ## exclusion keyword, case-insensitive substring (or whole-word) match.
  result = results
  for feedResult in result.mitems:
    let patterns = globalFilters & excludeTitlesFor(feeds, feedResult.url)
    if patterns.len == 0: continue
    feedResult.items = feedResult.items.filterIt(not matchesKeyword(it.title, patterns, wholeWord))

proc markHighlights*(feeds: seq[FeedConfig], globalKeywords: seq[string],
                      results: seq[FeedResult], wholeWord = false): seq[FeedResult] =
  ## Sets isHighlighted on items whose title matches a global or (that feed's)
  ## specific highlight keyword, case-insensitive substring (or whole-word) match.
  result = results
  for feedResult in result.mitems:
    let patterns = globalKeywords & highlightTitlesFor(feeds, feedResult.url)
    if patterns.len == 0: continue
    for headline in feedResult.items.mitems:
      headline.isHighlighted = matchesKeyword(headline.title, patterns, wholeWord)
