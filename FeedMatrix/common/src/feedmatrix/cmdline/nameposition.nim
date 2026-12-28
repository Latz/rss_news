## Which part of a `:` line is a name being typed, and what it may be.
##
## Input:  the line typed so far, the feed titles and the folder names.
## Output: where the name starts in the line (-1 = nothing to complete) and all names possible there, not yet filtered by what
##         was typed (except the commands' own names).
import std/strutils
from std/unicode import runeLen
from reader2/settings import Densities
import ../prefs/language
import names

type Completion* = tuple[at: int, names: seq[string]]   # where the name being typed starts (-1: nothing to complete), what it may be

proc skipSpaces(line: string, start: int): int =
  ## Steps over the spaces in a line.
  ## Input:  line: the text; start: index to begin at
  ## Output: index of the first character that is no space, line.len = none
  result = start
  while result < line.len and line[result] == ' ': inc result

proc folderStart(command, part: string, titles: openArray[string]): int =
  ## Where in `part`, the arguments of `command`, the folder begins: after :add's address or :mv's feed title; -1 = not reached.
  ## Input:  command: the command's name; part: its arguments; titles: feed titles
  ## Output: index into `part`, -1 = not reached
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
  ## Input:  part: what follows `:settings `
  ## Output: where the name starts in `part` (-1 = nothing to complete) and what it may be
  let wordEnd = part.find(' ')
  if wordEnd >= 0: (part.skipSpaces(wordEnd + 1), settingValues(part[0 ..< wordEnd].toLowerAscii))
  elif part.runeLen >= 3: (0, @SettingsKeys)
  else: (-1, @[])

proc argumentCompletion(command, part: string, titles, folders: openArray[string]): Completion =
  ## `at` counts from the start of `part`, the arguments of `command`.
  ## Input:  command: the command's name; part: its arguments; titles: feed titles; folders: folder names
  ## Output: where the name starts in `part` (-1 = nothing to complete) and what it may be
  let longEnough = part.runeLen >= 3
  let oneWord = ' ' notin part
  result = (-1, @[])
  case command
  of "mv", "ren", "del", "stats", "site", "alert":
    if longEnough: result = (0, @titles)
  of "go":   # feeds, folders and the categories
    if longEnough: result = (0, @titles & @folders & @(categoryNames()) & @Categories)   # `matches` drops the doubles
  of "layout":
    if oneWord: result = (0, @Densities)
  of "language":
    if oneWord: result = (0, languageChoices())
  of "settings": result = settingsCompletion(part)
  else: discard

proc completing*(line: string, titles, folders: openArray[string]): Completion =
  ## Where in `line` the name being typed starts, and the names it is one of; at = -1: nothing to complete.
  ## ":ren Alp" / ":del Alp" / ":stats Alp" -> feed titles, from 3 letters on; ":add url Te" -> folders, from 1 letter on;
  ## ":mv Alp" -> feed titles as :ren; ":mv Alpha News Te" (a whole title, then a space) -> folders as :add.
  ## Input:  line: what is typed after `:`; titles: feed titles; folders: folder names
  ## Output: at: index into `line`; names: the names, not yet filtered by the typed part of an argument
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
