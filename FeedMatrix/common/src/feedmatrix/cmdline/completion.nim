## Completing the name being typed in a `:` line: the grey rest behind it, Tab and the picker.
##
## Input:  the line typed so far, the feed titles and the folder names.
## Output: matches / choices: the fitting names; suggestion: the rest to show behind the line; complete: the line after Tab.
import std/strutils
from std/unicode import Rune, runeLen, toRunes, toLower, `$`, `==`
import nameposition

proc matches*(line: string, titles: openArray[string], folders: openArray[string] = []): seq[string] =
  ## The names the typed one may be: those starting with it first, then those holding it (case ignored, each once).
  ## Input:  line: what is typed after `:`; titles: feed titles; folders: folder names
  ## Output: the names in the order to offer them, empty = none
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
  ## Input:  line: what is typed after `:`; titles: feed titles; folders: folder names
  ## Output: at: index into `line`, -1 = nothing to choose; names: the names to offer
  let (at, names) = completing(line, titles, folders)
  if at < 0 or line.strip(trailing = false, chars = Whitespace + {':'}).find(' ') < 0: return (-1, @[])
  result.at = at
  for name in names:
    if cmpIgnoreCase(name, line[at .. ^1]) == 0 and name notin result.names: result.names.add name
  for name in matches(line, titles, folders):
    if name notin result.names: result.names.add name

proc suggestion*(line: string, titles: openArray[string], folders: openArray[string] = []): string =
  ## The rest of the first name that starts with the typed one, shown after it; "" if none.
  ## Input:  line: what is typed after `:`; titles: feed titles; folders: folder names
  ## Output: the text to show behind the typed one, "" = none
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
  ## Input:  line: what is typed after `:`; titles: feed titles; folders: folder names
  ## Output: the completed line; `line` itself when nothing can be added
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
