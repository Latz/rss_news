## Vim-style key prefixes (counts, `gg`) and `:` command lines, without any GUI, so they can be tested.
import std/strutils
from reader2/settings import Densities, Themes, BlindSearches, ReadViews
from theme import AutoTheme
import gettext_i18n
import language

useDomain "feedmatrix"
from std/unicode import Rune, runeLen, toRunes, toLower, `$`, `==`

type
  Pending* = object      ## what was typed before the key that acts
    count*: int          ## numeric prefix, 0 = none
    gTyped*: bool             ## a first `g` is waiting for the second
  Action* = object
    key*: char           ## '\0' = nothing to do yet; 'g' = `gg`
    count*: int          ## the typed count, 0 = none

proc press*(pending: var Pending, typed: char): Action =
  ## Feeds one typed character; returns the key to act on once it is complete.
  if typed in {'1' .. '9'} or (typed == '0' and pending.count > 0):
    pending.count = min(pending.count * 10 + (ord(typed) - ord('0')), 1_000_000)
    return
  let typedCount = pending.count
  pending.count = 0
  if typed == 'g':
    if pending.gTyped:
      pending.gTyped = false
      return Action(key: 'g', count: typedCount)
    pending.gTyped = true
    pending.count = typedCount          # `5gg` keeps its count over the first g
    return
  pending.gTyped = false
  Action(key: typed, count: typedCount)

const
  HistoryMax* = 50     ## entered `:` lines / searches kept
  JumpMax* = 50        ## sources kept for Ctrl-o / Ctrl-i

type
  Jumps* = object      ## the sources worked in, oldest first; `at`: the one Ctrl-o / Ctrl-i stands on
    list*: seq[string]
    at*: int

proc historyAdd*(history: var seq[string], line: string) =
  ## The newest last, each once.
  if line.strip().len == 0: return
  let old = history.find(line)
  if old >= 0: history.delete(old)
  history.add line
  if history.len > HistoryMax: history.delete(0)

proc historyStep*(history: openArray[string], draft: string, at, dir: int): int =
  ## The next entry from `at` (history.len = the draft) that starts with what was typed: dir -1 older, 1 newer.
  result = at + dir
  while result >= 0 and result < history.len:
    if history[result].startsWith(draft): return
    result += dir
  result = if dir < 0: at else: history.len

proc note*(jumps: var Jumps, source: string) =
  ## A source was worked in: it becomes the newest, what lay ahead (after Ctrl-o) is dropped.
  if source.len == 0 or (jumps.list.len > 0 and jumps.list[jumps.at] == source): return
  if jumps.list.len > 0: jumps.list.setLen(jumps.at + 1)
  jumps.list.add source
  if jumps.list.len > JumpMax: jumps.list.delete(0)
  jumps.at = jumps.list.high

proc parseCommand*(line: string): tuple[name: string, args: seq[string]] =
  ## ":add url Folder" -> ("add", @["url", "Folder"]); the leading ':' is optional.
  var words = line.strip(chars = Whitespace + {':'}).splitWhitespace()
  if words.len == 0: return
  result.name = words[0].toLowerAscii()
  result.args = words[1 .. ^1]

const Commands = ["about", "add", "del", "export", "folder", "font", "go", "help", "images", "import", "language", "layout", "log", "mouse", "mute", "mv", "quit", "read", "refresh",
                  "ren", "settings", "site", "stale", "stats", "theme", "unmute", "view"]   # runCmd's, without the short q / r and the developer's reload

const Categories* = ["ALL", "STARRED", "READ LATER", "FEATURED", "ERRORS"]   # :go names of the rows above the tree, their sign left out; in NavKind's order

proc categoryNames*(): array[Categories.len, string] =
  ## Categories as SOURCES shows them, in the program's language.
  [tr("ALL"), tr("STARRED"), tr("READ LATER"), tr("FEATURED"), tr("ERRORS")]

const
  SettingsKeys* = ["bars", "blindsearch", "errors", "featured", "font", "images", "language", "layout", "markabove", "mouse",
                   "navcols", "rank", "readpct", "theme", "view", "workers", "wrap"]   # :settings <name>
  SwitchValues = ["on", "off", "1", "0"]      # of the switches
  SwitchKeys = ["bars", "errors", "images", "markabove", "mouse", "rank", "wrap"]

proc settingValues(name: string): seq[string] =
  ## What Tab offers after :settings <name>; none for numbers and fonts.
  if name in SwitchKeys: return @SwitchValues
  case name
  of "blindsearch": @BlindSearches
  of "language": languageChoices()
  of "layout": @Densities
  of "theme": @Themes & AutoTheme
  of "view": @ReadViews
  else: @[]

type Completion = tuple[at: int, names: seq[string]]   # where the name being typed starts (-1: nothing to complete), what it may be

proc skipSpaces(line: string, start: int): int =
  result = start
  while result < line.len and line[result] == ' ': inc result

proc folderStart(command, part: string, titles: openArray[string]): int =
  ## Where in `part`, the arguments of `command`, the folder begins: after :add's address or :mv's feed title; -1 = not reached.
  result = -1
  if command == "add":
    let urlEnd = part.find(' ')
    if urlEnd >= 0: result = urlEnd + 1
  elif command == "mv":   # the longest feed title the line starts with, then a space
    for title in titles:
      if title.len >= result and part.len > title.len and part[title.len] == ' ' and cmpIgnoreCase(part[0 ..< title.len], title) == 0:
        result = title.len + 1

proc settingsCompletion(part: string): Completion =
  ## The setting's name from 3 letters on; after a whole name its values.
  let wordEnd = part.find(' ')
  if wordEnd >= 0: (part.skipSpaces(wordEnd + 1), settingValues(part[0 ..< wordEnd].toLowerAscii))
  elif part.runeLen >= 3: (0, @SettingsKeys)
  else: (-1, @[])

proc argumentCompletion(command, part: string, titles, folders: openArray[string]): Completion =
  ## `at` counts from the start of `part`, the arguments of `command`.
  let longEnough = part.runeLen >= 3
  let oneWord = ' ' notin part
  case command
  of "mv", "ren", "del", "stats", "site":
    if longEnough: return (0, @titles)
  of "go":   # feeds, folders and the categories
    if longEnough: return (0, @titles & @folders & @(categoryNames()) & @Categories)   # `matches` drops the doubles
  of "layout":
    if oneWord: return (0, @Densities)
  of "language":
    if oneWord: return (0, languageChoices())
  of "settings": return settingsCompletion(part)
  else: discard
  (-1, @[])

proc completing(line: string, titles, folders: openArray[string]): Completion =
  ## Where in `line` the name being typed starts, and the names it is one of; at = -1: nothing to complete.
  ## ":ren Alp" / ":del Alp" / ":stats Alp" -> feed titles, from 3 letters on; ":add url Te" -> folders, from 1 letter on;
  ## ":mv Alp" -> feed titles as :ren; ":mv Alpha News Te" (a whole title, then a space) -> folders as :add.
  result.at = -1
  let skipped = line.len - line.strip(trailing = false, chars = Whitespace + {':'}).len
  let space = line.find(' ', skipped)
  if space < 0:                         # still the command's name: the commands starting with it, no "holding" ones
    let typed = line[skipped .. ^1].toLowerAscii
    if typed.len > 0:
      result.at = skipped
      for name in Commands:
        if name.startsWith(typed): result.names.add name
    return
  let command = line[skipped ..< space].toLowerAscii
  let partAt = line.skipSpaces(space + 1)
  let part = line[partAt .. ^1]
  let folder = folderStart(command, part, titles)
  if folder >= 0:
    let folderAt = line.skipSpaces(partAt + folder)
    if folderAt < line.len: result = (folderAt, @folders)
    return
  result = argumentCompletion(command, part, titles, folders)
  if result.at >= 0: result.at += partAt

proc matches*(line: string, titles: openArray[string], folders: openArray[string] = []): seq[string] =
  ## The names the typed one may be: those starting with it first, then those holding it (case ignored, each once).
  let (at, names) = completing(line, titles, folders)
  if at < 0: return
  let part = line[at .. ^1].toLowerAscii
  var holding: seq[string]
  for name in names:
    let lower = name.toLowerAscii
    if lower == part or name in result or name in holding: continue
    if lower.startsWith(part): result.add name
    elif part in lower: holding.add name
  result.add holding

proc choices*(line: string, titles: openArray[string], folders: openArray[string] = []): tuple[at: int, names: seq[string]] =
  ## The feed / folder names Tab offers in the picker: one typed whole first, then those `matches` gives.
  ## Nothing while the command's name is still typed. `at`: where the typed name starts in `line`.
  let (at, names) = completing(line, titles, folders)
  if at < 0 or line.strip(trailing = false, chars = Whitespace + {':'}).find(' ') < 0: return (-1, @[])
  result.at = at
  for name in names:
    if cmpIgnoreCase(name, line[at .. ^1]) == 0 and name notin result.names: result.names.add name
  for name in matches(line, titles, folders):
    if name notin result.names: result.names.add name

proc suggestion*(line: string, titles: openArray[string], folders: openArray[string] = []): string =
  ## The rest of the first name that starts with the typed one, shown after it; "" if none.
  let found = matches(line, titles, folders)
  if found.len == 0: return
  let at = completing(line, titles, folders).at
  if found.len > 1 and line[0 ..< at].strip(chars = Whitespace + {':'}).len == 0:
    return                              # a command's name: the rest only once it is the one
  let part = line[at .. ^1]
  if found[0].len > part.len and cmpIgnoreCase(found[0][0 ..< part.len], part) == 0: return found[0][part.len .. ^1]

proc complete*(line: string, titles: openArray[string], folders: openArray[string] = []): string =
  ## Tab: the one name that fits takes the typed one's place; of several feed / folder names, the start they share
  ## (as a shell does); a command's name only once a single one fits.
  result = line
  let found = matches(line, titles, folders)
  if found.len == 0: return
  let at = completing(line, titles, folders).at
  if found.len == 1: return line[0 ..< at] & found[0]
  if line[0 ..< at].strip(chars = Whitespace + {':'}).len == 0: return   # a command's name: only once it is the one
  var shared = found[0].toRunes
  for name in found:
    let letters = name.toRunes
    var same = 0
    while same < min(shared.len, letters.len) and shared[same].toLower == letters[same].toLower: inc same
    shared.setLen(same)
  if shared.len > line[at .. ^1].runeLen: result = line[0 ..< at] & $shared   # only "holding" names: nothing shared, unchanged

proc onOff*(arg: string): int =
  ## "on" / "off" -> 1 / 0, anything else -1.
  case arg.toLowerAscii()
  of "on", "1", "yes": 1
  of "off", "0", "no": 0
  else: -1
