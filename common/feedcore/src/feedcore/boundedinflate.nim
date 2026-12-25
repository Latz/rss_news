## zippy 0.10.20's inflate (MIT, Ryan Oldenburg) with an output limit: zippy grows its result buffer
## without bound while decoding, so a small deflate/zlib/gzip body (up to ~1000:1) can exhaust memory.
## `inflate` here raises ZippyError the moment the output would exceed `maxOutputBytes` bytes, and never
## allocates more than maxOutputBytes + 32. Everything else is unchanged from upstream.

import zippy/[bitstreams, common, internal]

when defined(clang):
  func bitreverse16(v: uint16): uint16 {.importc: "__builtin_bitreverse16", nodecl.}
  proc reverseBits(v: uint16): uint16 {.inline.} =
    bitreverse16(v)
else:
  import std/bitops

const
  fastBits = 9
  fastMask = (1 shl fastBits) - 1

type Huffman = object
  firstCode, firstSymbol: array[16, uint16]
  maxCodes: array[17, uint32]
  # lengths: array[288, uint8]
  values: array[288, uint16]
  fast: array[1 shl fastBits, uint16]

when defined(release):
  {.push checks: off.}

proc lengthHistogram(codeLengths: openArray[uint8]): array[17, uint16] =
  ## How many codes there are of each length; raises when there are more than a length can hold.
  for i in 0 ..< codeLengths.len:
    inc result[codeLengths[i]]
  result[0] = 0

  for i in 1 ..< 16:
    if result[i] > (1.uint16 shl i):
      failUncompress()

proc initHuffman(codeLengths: openArray[uint8]): Huffman =
  ## See https://raw.githubusercontent.com/madler/zlib/master/doc/algorithm.txt

  let histogram = lengthHistogram(codeLengths)

  var
    code: uint32
    k: uint16
    nextCode: array[16, uint32]
  for i in 1 ..< 16:
    nextCode[i] = code
    result.firstCode[i] = code.uint16
    result.firstSymbol[i] = k
    code = code + histogram[i]
    if histogram[i] > 0.uint16 and code - 1 >= (1.uint32 shl i):
      failUncompress()
    result.maxCodes[i] = (code shl (16 - i))
    code = code shl 1
    k += histogram[i]

  result.maxCodes[16] = 1 shl 16

  for i, len in codeLengths:
    if len > 0.uint8:
      let symbolId =
        nextCode[len] - result.firstCode[len] + result.firstSymbol[len]
      # result.lengths[symbolId] = len
      result.values[symbolId] = i.uint16
      if len <= fastBits:
        let fast = (len.uint16 shl fastBits) or i.uint16
        var rev = reverseBits(nextCode[len].uint16) shr (16.uint16 - len)
        while rev < (1 shl fastBits):
          result.fast[rev] = fast
          rev += (1.uint16 shl len)
      inc nextCode[len]

proc decodeSymbolSlow(bitReader: var BitStreamReader, h: Huffman): uint16 =
  let
    k = reverseBits(bitReader.bitBuffer.uint16)
    maxCodeLength = h.maxCodes.len.uint16
  var codeLength = fastBits.uint16 + 1
  while codeLength < maxCodeLength:
    if k.uint32 < h.maxCodes[codeLength]:
      break
    inc codeLength

  if codeLength >= 16.uint16:
    # Bad code length. Instead of raising an exception here though,
    # let the checks handling this return value call failUncompress().
    # For some reason failUncompress() here has significant performance impact
    # on M1 arm64.
    return uint16.high

  let symbolId =
    (k shr (16.uint16 - codeLength)) -
    h.firstCode[codeLength] +
    h.firstSymbol[codeLength]

  result = h.values[symbolId]
  bitReader.bitBuffer = bitReader.bitBuffer shr codeLength
  bitReader.bitsBuffered -= codeLength.int

proc decodeSymbol(bitReader: var BitStreamReader, h: Huffman): uint16 {.inline.} =
  ## This function is the most important for inflate performance.
  let fast = h.fast[bitReader.bitBuffer and fastMask]
  if fast > 0.uint16:
    let codeLength = fast shr fastBits
    result = fast and fastMask
    bitReader.bitBuffer = bitReader.bitBuffer shr codeLength
    bitReader.bitsBuffered -= codeLength.int
  else: # Slow path
    result = bitReader.decodeSymbolSlow(h)

template failTooBig() =
  raise newException(ZippyError, "Decompressed data exceeds the size limit")

proc unpackCodeLength(b: var BitStreamReader, symbol: uint16, unpacked: var array[320, uint8], i: var int) =
  ## One symbol of the code length sequence: a length, or a repetition of the last one or of zeros.
  if symbol <= 15:
    unpacked[i] = symbol.uint8
    inc i
  elif symbol == 16:
    if i == 0:
      failUncompress()
    let
      prev = unpacked[i - 1]
      repeatCount = b.readBits(2).int + 3
    if i + repeatCount > unpacked.len:
      failUncompress()
    for _ in 0 ..< repeatCount:
      unpacked[i] = prev
      inc i
  elif symbol == 17:
    let repeatZeroCount = b.readBits(3).int + 3
    i += repeatZeroCount
  elif symbol == 18:
    let repeatZeroCount = b.readBits(7).int + 11
    i += repeatZeroCount
  else:
    raise newException(ZippyError, "Invalid symbol")

proc readDynamicCodes(b: var BitStreamReader, literalsHuffman, distancesHuffman: var Huffman) =
  ## the code length tables of a dynamic-Huffman block (RFC 1951, 3.2.7)
  let
    hlit = b.readBits(5).int + 257
    hdist = b.readBits(5).int + 1
    hclen = b.readBits(4).int + 4

  if hlit > maxLitLenCodes:
    failUncompress()

  if hdist > maxDistanceCodes:
    failUncompress()

  var clcls: array[19, uint8]
  for i in 0 ..< hclen:
    clcls[clclOrder[i]] = b.readBits(3).uint8

  let clclsHuffman = initHuffman(clcls)

  # From RFC 1951, all code lengths form a single sequence of HLIT + HDIST
  # This means the max unpacked length is 31 + 31 + 257 + 1 = 320

  var
    unpacked: array[320, uint8]
    i: int
  while i != hlit + hdist:
    if b.bitsBuffered < 15:
      b.fillBitBuffer()
    let symbol = decodeSymbol(b, clclsHuffman)
    if b.bitsBuffered < 0:
      failEndOfBuffer()
    b.unpackCodeLength(symbol, unpacked, i)

    if i > hlit + hdist:
      failUncompress()

  literalsHuffman = initHuffman(unpacked.toOpenArray(0, hlit - 1))
  distancesHuffman = initHuffman(unpacked.toOpenArray(hlit, hlit + hdist - 1))

proc putLiteral(dst: var string, op: var int, symbol: uint16, maxOutputBytes: int) {.inline.} =
  if op >= dst.len:
    if op >= maxOutputBytes: failTooBig()
    dst.setLen(min(max(op * 2, 2), maxOutputBytes + 32))
  dst[op] = symbol.char
  inc op

proc copyMatch(dst: var string, op: var int, distance, copyLength, maxOutputBytes: int) {.inline.} =
  ## Repeats the `copyLength` bytes that lie `distance` before the end of the output.
  # Min match is 3 so leave room to overwrite by 13
  if op + copyLength > maxOutputBytes: failTooBig()
  if op + copyLength + 13 > dst.len:
    dst.setLen(min((op + copyLength) * 2 + 10, maxOutputBytes + 32)) # At least 16

  # nimqc:ignore(sink/cast) reason="byte view of a non-empty string, char and uint8 have the same size"
  let bytes = cast[ptr UncheckedArray[uint8]](dst[0].addr)

  if copyLength <= 16 and distance >= 8:
    copy64(bytes, bytes, op, op - distance)
    copy64(bytes, bytes, op + 8, op - distance + 8)
  else:
    var
      copyFrom = op - distance
      copyTo = op
      remaining = copyLength
    while copyTo - copyFrom < 8:
      copy64(bytes, bytes, copyTo, copyFrom)
      remaining -= copyTo - copyFrom
      copyTo += copyTo - copyFrom
    while remaining > 0:
      copy64(bytes, bytes, copyTo, copyFrom)
      copyFrom += 8
      copyTo += 8
      remaining -= 8
  op += copyLength

proc nextSymbol(dst: var string, b: var BitStreamReader, op: var int, literalsHuffman: Huffman,
                maxOutputBytes: int): uint16 {.inline.} =
  ## The next literal or length symbol (on Apple's arm64 the literals before it are written at once).
  when defined(arm64) and defined(macosx):
    b.fillBitBuffer()
    while true:
      result = decodeSymbol(b, literalsHuffman)
      if result > 255 or b.bitsBuffered < 15:
        break
      dst.putLiteral(op, result, maxOutputBytes)
  else:
    if b.bitsBuffered < 15:
      b.fillBitBuffer()
    result = decodeSymbol(b, literalsHuffman)
  if b.bitsBuffered < 0:
    failEndOfBuffer()

proc inflateMatch(dst: var string, b: var BitStreamReader, op: var int, symbol: uint16, distancesHuffman: Huffman,
                  maxOutputBytes: int) {.inline.} =
  ## A length symbol: reads the distance and repeats that stretch of the output.
  b.fillBitBuffer()

  let lengthIdx = (symbol - 257).int
  if lengthIdx >= baseLengths.len:
    failUncompress()

  let copyLength = (
    baseLengths[lengthIdx] +
    b.readBits(baseLengthsExtraBits[lengthIdx].int, false) # Up to 5
  ).int

  let distanceIdx = decodeSymbol(b, distancesHuffman) # Up to 15
  if distanceIdx >= baseDistances.len.uint16:
    failUncompress()

  when sizeof(b.bitBuffer) == 4:
    if b.bitsBuffered < 13:
      b.fillBitBuffer()

  let distance = (
    baseDistances[distanceIdx] +
    b.readBits(baseDistanceExtraBits[distanceIdx].int, false) # Up to 13
  ).int

  if distance > op:
    failUncompress()

  dst.copyMatch(op, distance, copyLength, maxOutputBytes)

proc inflateBlock(
  dst: var string,
  b: var BitStreamReader,
  op: var int,
  fixedCodes: bool,
  maxOutputBytes: int
) =
  var literalsHuffman, distancesHuffman: Huffman
  if fixedCodes:
    literalsHuffman = initHuffman(fixedLitLenCodeLengths)
    distancesHuffman = initHuffman(fixedDistanceCodeLengths)
  else:
    b.readDynamicCodes(literalsHuffman, distancesHuffman)

  while true:
    let symbol = dst.nextSymbol(b, op, literalsHuffman, maxOutputBytes)
    if symbol <= 255:
      dst.putLiteral(op, symbol, maxOutputBytes)
    elif symbol == 256:
      break
    else:
      dst.inflateMatch(b, op, symbol, distancesHuffman, maxOutputBytes)

proc inflateNoCompression(
  dst: var string,
  b: var BitStreamReader,
  op: var int,
  maxOutputBytes: int
) =
  b.skipRemainingBitsInCurrentByte()
  let
    len = b.readBits(16).int
    nlen = b.readBits(16).int
  if len + nlen != 65535:
    failUncompress()
  if len > 0:
    if op + len > maxOutputBytes: failTooBig()
    dst.setLen(op + len) # Make room for the bytes to be copied to
    b.readBytes(dst[op].addr, len)
  op += len

proc inflate*(dst: var string, src: ptr UncheckedArray[uint8], len, pos, maxOutputBytes: int) =
  ## Raises ZippyError if the decoded data would be longer than `maxOutputBytes` bytes.
  var
    b = BitStreamReader(src: src, len: len, pos: pos)
    op: int
    finalBlock: bool
  while not finalBlock:
    let
      bfinal = b.readBits(1)
      btype = b.readBits(2)

    if bfinal != 0.uint16:
      finalBlock = true

    case btype:
    of 0: # No compression
      inflateNoCompression(dst, b, op, maxOutputBytes)
    of 1: # Compressed with fixed Huffman codes
      inflateBlock(dst, b, op, true, maxOutputBytes)
    of 2: # Compressed with dynamic Huffman codes
      inflateBlock(dst, b, op, false, maxOutputBytes)
    else:
      raise newException(ZippyError, "Invalid block header")

  dst.setLen(op)

when defined(release):
  {.pop.}

import zippy/[adler32, crc]

proc gzipDataStart(bytes: ptr UncheckedArray[uint8], compressedLen: int): int =
  ## Where the compressed data begins, after the optional header fields.
  let flags = bytes[3]
  if (flags and 0b11100000'u8) != 0: raise newException(ZippyError, "Reserved flag bits set")
  proc skipZeroTerminated(startPos: int): int =
    for index in startPos ..< compressedLen:
      if bytes[index] == 0: return index + 1
    failUncompress()
  if (flags and 0b100'u8) != 0:
    raise newException(ZippyError, "Currently unsupported flags are set")
  result = 10
  if (flags and 0b1000'u8) != 0: result = skipZeroTerminated(result)
  if (flags and 0b10000'u8) != 0: result = skipZeroTerminated(result)
  if (flags and 0b10'u8) != 0: result += 2

proc uncompressGzip(bytes: ptr UncheckedArray[uint8], compressedLen, maxOutputBytes: int): string =
  if compressedLen < 18: failUncompress()
  if bytes[0] != 31 or bytes[1] != 139: raise newException(ZippyError, "Failed gzip identification values check")
  if bytes[2] != 8: raise newException(ZippyError, "Unsupported compression method")
  let dataStart = gzipDataStart(bytes, compressedLen)
  if dataStart + 8 >= compressedLen: failUncompress()
  inflate(result, bytes, compressedLen, dataStart, maxOutputBytes)
  if read32(bytes, compressedLen - 8) != crc32(result): raise newException(ZippyError, "Checksum verification failed")
  if read32(bytes, compressedLen - 4) != (result.len mod (1 shl 32)).uint32:
    raise newException(ZippyError, "Size verification failed")

proc uncompressZlib(bytes: ptr UncheckedArray[uint8], compressedLen, maxOutputBytes: int): string =
  if compressedLen < 6: failUncompress()
  let methodAndInfo = bytes[0]
  let flags = bytes[1]
  if (methodAndInfo and 0b1111'u8) != 8: raise newException(ZippyError, "Unsupported compression method")
  if (methodAndInfo shr 4) > 7: raise newException(ZippyError, "Invalid compression info")
  if ((methodAndInfo.uint16 * 256) + flags.uint16) mod 31 != 0: raise newException(ZippyError, "Invalid header")
  if (flags and 0b00100000'u8) != 0: raise newException(ZippyError, "Preset dictionary is not yet supported")
  inflate(result, bytes, compressedLen, 2, maxOutputBytes)
  let checksum = bytes[compressedLen - 4].uint32 shl 24 or bytes[compressedLen - 3].uint32 shl 16 or
                 bytes[compressedLen - 2].uint32 shl 8 or bytes[compressedLen - 1].uint32
  if checksum != adler32(result): raise newException(ZippyError, "Checksum verification failed")

proc uncompressBounded*(compressed: string, format: CompressedDataFormat, maxOutputBytes: int): string =
  ## zippy.uncompress for dfGzip/dfZlib/dfDeflate with the output limit `maxOutputBytes`; same header
  ## and checksum checks as zippy, raises ZippyError on bad data or when the limit is exceeded.
  let compressedLen = compressed.len
  if compressedLen == 0: failUncompress()
  # nimqc:ignore(sink/cast) reason="byte view of a non-empty string, char and uint8 have the same size"
  let bytes = cast[ptr UncheckedArray[uint8]](unsafeAddr compressed[0])
  case format
  of dfGzip: result = uncompressGzip(bytes, compressedLen, maxOutputBytes)
  of dfZlib: result = uncompressZlib(bytes, compressedLen, maxOutputBytes)
  else:
    inflate(result, bytes, compressedLen, 0, maxOutputBytes)
