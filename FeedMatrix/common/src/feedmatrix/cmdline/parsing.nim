## Taking an entered `:` line apart.
##
## Input:  the line, with or without its ':' (parseCommand); a switch's argument (onOff); a `/` line (splitSearch).
## Output: the command's name in lower case and its arguments; 1 = on, 0 = off, -1 = neither; the words searched for and the name to save them under.
import std/strutils

proc parseCommand*(line: string): tuple[name: string, args: seq[string]] =
  ## ":add url Folder" -> ("add", @["url", "Folder"]); the leading ':' is optional.
  ## Input:  line: the entered line
  ## Output: name: the command in small letters, "" = blank line; args: the words after it
  var words = line.strip(chars = Whitespace + {':'}).splitWhitespace()
  if words.len == 0: return
  result.name = words[0].toLowerAscii()
  result.args = words[1 .. ^1]

proc splitSearch*(line: string): tuple[words, name: string, save: bool] =
  ## "linux kernel > Kernel" -> ("linux kernel", "Kernel", true); without a name the words are it.
  ## Only a '>' after a space (or at the start) counts: "a->b" is searched as it stands.
  ## Input:  line: the text entered after `/`
  ## Output: words: what is searched; name: the name to save it under; save: true = save it
  for at, character in line:
    if character == '>' and (at == 0 or line[at - 1] == ' '):
      result = (line[0 ..< at].strip(), line[at + 1 .. ^1].strip(), true)
      if result.name.len == 0: result.name = result.words
      return
  result.words = line

proc onOff*(arg: string): int =
  ## "on" / "off" -> 1 / 0, anything else -1.
  ## Input:  arg: the word typed
  ## Output: 1, 0 or -1
  case arg.toLowerAscii()
  of "on", "1", "yes": 1
  of "off", "0", "no": 0
  else: -1
