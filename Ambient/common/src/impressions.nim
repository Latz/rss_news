## Which headlines were shown, how often and when (glancenews.seen next to feeds.txt), so that a restart does not
## begin the rotation again with the stories that were just on screen. One "lastShown<TAB>count<TAB>id" line per
## story; a story not shown for KeepDays drops out when the file is written.
import std/[os, strutils, tables]
import types, config

const KeepDays* = 3

type
  Seen* = object
    count*: int
    last*: int64        ## unix time it was last shown
  SeenStore* = Table[string, Seen]

proc remember*(s: var SeenStore, it: HeadlineItem) =
  ## Call after a headline was shown (its count and timestamp already updated).
  if it.id.len > 0 and it.impressionCount > 0: s[it.id] = Seen(count: it.impressionCount, last: it.lastShownTimestamp)

proc recall*(s: SeenStore, it: var HeadlineItem) =
  ## Puts the remembered count and timestamp on a freshly fetched item.
  let seen = s.getOrDefault(it.id)
  if seen.count > 0:
    it.impressionCount = seen.count
    it.lastShownTimestamp = seen.last

proc expired(seen: Seen, now: int64): bool = now - seen.last > KeepDays * 86_400

proc parseSeen*(text: string, now: int64): SeenStore =
  for line in text.splitLines:
    let p = line.split('\t', maxsplit = 2)
    if p.len < 3 or p[2].len == 0: continue
    try:
      let seen = Seen(count: parseInt(p[1]), last: parseBiggestInt(p[0]))
      if seen.count > 0 and not seen.expired(now): result[p[2]] = seen
    except ValueError: discard

proc serializeSeen*(s: SeenStore, now: int64): string =
  for id, seen in s:
    if not seen.expired(now) and '\n' notin id and '\r' notin id:
      result.add $seen.last & "\t" & $seen.count & "\t" & id & "\n"

proc loadSeen*(now: int64): SeenStore =
  try: parseSeen(readFile(appDir() / "glancenews.seen"), now)
  except IOError: initTable[string, Seen]()

proc saveSeen*(s: SeenStore, now: int64) =
  try: writeFile(appDir() / "glancenews.seen", serializeSeen(s, now))
  except IOError: discard
