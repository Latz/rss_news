## Vim-style key prefixes (counts, `gg`) and `:` command lines, without any GUI, so they can be tested.
import std/strutils

type
  Pending* = object      ## what was typed before the key that acts
    count*: int          ## numeric prefix, 0 = none
    g*: bool             ## a first `g` is waiting for the second
  Action* = object
    key*: char           ## '\0' = nothing to do yet; 'g' = `gg`
    count*: int          ## the typed count, 0 = none

proc press*(p: var Pending, c: char): Action =
  ## Feeds one typed character; returns the key to act on once it is complete.
  if c in {'1' .. '9'} or (c == '0' and p.count > 0):
    p.count = min(p.count * 10 + (ord(c) - ord('0')), 1_000_000)
    return
  let n = p.count
  p.count = 0
  if c == 'g':
    if p.g:
      p.g = false
      return Action(key: 'g', count: n)
    p.g = true
    p.count = n          # `5gg` keeps its count over the first g
    return
  p.g = false
  Action(key: c, count: n)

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
