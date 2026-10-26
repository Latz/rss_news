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

proc remember*(store: var SeenStore, item: HeadlineItem) =
  ## Call after a headline was shown (its count and timestamp already updated).
  if item.id.len > 0 and item.impressionCount > 0: store[item.id] = Seen(count: item.impressionCount, last: item.lastShownTimestamp)

proc recall*(store: SeenStore, item: var HeadlineItem) =
  ## Puts the remembered count and timestamp on a freshly fetched item.
  let seen = store.getOrDefault(item.id)
  if seen.count > 0:
    item.impressionCount = seen.count
    item.lastShownTimestamp = seen.last

proc expired(seen: Seen, now: int64): bool = now - seen.last > KeepDays * 86_400

proc parseSeen*(text: string, now: int64): SeenStore =
  for line in text.splitLines:
    let parts = line.split('\t', maxsplit = 2)
    if parts.len < 3 or parts[2].len == 0: continue
    try:
      let seen = Seen(count: parseInt(parts[1]), last: parseBiggestInt(parts[0]))
      if seen.count > 0 and not seen.expired(now): result[parts[2]] = seen
    except ValueError: discard

proc serializeSeen*(store: SeenStore, now: int64): string =
  for id, seen in store:
    if not seen.expired(now) and '\n' notin id and '\r' notin id:
      result.add $seen.last & "\t" & $seen.count & "\t" & id & "\n"

proc loadSeen*(now: int64): SeenStore =
  try: parseSeen(readFile(appDir() / "glancenews.seen"), now)
  except IOError: initTable[string, Seen]()

proc saveSeen*(store: SeenStore, now: int64) =
  try: writeFile(appDir() / "glancenews.seen", serializeSeen(store, now))
  except IOError: discard
