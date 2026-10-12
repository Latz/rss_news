## Charset detection and transcoding to UTF-8 for feed bodies. WinHTTP hands
## us raw bytes with no charset awareness (see the HTTP transport backends) -- a feed served
## as ISO-8859-1/windows-1252/UTF-16 needs to be converted before it reaches
## `parseXML`, which only understands UTF-8.
import std/[strutils, encodings, unicode]

proc detectCharset*(contentTypeHeader, bodyPrefix: string): string =
  ## Returns a canonical lowercase charset name, or "" if undetermined.
  ## Priority: (1) charset= param on the Content-Type header, (2) a BOM at
  ## the start of the body, (3) an encoding="..." attribute in a leading
  ## <?xml ...?> declaration (always ASCII-safe to scan regardless of the
  ## document's real encoding), (4) "".
  let ctLower = contentTypeHeader.toLowerAscii()
  let charsetIdx = ctLower.find("charset=")
  if charsetIdx >= 0:
    var val = ctLower[charsetIdx + "charset=".len .. ^1]
    let semiIdx = val.find(';')
    if semiIdx >= 0: val = val[0 ..< semiIdx]
    val = val.strip(chars = {' ', '"', '\''})
    if val.len > 0:
      return val

  if bodyPrefix.len >= 2:
    if bodyPrefix.len >= 3 and bodyPrefix[0] == '\xEF' and bodyPrefix[1] == '\xBB' and bodyPrefix[2] == '\xBF':
      return "utf-8"
    if bodyPrefix[0] == '\xFF' and bodyPrefix[1] == '\xFE':
      return "utf-16le"
    if bodyPrefix[0] == '\xFE' and bodyPrefix[1] == '\xFF':
      return "utf-16be"

  let declStart = bodyPrefix.find("<?xml")
  if declStart >= 0:
    let declEnd = bodyPrefix.find("?>", declStart)
    let decl = (if declEnd >= 0: bodyPrefix[declStart ..< declEnd] else: bodyPrefix[declStart .. ^1]).toLowerAscii()
    let encIdx = decl.find("encoding=")
    if encIdx >= 0:
      var val = decl[encIdx + "encoding=".len .. ^1]
      val = val.strip(chars = {' ', '"', '\''})
      var name = ""
      for ch in val:
        if ch in {'"', '\''} or ch in Whitespace: break
        name.add(ch)
      if name.len > 0:
        return name

  ""

proc utf16ToUtf8(raw: string, littleEndian: bool): string =
  ## Decodes UTF-16 bytes (surrogate pairs included) in plain Nim -- std/encodings
  ## does not know the UTF-16 names on every platform. Returns "" for malformed
  ## input (odd byte count, lone surrogate); the caller then passes the bytes through.
  if raw.len mod 2 != 0: return ""
  var units = newSeq[uint16](raw.len div 2)
  for index in 0 ..< units.len:
    let first = raw[2 * index].uint8
    let second = raw[2 * index + 1].uint8
    units[index] = if littleEndian: uint16(first) or (uint16(second) shl 8)
                   else: (uint16(first) shl 8) or uint16(second)
  var index = 0
  while index < units.len:
    var codepoint = int(units[index])
    inc index
    if codepoint in 0xD800 .. 0xDBFF:
      if index >= units.len or int(units[index]) notin 0xDC00 .. 0xDFFF: return ""
      codepoint = 0x10000 + ((codepoint - 0xD800) shl 10) + (int(units[index]) - 0xDC00)
      inc index
    elif codepoint in 0xDC00 .. 0xDFFF:
      return ""
    result.add(Rune(codepoint).toUTF8())

proc transcodeToUtf8*(raw: string, charset: string): string =
  ## Converts a feed body to UTF-8. Never raises: a no-op passthrough (after
  ## stripping a leading UTF-8 BOM) for "", "utf-8" and any charset it does not
  ## know, and the original bytes if a conversion fails.
  let normalized = charset.strip().toLowerAscii()
  if normalized.len == 0 or normalized in ["utf-8", "utf8"]:
    if raw.len >= 3 and raw[0] == '\xEF' and raw[1] == '\xBB' and raw[2] == '\xBF':
      return raw[3 .. ^1]
    return raw
  if raw.len == 0:
    return raw
  if normalized in ["utf-16", "utf-16le", "utf-16be"]:
    # a BOM states the byte order authoritatively, whatever the label says
    var littleEndian = normalized != "utf-16be"
    if raw.len >= 2 and raw[0] == '\xFF' and raw[1] == '\xFE': littleEndian = true
    elif raw.len >= 2 and raw[0] == '\xFE' and raw[1] == '\xFF': littleEndian = false
    let decoded = utf16ToUtf8(raw, littleEndian)
    return if decoded.len == 0: raw else: decoded
  let known = normalized in ["iso-8859-1", "latin1", "latin-1", "us-ascii", "ascii", "latin9", "latin2"] or
              normalized.startsWith("iso-8859-") or normalized.startsWith("windows-125") or
              normalized.startsWith("cp125") or normalized in ["koi8-r", "koi8-u"]
  if not known:
    return raw
  try:
    let converted = convert(raw, "UTF-8", normalized)
    if converted.len == 0: raw else: converted
  except CatchableError:
    raw
