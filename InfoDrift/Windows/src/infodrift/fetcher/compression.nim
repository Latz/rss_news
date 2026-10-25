## Decompresses HTTP response bodies based on the Content-Encoding header.
##
## WinHTTP's own built-in decompression (WINHTTP_OPTION_DECOMPRESSION) only
## understands gzip/deflate, not Brotli -- so instead of relying on it at
## all, winhttp.nim sends its own "Accept-Encoding: gzip, deflate, br" and
## leaves the response body exactly as received on the wire; decompression
## for all three encodings happens here instead, under one code path we can
## unit-test directly with known compressed byte sequences.

import std/strutils
import zippy
import brotli/decode # the raw one-shot BrotliDecoderDecompress only -- NOT
                      # the `brotli` package's own higher-level
                      # `decompressBrotli` streaming wrapper (and not its
                      # encoder side, which we don't need at all). That
                      # wrapper was found, empirically, to heap-corrupt the
                      # process (STATUS_HEAP_CORRUPTION) on malformed/non-
                      # Brotli input -- unacceptable since Content-Encoding
                      # and the bytes behind it come straight off the
                      # network. The raw one-shot call below was verified
                      # safe against garbage, empty, and undersized-buffer
                      # input; see decompressBrotliSafe.

type BrotliDecodeError = object of CatchableError   # raised when the buffer cap is hit or the data is corrupt

const
  MinBrotliOutputBuffer = 65_536            # smallest output buffer tried first (bytes)
  MaxBrotliOutputBuffer = 64 * 1024 * 1024  # give up beyond this (feed bodies are small)
  BrotliBufferGrowthFactor = 8              # buffer size multiplier per retry

proc decompressBrotliSafe(src: string): string =
  ## One-shot decompression, retried with a growing output buffer:
  ## BROTLI_DECODER_RESULT_ERROR doesn't distinguish "buffer too small" from
  ## "genuinely corrupt data", so this keeps growing (capped at
  ## MaxBrotliOutputBuffer -- feed bodies are always small) before finally
  ## raising BrotliDecodeError, which the caller treats as corrupt/
  ## unsupported input and falls back to the original bytes.
  if src.len == 0:
    return ""
  # initial guess: 20x the compressed size, but at least the minimum
  var bufSize = max(MinBrotliOutputBuffer, src.len * 20)
  while bufSize <= MaxBrotliOutputBuffer:
    var outBuf = newString(bufSize)
    var outSize = csize_t(bufSize)   # in: capacity, out: bytes actually written
    let srcPtr = cast[ptr UncheckedArray[uint8]](unsafeAddr src[0])
    let outPtr = cast[ptr UncheckedArray[uint8]](addr outBuf[0])
    let decodeResult = BrotliDecoderDecompress(csize_t(src.len), srcPtr, addr outSize, outPtr)
    if decodeResult == BROTLI_DECODER_RESULT_SUCCESS:
      outBuf.setLen(outSize.int)
      return outBuf
    bufSize *= BrotliBufferGrowthFactor
  raise newException(BrotliDecodeError, "brotli decompression failed or exceeded the output size cap")

proc decompressBody*(body: string, contentEncoding: string): string =
  ## Never raises: if decompression fails for any reason (truncated
  ## transfer, unexpected format, ...), returns `body` unchanged rather than
  ## surfacing a decompression error -- downstream XML parsing then fails
  ## with its own ("invalid XML") error instead, same fail-safe philosophy
  ## as charset.transcodeToUtf8.
  if body.len == 0:
    return body
  case contentEncoding.strip().toLowerAscii()   # header value is case-insensitive
  of "gzip", "x-gzip":
    try:
      zippy.uncompress(body, dfGzip)
    except CatchableError:
      body
  of "deflate":
    # RFC 7230 says "deflate" means a zlib-wrapped stream (RFC 1950), but
    # plenty of servers send raw DEFLATE (RFC 1951) instead -- try the
    # spec-correct form first, then fall back, mirroring how browsers cope
    # with this same real-world ambiguity.
    try:
      zippy.uncompress(body, dfZlib)
    except CatchableError:
      try:
        zippy.uncompress(body, dfDeflate)
      except CatchableError:
        body
  of "br":
    try:
      decompressBrotliSafe(body)
    except CatchableError:
      body
  else:   # identity, empty or an unknown encoding: pass through
    body
