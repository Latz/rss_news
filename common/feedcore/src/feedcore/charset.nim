## Charset detection and transcoding to UTF-8 for feed bodies. WinHTTP hands
## us raw bytes with no charset awareness (see the HTTP transport backends) -- a feed served
## as ISO-8859-1/windows-1252/UTF-16 needs to be converted before it reaches
## `parseXML`, which only understands UTF-8.
import std/[strutils, encodings, unicode]

proc charsetFromHeader(contentTypeHeader: string): string =
  ## The charset= param of a Content-Type header, "" if there is none.
  let contentTypeLower = contentTypeHeader.toLowerAscii()
  let charsetParamPos = contentTypeLower.find("charset=")
  if charsetParamPos < 0: return ""
  result = contentTypeLower[charsetParamPos + "charset=".len .. ^1]
  let semicolonPos = result.find(';')
  if semicolonPos >= 0: result = result[0 ..< semicolonPos]
  result = result.strip(chars = {' ', '"', '\''})

proc charsetFromBom(body: string): string =
  if body.startsWith("\xEF\xBB\xBF"): "utf-8"
  elif body.startsWith("\xFF\xFE"): "utf-16le"
  elif body.startsWith("\xFE\xFF"): "utf-16be"
  else: ""

proc charsetFromXmlDeclaration(bodyPrefix: string): string =
  ## The encoding="..." attribute of a leading <?xml ...?>, "" if there is none.
  let xmlDeclStart = bodyPrefix.find("<?xml")
  if xmlDeclStart < 0: return ""
  let xmlDeclEnd = bodyPrefix.find("?>", xmlDeclStart)
  let xmlDeclaration = (if xmlDeclEnd >= 0: bodyPrefix[xmlDeclStart ..< xmlDeclEnd] else: bodyPrefix[xmlDeclStart .. ^1]).toLowerAscii()
  let encodingAttrPos = xmlDeclaration.find("encoding=")
  if encodingAttrPos < 0: return ""
  let charsetValue = xmlDeclaration[encodingAttrPos + "encoding=".len .. ^1].strip(chars = {' ', '"', '\''})
  for character in charsetValue:
    if character in {'"', '\''} or character in Whitespace: break
    result.add(character)

proc detectCharset*(contentTypeHeader, bodyPrefix: string): string =
  ## Returns a canonical lowercase charset name, or "" if undetermined.
  ## Priority: (1) charset= param on the Content-Type header, (2) a BOM at
  ## the start of the body, (3) an encoding="..." attribute in a leading
  ## <?xml ...?> declaration (always ASCII-safe to scan regardless of the
  ## document's real encoding), (4) "".
  result = charsetFromHeader(contentTypeHeader)
  if result.len == 0: result = charsetFromBom(bodyPrefix)
  if result.len == 0: result = charsetFromXmlDeclaration(bodyPrefix)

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

proc isConvertibleCharset(charset: string): bool =
  charset in ["iso-8859-1", "latin1", "latin-1", "us-ascii", "ascii", "latin9", "latin2"] or
    charset.startsWith("iso-8859-") or charset.startsWith("windows-125") or
    charset.startsWith("cp125") or charset in ["koi8-r", "koi8-u"]

proc transcodeUtf16(raw, normalizedCharset: string): string =
  ## A UTF-16 body as UTF-8, the original bytes if that gives nothing.
  # a BOM states the byte order authoritatively, whatever the label says
  let littleEndian = case charsetFromBom(raw)
                     of "utf-16le": true
                     of "utf-16be": false
                     else: normalizedCharset != "utf-16be"
  let decoded = utf16ToUtf8(raw, littleEndian)
  if decoded.len == 0: raw else: decoded

proc transcodeToUtf8*(raw: string, charset: string): string =
  ## Converts a feed body to UTF-8. Never raises: a no-op passthrough (after
  ## stripping a leading UTF-8 BOM) for "", "utf-8" and any charset it does not
  ## know, and the original bytes if a conversion fails.
  let normalizedCharset = charset.strip().toLowerAscii()
  if normalizedCharset.len == 0 or normalizedCharset in ["utf-8", "utf8"]:
    result = if charsetFromBom(raw) == "utf-8": raw[3 .. ^1] else: raw
  elif raw.len > 0 and normalizedCharset in ["utf-16", "utf-16le", "utf-16be"]:
    result = transcodeUtf16(raw, normalizedCharset)
  elif raw.len == 0 or not isConvertibleCharset(normalizedCharset):
    result = raw
  else:
    try:
      let converted = convert(raw, "UTF-8", normalizedCharset)
      result = if converted.len == 0: raw else: converted
    except CatchableError:
      result = raw
