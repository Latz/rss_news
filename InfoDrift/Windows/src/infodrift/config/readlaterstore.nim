## Persistence for the "Read Later" list, as `getConfigDir()/infodrift/read_later.json`:
## a JSON array of {id, title, url, source, saved_at} objects, oldest first.

import std/[json, os, times, hashes, strutils]
import ../timefmt
import ./atomicwrite

type ReadLaterEntry* = object
  id*: string        # stable identity: hex hash of the URL
  title*, url*, source*: string
  savedAt*: string   # ISO-8601 UTC, e.g. 2026-10-22T14:03:07Z

proc readLaterFile*(): string =
  ## Location of the persisted read-later list.
  getConfigDir() / "infodrift" / "read_later.json"

proc entryId*(url: string): string =
  ## Id of an entry: the URL's hash, so saving the same article twice is one entry.
  toHex(cast[uint64](hash(url)), 16).toLowerAscii()

proc loadReadLater*(path: string = readLaterFile()): seq[ReadLaterEntry] =
  ## Never raises: a missing or malformed file reads as an empty list.
  if not fileExists(path): return
  try:
    let node = parseJson(readFile(path))
    if node.kind != JArray: return
    for item in node:
      if item.kind != JObject: continue
      proc str(key: string): string =
        if item.hasKey(key) and item[key].kind == JString: item[key].str else: ""
      var entry = ReadLaterEntry(id: str("id"), title: str("title"), url: str("url"),
                                 source: str("source"), savedAt: str("saved_at"))
      if entry.id.len == 0: entry.id = entryId(entry.url)   # file written without ids
      result.add(entry)
  except CatchableError:
    result = @[]

proc saveReadLater*(entries: seq[ReadLaterEntry], path: string = readLaterFile()): bool =
  ## Writes the whole list atomically. False if the file couldn't be written.
  try:
    var node = newJArray()
    for entry in entries:
      node.add(%*{"id": entry.id, "title": entry.title, "url": entry.url,
                  "source": entry.source, "saved_at": entry.savedAt})
    createDir(path.parentDir)
    writeFileAtomic(path, node.pretty)
    result = true
  except CatchableError:
    result = false

proc addReadLater*(title, url, source: string, path: string = readLaterFile()): bool =
  ## Appends the entry unless its URL is already saved (that counts as success).
  ## Returns false only if the list couldn't be written. A file that can't be
  ## parsed is moved aside to `<path>.bak` instead of being silently overwritten.
  if url.len == 0: return false
  try:
    var entries: seq[ReadLaterEntry]
    if fileExists(path):
      try:
        if parseJson(readFile(path)).kind != JArray: raise newException(ValueError, "not an array")
        entries = loadReadLater(path)
      except CatchableError:
        moveFile(path, path & ".bak")
    let id = entryId(url)
    for entry in entries:
      if entry.id == id: return true
    entries.add(ReadLaterEntry(id: id, title: title, url: url, source: source,
                               savedAt: formatUtcIso(getTime())))
    result = saveReadLater(entries, path)
  except CatchableError:
    result = false

proc removeReadLater*(id: string, path: string = readLaterFile()): bool =
  ## Drops the entry with this id. False if the list couldn't be written.
  var entries = loadReadLater(path)
  var kept: seq[ReadLaterEntry]
  for entry in entries:
    if entry.id != id: kept.add(entry)
  if kept.len == entries.len: return true   # nothing to do
  saveReadLater(kept, path)

proc clearReadLater*(path: string = readLaterFile()): bool =
  ## Empties the list.
  saveReadLater(@[], path)

proc exportMarkdown*(entries: seq[ReadLaterEntry]): string =
  ## A Markdown bullet list, newest first: `- [title](url) — source (saved date)`.
  result = "# Read Later\n\n"
  for idx in countdown(entries.high, 0):
    let entry = entries[idx]
    let title = entry.title.multiReplace(("[", "\\["), ("]", "\\]"))
    result.add("- [" & title & "](" & entry.url & ")")
    if entry.source.len > 0: result.add(" — " & entry.source)
    if entry.savedAt.len >= 10: result.add(" (" & entry.savedAt[0 ..< 10] & ")")
    result.add("\n")

proc relativeAge*(savedAt: string, now: Time = getTime()): string =
  ## "just now", "5m ago", "2h ago", "3d ago"; "" if the timestamp is unreadable.
  try:
    var saved: Time
    if not parseDate(savedAt, saved): return ""
    let secs = (now - saved).inSeconds
    if secs < 60: "just now"
    elif secs < 3600: $(secs div 60) & "m ago"
    elif secs < 86400: $(secs div 3600) & "h ago"
    else: $(secs div 86400) & "d ago"
  except CatchableError:
    ""
