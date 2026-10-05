## Local junk detection for fetched items, before anything is shown or sent to the AI.
##
## Deliberately conservative. Measured on the real feeds: 13 % of the articles have
## a description under 100 characters, but those are legitimate headline-only items
## (one feed ships empty descriptions for 11 of 18 items), and naive keyword search
## hits ordinary headlines ("ChatGPT-Werbung", "... T4 Plus im Test"). So:
##  - advertising markers only count at the START of the title/teaser or as a whole
##    bracketed tag ("Anzeige: ...", "[Werbung] ...", "... (Anzeige)");
##  - paywall boilerplate sentences are cut out of the teaser, the article stays;
##  - a podcast episode is recognised by its title ("Podcast: ...", "Folge 12: ...")
##    and only when it comes without a real description;
##  - a hard minimum teaser length exists but is OFF by default (settings.minTeaserChars).

import std/strutils
import ./model

const
  AdMarkers = ["anzeige", "sponsored content", "sponsored", "advertorial", "werbung", "promoted",
               "gesponsert", "partnerinhalt", "partner-content", "bezahlte partnerschaft", "paid post"]
  PaywallPhrases = ["lesen sie weiter", "weiterlesen mit", "zum weiterlesen", "mit abo", "jetzt abonnieren",
                    "für abonnenten", "fuer abonnenten", "nur für abonnenten", "kostenpflichtig",
                    "subscribe to read", "subscribers only", "subscribe to continue", "paywall"]
  PodcastMinTeaserChars* = 100   # a podcast episode with a shorter description has no real content

proc isWordChar(ch: char): bool = ch.isAlphaNumeric or ch.ord > 127

proc startsWithMarker(text: string): bool =
  ## "Anzeige: ...", "[Werbung] ...", "Sponsored | ..." -- but not "Anzeigenmarkt" (more letters
  ## follow) and not "Werbung der Zukunft" (no separator after the marker).
  let normalized = text.toLowerAscii().strip(trailing = false, chars = Whitespace + {'[', '(', '*', '#', '|', '-', ':'})
  for marker in AdMarkers:
    if not normalized.startsWith(marker): continue
    let rest = normalized[marker.len .. ^1].strip(trailing = false, chars = {' '})
    if rest.len == 0 or rest[0] in {':', ']', ')', '|', '-', '*'}: return true
  false

proc hasBracketedMarker(text: string): bool =
  let lowered = text.toLowerAscii()
  for marker in AdMarkers:
    if ("[" & marker & "]") in lowered or ("(" & marker & ")") in lowered: return true
  false

proc isAdvertising*(title, summary: string): bool =
  startsWithMarker(title) or startsWithMarker(summary) or hasBracketedMarker(title)

proc isPodcastTitle*(title: string): bool =
  ## "Podcast: ...", "Podcast - ...", "Folge 12: ...", "Episode 7 ..." at the START of the title only.
  let normalized = title.toLowerAscii().strip(chars = Whitespace + {'[', '(', '#'})
  if normalized.startsWith("podcast"):
    let rest = normalized[7 .. ^1]
    return rest.len == 0 or not isWordChar(rest[0])
  for word in ["folge ", "episode "]:
    if normalized.startsWith(word) and normalized.len > word.len and normalized[word.len].isDigit: return true
  false

proc stripPlaceholder*(text: string): string =
  ## Some feeds ship a literal "None" / "null" as the description (a script printed an empty value). That is
  ## no teaser: it becomes "".
  if text.strip().toLowerAscii() in ["none", "null", "nil", "undefined", "n/a", "(null)", "[object object]"]: "" else: text

proc stripPaywallBoilerplate*(summary: string): string =
  ## Removes sentences that are paywall/subscription calls ("Lesen Sie weiter mit Abo.") from a
  ## teaser. A teaser that was nothing but boilerplate becomes "".
  var kept: seq[string]
  for sentence in summary.split(". "):
    let lowered = sentence.toLowerAscii()
    var isPaywallCall = false
    for phrase in PaywallPhrases:
      if phrase in lowered: isPaywallCall = true; break
    if not isPaywallCall: kept.add(sentence)
  result = kept.join(". ").strip()
  if result.len > 0 and result.len < summary.strip().len and result[^1] notin {'.', '!', '?'}: result.add('.')

type JunkVerdict* = enum
  jkKeep, jkAdvertising, jkPodcastNoContent

proc judge*(h: Headline): JunkVerdict =
  if isAdvertising(h.title, h.summary): jkAdvertising
  elif isPodcastTitle(h.title) and h.summary.strip().len < PodcastMinTeaserChars: jkPodcastNoContent
  else: jkKeep
