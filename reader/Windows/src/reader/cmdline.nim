## Vim-style key prefixes (counts, `gg`) and `:` command lines, without any GUI, so they can be tested.
import std/strutils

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

proc parseCommand*(line: string): tuple[name: string, args: seq[string]] =
  ## ":add url Folder" -> ("add", @["url", "Folder"]); the leading ':' is optional.
  var words = line.strip(chars = Whitespace + {':'}).splitWhitespace()
  if words.len == 0: return
  result.name = words[0].toLowerAscii()
  result.args = words[1 .. ^1]

proc onOff*(arg: string): int =
  ## "on" / "off" -> 1 / 0, anything else -1.
  case arg.toLowerAscii()
  of "on", "1", "yes": 1
  of "off", "0", "no": 0
  else: -1
