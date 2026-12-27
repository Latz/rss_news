## :settings: the settings window, or one simple setting by its name.
##
## Input:  the arguments: none, a setting's name, a name and a value.
## Output: the window opened; or the setting in the shared state and settings.json, applied at once; a status message, without a
##         value the current one.
import std/[strutils, sequtils, tables]
from reader2/settings import NavCols, ReadPcts, BlindSearches
from ../prefs/prefs import FetchWorkers
import ../cmdline/cmdline
import ../state/state, ../model/model, ../fetching/fetching, ../prefs/language
import appearance, readviews
import gettext_i18n

useDomain "feedmatrix"

proc switchSetting(name, value: string): bool =
  ## :settings <name> on|off, without a value it shows it; false: `name` is no switch.
  ## Input:  name: the setting's name; value: on, off or "" (show it)
  ## Output: true: `name` is a switch; it is set and saved, or shown in statusMessage
  template switch(variable: bool, apply: untyped) =
    ## One on / off setting.
    ## Input:  variable: the setting's variable; apply: code to run after a change
    ## Output: variable set and saved, or shown in statusMessage
    let wanted = onOff(value)
    if wanted < 0: statusMessage = name & ": " & (if variable: "on" else: "off") & "  (:settings " & name & " on|off)"
    else:
      variable = wanted == 1
      apply
      savePrefs()
      statusMessage = name & " " & (if variable: "on" else: "off")
  case name
  of "errors": switch(showErrors, reloadCounts())
  of "wrap": switch(wrapHeadlines, (discard))
  of "bars": switch(feedBars, (discard))
  of "markabove": switch(markAboveRead, (discard))
  of "rank": switch(rankFeeds, (rankSnap.clear(); reloadCounts()))
  of "images":
    if onOff(value) < 0: statusMessage = "images: " & (if imagesAll: "on" else: "off") & "  (:settings images on|off)"
    else: setPicturesAll(onOff(value) == 1)
  of "mouse":
    if onOff(value) < 0: statusMessage = "mouse: " & (if mouseMode: "on" else: "off") & "  (:settings mouse on|off)"
    else: setMouseMode(onOff(value) == 1)
  else: return false
  true

proc numberSetting(name, value: string): bool =
  ## :settings <name> <number>, without a value it shows it; false: `name` is no number.
  ## Input:  name: the setting's name; value: the number or "" (show it)
  ## Output: true: `name` is a number; it is set and saved, or shown in statusMessage
  template number(variable: int, allowed: Slice[int], apply: untyped) =
    ## One number setting.
    ## Input:  variable: the setting's variable; allowed: its range; apply: code to run after a change
    ## Output: variable set and saved, or statusMessage with its value or range
    let wanted = try: parseInt(value) except ValueError: -1
    if value.len == 0: statusMessage = name & ": " & $variable & "  (:settings " & name & " " & $allowed.a & "-" & $allowed.b & ")"
    elif wanted notin allowed: statusMessage = tr("$1: a number $2-$3", [name, $allowed.a, $allowed.b])
    else:
      variable = wanted
      apply
      savePrefs()
      statusMessage = name & " " & $variable
  case name
  of "featured": number(featuredCount, FeaturedCounts, (rankSnap.clear(); reloadCounts()))
  of "navcols": number(navCols, NavCols, (discard))
  of "readpct": number(readPct, ReadPcts, (discard))
  of "workers": number(fetchWorkers, FetchWorkers, (discard))   # from the next refresh on
  else: return false
  true

proc settingsCmd*(args: seq[string]) =
  ## :settings opens the window; :settings <name> [value] sets one simple setting, without a value it shows it.
  ## Input:  args: name and value, both may be missing
  ## Output: the settings window opened, the setting changed, or statusMessage
  if args.len == 0:
    openSettings()
    return
  let name = args[0].toLowerAscii
  let value = args[1 .. ^1].join(" ")
  if switchSetting(name, value) or numberSetting(name, value): return
  case name
  of "blindsearch":
    let wanted = value.toLowerAscii
    if wanted in BlindSearches:
      blindSearch = wanted
      savePrefs()
      statusMessage = "blindsearch " & blindSearch
    else: statusMessage = "blindsearch: " & blindSearch & "  (:settings blindsearch " & BlindSearches.join("|") & ")"
  of "language":
    let choices = languageChoices()
    let at = choices.mapIt(it.toLowerAscii).find(value.toLowerAscii)
    if at >= 0:
      setLanguage(choices[at])
      savePrefs()
      statusMessage = "language " & languageName
    else: statusMessage = "language: " & languageName & "  (:language " & choices.join("|") & ")"
  of "font": fontCmd(args[1 .. ^1])
  of "theme": themeCmd(args[1 .. ^1])
  of "layout": layoutCmd(args[1 .. ^1])
  of "view": viewCmd(@["default"] & args[1 .. ^1])
  else: statusMessage = tr("unknown setting: $1", [args[0]]) & "  (" & SettingsKeys.join(" ") & ")"
