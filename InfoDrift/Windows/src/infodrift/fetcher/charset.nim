## Charset detection and transcoding to UTF-8 for feed bodies. WinHTTP hands
## us raw bytes with no charset awareness (see winhttp.nim) -- a feed served
## as ISO-8859-1/windows-1252/UTF-16 needs to be converted before it reaches
## `parseXML`, which only understands UTF-8.

import std/[strutils, tables]
import winim/lean # brings in MultiByteToWideChar/WideCharToMultiByte/CP_UTF8
                   # (declared in winim's winnls.nim, unlike the WinHttp*
                   # API which winim doesn't declare at all -- see winhttp.nim)

## Common single/multi-byte charset names (as seen in a Content-Type header
## or an XML declaration's encoding= attribute, lowercased) mapped to their
## Windows codepage id, for MultiByteToWideChar. UTF-16 variants are handled
## separately below (1200/1201 aren't valid MultiByteToWideChar codepages --
## UTF-16 is already wide, not "multi-byte" input in that API's sense).
const CodepageByCharset = {
  "iso-8859-1": 28591'i32, "latin1": 28591'i32, "latin-1": 28591'i32,
  "windows-1252": 1252'i32, "cp1252": 1252'i32,
  "us-ascii": 20127'i32, "ascii": 20127'i32,
}.toTable

proc detectCharset*(contentTypeHeader, bodyPrefix: string): string =
  ## Returns a canonical lowercase charset name, or "" if undetermined.
  ## Priority: (1) charset= param on the Content-Type header, (2) a BOM at
  ## the start of the body, (3) an encoding="..." attribute in a leading
  ## <?xml ...?> declaration (always ASCII-safe to scan regardless of the
  ## document's real encoding), (4) "".
  # (1) Content-Type header, e.g. "text/xml; charset=ISO-8859-1"
  let ctLower = contentTypeHeader.toLowerAscii()
  let charsetIdx = ctLower.find("charset=")
  if charsetIdx >= 0:
    var val = ctLower[charsetIdx + "charset=".len .. ^1]
    let semiIdx = val.find(';')
    if semiIdx >= 0: val = val[0 ..< semiIdx]
    val = val.strip(chars = {' ', '"', '\''})
    if val.len > 0:
      return val

  # (2) byte-order mark: EF BB BF = UTF-8, FF FE = UTF-16 LE, FE FF = UTF-16 BE
  if bodyPrefix.len >= 2:
    if bodyPrefix.len >= 3 and bodyPrefix[0] == '\xEF' and bodyPrefix[1] == '\xBB' and bodyPrefix[2] == '\xBF':
      return "utf-8"
    if bodyPrefix[0] == '\xFF' and bodyPrefix[1] == '\xFE':
      return "utf-16le"
    if bodyPrefix[0] == '\xFE' and bodyPrefix[1] == '\xFF':
      return "utf-16be"

  # (3) XML declaration, e.g. <?xml version="1.0" encoding="windows-1252"?>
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

  ""   # (4) undetermined

proc utf16BytesToWide(raw: string, littleEndian: bool): seq[uint16] =
  ## Reinterprets raw UTF-16 bytes as wide chars directly -- no Win32 call
  ## needed (or possible: 1200/1201 aren't valid MultiByteToWideChar
  ## codepages). An odd byte count is malformed input; returns @[] and lets
  ## the caller fall back to passthrough rather than guess.
  if raw.len mod 2 != 0:
    return @[]
  result = newSeq[uint16](raw.len div 2)
  for charIdx in 0 ..< result.len:
    let lowByte = raw[2*charIdx].uint8
    let highByte = raw[2*charIdx + 1].uint8
    result[charIdx] = if littleEndian: uint16(lowByte) or (uint16(highByte) shl 8)
                       else: (uint16(lowByte) shl 8) or uint16(highByte)

proc transcodeToUtf8*(raw: string, charset: string): string =
  ## No-op passthrough (after stripping a leading UTF-8 BOM) for "", "utf-8",
  ## or any charset not recognized. Otherwise converts to UTF-8 via
  ## WideCharToMultiByte, first building a UTF-16 buffer either by
  ## reinterpreting the raw bytes directly (utf-16le/be) or via
  ## MultiByteToWideChar for a single/multi-byte codepage. Never raises: if
  ## any step fails or reports zero characters, returns `raw` unchanged
  ## rather than surfacing a transcode failure.
  let normalized = charset.strip().toLowerAscii()
  if normalized.len == 0 or normalized in ["utf-8", "utf8"]:
    if raw.len >= 3 and raw[0] == '\xEF' and raw[1] == '\xBB' and raw[2] == '\xBF':
      return raw[3 .. ^1]
    return raw

  if raw.len == 0:
    return raw

  # raw.len is a live HTTP response body size -- guard the narrowing
  # int-to-int32 conversions below (the Win32 APIs here take int32
  # lengths) so an oversized response can't raise an uncatchable
  # RangeDefect.
  if raw.len > int32.high.int:
    return raw

  # step 1: decode the input to UTF-16 (`wideBuf`)
  var wideBuf: seq[uint16]
  if normalized in ["utf-16", "utf-16le"]:   # plain "utf-16" without a BOM is assumed little-endian
    wideBuf = utf16BytesToWide(raw, littleEndian = true)
    if wideBuf.len == 0:
      return raw
  elif normalized == "utf-16be":
    wideBuf = utf16BytesToWide(raw, littleEndian = false)
    if wideBuf.len == 0:
      return raw
  elif normalized in CodepageByCharset:
    # single/multi-byte codepage: first call asks for the size, second call converts
    let codepage = CodepageByCharset[normalized]
    let srcPtr = cast[LPCCH](unsafeAddr raw[0])
    let wideChars = MultiByteToWideChar(codepage, 0, srcPtr, raw.len.int32, nil, 0)
    if wideChars <= 0:
      return raw
    wideBuf = newSeq[uint16](wideChars)
    let wideWritten = MultiByteToWideChar(codepage, 0, srcPtr, raw.len.int32,
                                          cast[LPWSTR](addr wideBuf[0]), wideChars)
    if wideWritten <= 0:
      return raw
    wideBuf.setLen(wideWritten)
  else:   # charset we don't know: hand the bytes on unchanged
    return raw

  # step 2: encode the UTF-16 as UTF-8 (again size query first, then conversion)
  if wideBuf.len == 0 or wideBuf.len > int32.high.int:
    return raw

  let widePtr = cast[LPCWCH](addr wideBuf[0])
  let wideLen = wideBuf.len.int32
  let utf8Bytes = WideCharToMultiByte(CP_UTF8, 0, widePtr, wideLen, nil, 0, nil, nil)
  if utf8Bytes <= 0:
    return raw
  var utf8Buf = newString(utf8Bytes)
  let utf8Written = WideCharToMultiByte(CP_UTF8, 0, widePtr, wideLen,
                                        cast[LPSTR](addr utf8Buf[0]), utf8Bytes, nil, nil)
  if utf8Written <= 0:
    return raw
  utf8Buf
