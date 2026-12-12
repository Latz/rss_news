## Rules for the feed list of the settings window (ported from newsboard's dialogkit.nim): what may be saved, and what to tell
## the reader about a feed that could not be added.
import std/[strutils, uri, sequtils]
from feedcore/feedrules import stripUtmSource
import ./config

proc feedNameFromUrl*(url: string): string =
  ## A readable source name for a feed without one: the host without "www." / "feeds." / "rss.".
  result = parseUri(url).hostname.toLowerAscii()
  for prefix in ["www.", "feeds.", "rss."]:
    if result.startsWith(prefix): result = result[prefix.len .. ^1]
  if result.len == 0: result = url

proc cleanFeeds*(rows: seq[FeedCfg]): seq[FeedCfg] =
  ## The list to save from the editor's rows: trimmed, only http(s) URLs with a host, no duplicates (same URL ignoring
  ## case and a trailing slash), a missing name filled in from the host. `enabled` stays as it is.
  var seen: seq[string]
  for row in rows:
    var feed = row
    feed.url = stripUtmSource(row.url.strip())
    feed.name = row.name.strip()
    let lower = feed.url.toLowerAscii()
    if not (lower.startsWith("http://") or lower.startsWith("https://")) or parseUri(feed.url).hostname.len == 0:
      continue
    let key = lower.strip(chars = {'/'})
    if key in seen: continue
    seen.add key
    if feed.name.len == 0: feed.name = feedNameFromUrl(feed.url)
    result.add feed

proc feedCheckMessage*(status: string): string =
  ## The reader's message for the status `feedcore.checkFeed` reports when a feed is added ("" = fine).
  let text = status.strip()
  if text == "OK": return ""
  if text == "Not a valid feed": return "No valid RSS/Atom feed at this address."
  if text == "Connection failed": return "No connection: check the address or the network."
  if text.len >= 3 and text[0 .. 2].allIt(it.isDigit):     # an HTTP status such as "404 Not Found"
    let code = text[0 .. 2]
    return if code == "404": "Not found (404)." else: "The server answers with " & code & "."
  if text.len == 0: "The feed could not be checked."
  else: "Error: " & text
