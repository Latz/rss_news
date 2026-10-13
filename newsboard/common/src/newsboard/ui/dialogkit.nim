## The pure parts of the settings dialogs' state handling (provider choice, merging the edited values into a
## draft) -- no UI, so they are unit-tested (tests/test_infra.nim).

import std/[strutils, uri, sequtils]
import ../config, ../i18n, ../model

const
  DefaultBaseUrl* = "https://api.openai.com/v1"

type
  DaemonChoice* = object
    ## The "FeedDaemon" tab's result: none (own fetching only), the local daemon, or an external one over HTTP.
    useLocal*, useRemote*, insecure*: bool
    url*, token*: string

  DaemonHooks* = object
    initial*: DaemonChoice
    localFound*: proc (): bool                        ## pings the local daemon (blocks briefly)
    testRemote*: proc (url, token: string, insecure: bool): string    ## "" = connection ok, else the reason (blocks)
    onSave*: proc (choice: DaemonChoice)              ## applied with OK

  SettingsServices* = object
    ## Everything the settings window needs from the program: the values to edit and the actions behind its buttons.
    ## The same for every platform's window (ImGui on Windows, GTK on Linux).
    ai*: AiSettings
    categories*: seq[string]
    feeds*: seq[FeedDef]
    onSave*: proc (ai: AiSettings)                    ## OK: the edited AI settings
    onRerate*: proc (ai: AiSettings): int             ## re-rate the newest stories; returns how many
    onClearClicks*: proc (): int                      ## returns how many clicks were forgotten
    getTopics*: proc (): TopicHints
    onResetTopics*: proc ()
    onSaveFeeds*: proc (feeds: seq[FeedDef])          ## the feed list edited in the window (OK)
    getDebug*: proc (): string                        ## the report of the "Debug" button
    getOpacity*: proc (): int
    onOpacity*: proc (percent: int, save: bool)       ## live preview while dragging; save = OK
    getTheme*: proc (): int                           ## ord(ThemeMode)
    onTheme*: proc (mode: int, save: bool)
    getLanguage*: proc (): string                     ## "auto" or a language code
    onLanguage*: proc (code: string, save: bool)
    getTuning*: proc (): Tuning
    onTuning*: proc (tuning: Tuning)
    daemon*: DaemonHooks

proc providers*(): array[2, string] =
  ["OpenAI", tr("OpenAI-compatible (own URL)")]

# -- pure state handling (unit-tested) ------------------------------------------------

proc providerIndexFor*(baseUrl: string): int =
  ## 0 = OpenAI (the official endpoint or nothing set), 1 = another OpenAI-compatible endpoint.
  let normalized = baseUrl.strip().strip(chars = {'/'}).toLowerAscii()
  if normalized.len == 0 or normalized.startsWith("https://api.openai.com"): 0 else: 1

type MainValues* = object
  ## What the main settings window edits; everything else comes from the draft unchanged.
  enabled*, useClicks*: bool
  apiKey*, model*, interests*: string
  minScore*: int
  preferredCategories*, avoidedCategories*, excludedTerms*: seq[string]

proc mergeDraft*(draft: AiSettings, main: MainValues): AiSettings =
  ## The settings to save: the draft (initial values plus what the advanced window applied) with the
  ## main window's fields on top. Fields no dialog shows (batch size, timeouts, embeddings, ...) stay.
  result = draft
  result.enabled = main.enabled
  result.useClicks = main.useClicks
  result.apiKey = main.apiKey
  result.model = main.model
  result.interests = main.interests
  result.minScore = clamp(main.minScore, 0, 10)
  result.preferredCategories = main.preferredCategories
  result.avoidedCategories = main.avoidedCategories
  result.excludedTerms = main.excludedTerms

proc feedNameFromUrl*(url: string): string =
  ## A readable source name for a feed without one: the host without "www." / "feeds.".
  result = parseUri(url).hostname.toLowerAscii()
  for prefix in ["www.", "feeds.", "rss."]:
    if result.startsWith(prefix): result = result[prefix.len .. ^1]
  if result.len == 0: result = url

proc cleanFeeds*(rows: seq[FeedDef]): seq[FeedDef] =
  ## The feed list to save from the editor's rows: trimmed, only http(s) URLs, no duplicates (same URL
  ## ignoring case and a trailing slash), a missing name filled in from the host. `category` and `enabled`
  ## stay as they are.
  var seenUrls: seq[string]
  for row in rows:
    var feed = row
    feed.url = row.url.strip()
    feed.name = row.name.strip()
    let lowerUrl = feed.url.toLowerAscii()
    if not (lowerUrl.startsWith("http://") or lowerUrl.startsWith("https://")) or parseUri(feed.url).hostname.len == 0:
      continue
    let key = lowerUrl.strip(chars = {'/'})
    if key in seenUrls: continue
    seenUrls.add(key)
    if feed.name.len == 0: feed.name = feedNameFromUrl(feed.url)
    result.add(feed)

proc feedCheckMessage*(status: string): string =
  ## The reader's message for the status `fetcher.checkFeed` reports when a feed is added ("" = fine).
  let text = status.strip()
  if text == "OK": return ""
  if text == "Not a valid feed": return tr("No valid RSS/Atom feed at this address.")
  if text == "Connection failed": return tr("No connection – check the address or the network.")
  if text.len >= 3 and text[0 .. 2].allIt(it.isDigit):   # an HTTP status such as "404 Not Found"
    let code = text[0 .. 2]
    return if code == "404": tr("Not found (404).")
           else: trf("The server answers with {0}.", code)
  if text.len == 0: tr("The feed could not be checked.")
  else: tr("Error: ") & text
