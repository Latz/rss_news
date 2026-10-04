## The pure parts of the settings dialogs' state handling (provider choice, merging the edited values into a
## draft) -- no UI, so they are unit-tested (tests/test_infra.nim).

import std/strutils
import ../config

const
  DefaultBaseUrl* = "https://api.openai.com/v1"
  Providers* = ["OpenAI", "OpenAI-kompatibel (eigene URL)"]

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
  preferredCategories*: seq[string]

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
