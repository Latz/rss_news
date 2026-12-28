## The rules of the feed list editor (no UI, so they are unit-tested): what may be saved, and what to tell the
## reader about a feed that could not be added. Shared by every program with a feed list in its settings.
import std/[strutils, uri, sequtils]

type
  FeedRow* = object
    url*, name*, category*: string   ## category is not shown, it is carried through unchanged
    enabled*: bool
    refreshMinutes*, weight*: int   ## per-feed options of programs that offer them (0 = default); carried through unchanged

  FeedTexts* = object
    ## Everything the editor says; the defaults are English, a program with translations fills in its own.
    noValidFeed*, noConnection*, notFound*, serverAnswers*, couldNotCheck*, errorPrefix*: string
    notAdded*, invalidOrDuplicate*, checking*, found*: string
    noFeeds*, add*, addHelp*: string
    minutesLabel*, weightLabel*: string   ## the per-feed options line (FeedEditor.showOptions)
    importOpml*, exportOpml*, imported*, nothingImported*, exported*, fileFailed*: string   ## OPML buttons and their results

proc defaultFeedTexts*(): FeedTexts =
  FeedTexts(noValidFeed: "No valid RSS/Atom feed at this address.",
            noConnection: "No connection – check the address or the network.",
            notFound: "Not found (404).", serverAnswers: "The server answers with {0}.",
            couldNotCheck: "The feed could not be checked.", errorPrefix: "Error: ",
            notAdded: "Feed not added",
            invalidOrDuplicate: "Not a valid http(s) address – or the feed is already in the list.",
            checking: "Checking feed …", found: "Feed found (“{0}”) – applies with OK.",
            noFeeds: "No feeds – at least one is needed.", add: "Add",
            minutesLabel: "Refresh every (min, 0 = default)", weightLabel: "Weight",
            importOpml: "Import OPML …", exportOpml: "Export OPML …",
            imported: "{0} feeds imported – apply with OK.", nothingImported: "No new feeds in this file.",
            exported: "{0} feeds exported.", fileFailed: "The file could not be read or written: ",
            addHelp: "Address of an RSS/Atom feed, checked when added. Changes to the list apply with OK.")

proc feedNameFromUrl*(url: string): string =
  ## A readable source name for a feed without one: the host without "www." / "feeds." / "rss.".
  result = parseUri(url).hostname.toLowerAscii()
  for prefix in ["www.", "feeds.", "rss."]:
    if result.startsWith(prefix): result = result[prefix.len .. ^1]
  if result.len == 0: result = url

proc stripUtmSource*(url: string): string =
  ## The URL without its `utm_source=...` query parameter (other parameters and the fragment stay).
  let hashAt = url.find('#')
  let fragment = if hashAt >= 0: url[hashAt .. ^1] else: ""
  let beforeFragment = if hashAt >= 0: url[0 ..< hashAt] else: url
  let queryAt = beforeFragment.find('?')
  if queryAt < 0: return url
  let kept = beforeFragment[queryAt + 1 .. ^1].split('&').filterIt(
    not (it.toLowerAscii().startsWith("utm_source=") or it.toLowerAscii() == "utm_source"))
  result = beforeFragment[0 ..< queryAt]
  if kept.anyIt(it.len > 0): result.add "?" & kept.join("&")
  result.add fragment

proc cleanFeedRows*(rows: seq[FeedRow]): seq[FeedRow] =
  ## The list to save from the editor's rows: trimmed, only http(s) URLs with a host, no duplicates (same URL ignoring
  ## case and a trailing slash), a missing name filled in from the host. `category` and `enabled` stay as they are.
  var seenKeys: seq[string]
  for row in rows:
    var cleanedRow = row
    cleanedRow.url = stripUtmSource(row.url.strip())
    cleanedRow.name = row.name.strip()
    let lowerUrl = cleanedRow.url.toLowerAscii()
    if not (lowerUrl.startsWith("http://") or lowerUrl.startsWith("https://")) or parseUri(cleanedRow.url).hostname.len == 0:
      continue
    let duplicateKey = lowerUrl.strip(chars = {'/'})
    if duplicateKey in seenKeys: continue
    seenKeys.add duplicateKey
    if cleanedRow.name.len == 0: cleanedRow.name = feedNameFromUrl(cleanedRow.url)
    result.add cleanedRow

proc feedCheckMessage*(status: string, texts = defaultFeedTexts()): string =
  ## The reader's message for the status `feedcore.checkFeed` reports when a feed is added ("" = fine).
  let statusText = status.strip()
  if statusText == "OK": result = ""
  elif statusText == "Not a valid feed": result = texts.noValidFeed
  elif statusText == "Connection failed": result = texts.noConnection
  elif statusText.len >= 3 and statusText[0 .. 2].allIt(it.isDigit):     # an HTTP status such as "404 Not Found"
    let httpStatusCode = statusText[0 .. 2]
    result = if httpStatusCode == "404": texts.notFound else: texts.serverAnswers.replace("{0}", httpStatusCode)
  elif statusText.len == 0: result = texts.couldNotCheck
  else: result = texts.errorPrefix & statusText
