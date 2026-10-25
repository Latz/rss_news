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
  let contentTypeLower = contentTypeHeader.toLowerAscii()
  let charsetParamPos = contentTypeLower.find("charset=")
  if charsetParamPos >= 0:
    var charsetValue = contentTypeLower[charsetParamPos + "charset=".len .. ^1]
    let semicolonPos = charsetValue.find(';')
    if semicolonPos >= 0: charsetValue = charsetValue[0 ..< semicolonPos]
    charsetValue = charsetValue.strip(chars = {' ', '"', '\''})
    if charsetValue.len > 0:
      return charsetValue

  if bodyPrefix.len >= 2:
    if bodyPrefix.len >= 3 and bodyPrefix[0] == '\xEF' and bodyPrefix[1] == '\xBB' and bodyPrefix[2] == '\xBF':
      return "utf-8"
    if bodyPrefix[0] == '\xFF' and bodyPrefix[1] == '\xFE':
      return "utf-16le"
    if bodyPrefix[0] == '\xFE' and bodyPrefix[1] == '\xFF':
      return "utf-16be"

  let xmlDeclStart = bodyPrefix.find("<?xml")
  if xmlDeclStart >= 0:
    let xmlDeclEnd = bodyPrefix.find("?>", xmlDeclStart)
    let xmlDeclaration = (if xmlDeclEnd >= 0: bodyPrefix[xmlDeclStart ..< xmlDeclEnd] else: bodyPrefix[xmlDeclStart .. ^1]).toLowerAscii()
    let encodingAttrPos = xmlDeclaration.find("encoding=")
    if encodingAttrPos >= 0:
      var charsetValue = xmlDeclaration[encodingAttrPos + "encoding=".len .. ^1]
      charsetValue = charsetValue.strip(chars = {' ', '"', '\''})
      var charsetName = ""
      for character in charsetValue:
        if character in {'"', '\''} or character in Whitespace: break
        charsetName.add(character)
      if charsetName.len > 0:
        return charsetName

  ""

proc utf16ToUtf8(raw: string, littleEndian: bool): string =
  ## Decodes UTF-16 bytes (surrogate pairs included) in plain Nim -- std/encodings
  ## does not know the UTF-16 names on every platform. Returns "" for malformed
  ## input (odd byte count, lone surrogate); the caller then passes the bytes through.
  if raw.len mod 2 != 0: return ""
  var units = newSeq[uint16](raw.len div 2)
  for unitIndex in 0 ..< units.len:
    let firstByte = raw[2 * unitIndex].uint8
    let secondByte = raw[2 * unitIndex + 1].uint8
    units[unitIndex] = if littleEndian: uint16(firstByte) or (uint16(secondByte) shl 8)
                       else: (uint16(firstByte) shl 8) or uint16(secondByte)
  var nextUnit = 0
  while nextUnit < units.len:
    var codePoint = int(units[nextUnit])
    inc nextUnit
    if codePoint in 0xD800 .. 0xDBFF:
      if nextUnit >= units.len or int(units[nextUnit]) notin 0xDC00 .. 0xDFFF: return ""
      codePoint = 0x10000 + ((codePoint - 0xD800) shl 10) + (int(units[nextUnit]) - 0xDC00)
      inc nextUnit
    elif codePoint in 0xDC00 .. 0xDFFF:
      return ""
    result.add(Rune(codePoint).toUTF8())

proc transcodeToUtf8*(raw: string, charset: string): string =
  ## Converts a feed body to UTF-8. Never raises: a no-op passthrough (after
  ## stripping a leading UTF-8 BOM) for "", "utf-8" and any charset it does not
  ## know, and the original bytes if a conversion fails.
  let normalizedCharset = charset.strip().toLowerAscii()
  if normalizedCharset.len == 0 or normalizedCharset in ["utf-8", "utf8"]:
    if raw.len >= 3 and raw[0] == '\xEF' and raw[1] == '\xBB' and raw[2] == '\xBF':
      return raw[3 .. ^1]
    return raw
  if raw.len == 0:
    return raw
  if normalizedCharset in ["utf-16", "utf-16le", "utf-16be"]:
    # a BOM states the byte order authoritatively, whatever the label says
    var littleEndian = normalizedCharset != "utf-16be"
    if raw.len >= 2 and raw[0] == '\xFF' and raw[1] == '\xFE': littleEndian = true
    elif raw.len >= 2 and raw[0] == '\xFE' and raw[1] == '\xFF': littleEndian = false
    let decoded = utf16ToUtf8(raw, littleEndian)
    return if decoded.len == 0: raw else: decoded
  let isKnownCharset = normalizedCharset in ["iso-8859-1", "latin1", "latin-1", "us-ascii", "ascii", "latin9", "latin2"] or
              normalizedCharset.startsWith("iso-8859-") or normalizedCharset.startsWith("windows-125") or
              normalizedCharset.startsWith("cp125") or normalizedCharset in ["koi8-r", "koi8-u"]
  if not isKnownCharset:
    return raw
  try:
    let converted = convert(raw, "UTF-8", normalizedCharset)
    if converted.len == 0: raw else: converted
  except CatchableError:
    raw
