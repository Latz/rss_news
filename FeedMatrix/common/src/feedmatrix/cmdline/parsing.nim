## Taking an entered `:` line apart.
##
## Input:  the line, with or without its ':' (parseCommand); a switch's argument (onOff).
## Output: the command's name in lower case and its arguments; 1 = on, 0 = off, -1 = neither.
import std/strutils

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
