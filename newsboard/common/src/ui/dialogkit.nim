## The pure parts of the settings dialogs' state handling (provider choice, merging the edited values into a
## draft) -- no UI, so they are unit-tested (tests/test_infra.nim).

import std/[strutils, tables]
import feedcore/feedrules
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
    requestAccess*: proc (url: string, insecure: bool): tuple[requestId, code, error: string]
      ## asks the external daemon for a token; the user allows it on the server (blocks; see feedpair.nim)
    checkAccess*: proc (url: string, insecure: bool, requestId: string): tuple[state, token, error: string]
      ## "pending" | "approved" (token) | "denied" | "expired" | "error" (blocks)
    onSave*: proc (choice: DaemonChoice)              ## applied with OK

  SettingsServices* = object
    ## Everything the settings window needs from the program: the values to edit and the actions behind its buttons.
    ## The same for every platform's window (ImGui on Windows, GTK on Linux).
    ai*: AiSettings
    categories*: seq[string]
    feeds*: seq[FeedDef]
    feedIntervals*: Table[string, int]               ## feed address -> seconds between the daemon's checks (daemon mode, may be empty)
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
    getNetwork*: proc (): Network                     ## optional (nil on Linux)
    onNetwork*: proc (network: Network)
    daemon*: DaemonHooks

proc providers*(): array[3, string] =
  [tr("No AI"), "OpenAI", tr("OpenAI-compatible (own URL)")]

# -- pure state handling (unit-tested) ------------------------------------------------

proc providerIndexFor*(enabled: bool, baseUrl: string): int =
  ## 0 = no AI (rating off), 1 = OpenAI (the official endpoint or nothing set), 2 = another OpenAI-compatible endpoint.
  let normalized = baseUrl.strip().strip(chars = {'/'}).toLowerAscii()
  if not enabled: 0
  elif normalized.len == 0 or normalized.startsWith("https://api.openai.com"): 1
  else: 2

type MainValues* = object
  ## What the main settings window edits; everything else comes from the draft unchanged.
  enabled*, useClicks*: bool
  apiKey*, model*, interests*: string
  baseUrl*: string     ## "" = keep the draft's endpoint
  minScore*: int
  preferredCategories*, avoidedCategories*, excludedTerms*: seq[string]

proc mergeDraft*(draft: AiSettings, main: MainValues): AiSettings =
  ## The settings to save: the draft (initial values plus what the advanced window applied) with the
  ## main window's fields on top. Fields no dialog shows (batch size, timeouts, embeddings, ...) stay.
  result = draft
  result.enabled = main.enabled
  result.useClicks = main.useClicks
  result.apiKey = main.apiKey
  if main.baseUrl.strip().len > 0: result.baseUrl = main.baseUrl.strip()
  result.model = main.model
  result.interests = main.interests
  result.minScore = clamp(main.minScore, 0, 10)
  result.preferredCategories = main.preferredCategories
  result.avoidedCategories = main.avoidedCategories
  result.excludedTerms = main.excludedTerms

# The feed list rules live in glassui/feedrules (one source for every program); these keep the FeedDef/tr() view.
proc feedNameFromUrl*(url: string): string = feedrules.feedNameFromUrl(url)

proc cleanFeeds*(rows: seq[FeedDef]): seq[FeedDef] =
  ## The feed list to save from the editor's rows: trimmed, only http(s) URLs, no duplicates (same URL
  ## ignoring case and a trailing slash), a missing name filled in from the host. `category` and `enabled`
  ## stay as they are.
  var input: seq[FeedRow]
  for feed in rows: input.add FeedRow(url: feed.url, name: feed.name, category: feed.category, enabled: feed.enabled,
                                    refreshMinutes: feed.refreshMinutes, weight: feed.weight)
  for row in cleanFeedRows(input):
    result.add FeedDef(url: row.url, name: row.name, category: row.category, enabled: row.enabled,
                       refreshMinutes: row.refreshMinutes, weight: row.weight)

proc feedCheckMessage*(status: string): string =
  ## The reader's message for the status `fetcher.checkFeed` reports when a feed is added ("" = fine).
  var texts = defaultFeedTexts()
  texts.noValidFeed = tr("No valid RSS/Atom feed at this address.")
  texts.noConnection = tr("No connection – check the address or the network.")
  texts.notFound = tr("Not found (404).")
  texts.serverAnswers = tr("The server answers with {0}.")
  texts.couldNotCheck = tr("The feed could not be checked.")
  texts.errorPrefix = tr("Error: ")
  feedCheckMessage(status, texts)
