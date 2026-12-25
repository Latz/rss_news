## Decompresses HTTP response bodies based on the Content-Encoding header.
##
## WinHTTP's own built-in decompression (WINHTTP_OPTION_DECOMPRESSION) only
## understands gzip/deflate, not Brotli -- so instead of relying on it at
## all, winhttp.nim sends its own "Accept-Encoding: gzip, deflate, br" and
## leaves the response body exactly as received on the wire; decompression
## for all three encodings happens here instead, under one code path we can
## unit-test directly with known compressed byte sequences.

import std/strutils
import zippy/common
import ./boundedinflate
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

type BrotliDecodeError = object of CatchableError

const
  MinBrotliOutputBuffer = 65_536
  MaxBrotliOutputBuffer = 64 * 1024 * 1024
  BrotliBufferGrowthFactor = 8

proc decompressBrotliSafe(compressedBody: string): string =
  ## One-shot decompression, retried with a growing output buffer:
  ## BROTLI_DECODER_RESULT_ERROR doesn't distinguish "buffer too small" from
  ## "genuinely corrupt data", so this keeps growing (capped at
  ## MaxBrotliOutputBuffer -- feed bodies are always small) before finally
  ## raising BrotliDecodeError, which the caller treats as corrupt/
  ## unsupported input and falls back to the original bytes.
  if compressedBody.len == 0:
    return ""
  var outputBufferSize = max(MinBrotliOutputBuffer, compressedBody.len * 20)
  while outputBufferSize <= MaxBrotliOutputBuffer:
    var outputBuffer = newString(outputBufferSize)
    var decodedSize = csize_t(outputBufferSize)
    # nimqc:ignore(sink/cast) reason="byte view of a non-empty string, char and uint8 have the same size"
    let compressedPtr = cast[ptr UncheckedArray[uint8]](unsafeAddr compressedBody[0])
    # nimqc:ignore(sink/cast) reason="byte view of a non-empty string, char and uint8 have the same size"
    let outputPtr = cast[ptr UncheckedArray[uint8]](addr outputBuffer[0])
    let decodeResult = BrotliDecoderDecompress(csize_t(compressedBody.len), compressedPtr, addr decodedSize, outputPtr)
    if decodeResult == BROTLI_DECODER_RESULT_SUCCESS:
      outputBuffer.setLen(decodedSize.int)
      return outputBuffer
    outputBufferSize *= BrotliBufferGrowthFactor
  raise newException(BrotliDecodeError, "brotli decompression failed or exceeded the output size cap")

const MaxDecompressedBytes* = 64 * 1024 * 1024 ## output cap against decompression bombs

proc decompressBody*(body: string, contentEncoding: string): string =
  ## Never raises: if decompression fails for any reason (truncated
  ## transfer, unexpected format, ...), returns `body` unchanged rather than
  ## surfacing a decompression error -- downstream XML parsing then fails
  ## with its own ("invalid XML") error instead, same fail-safe philosophy
  ## as charset.transcodeToUtf8.
  if body.len == 0:
    return body
  case contentEncoding.strip().toLowerAscii()
  of "gzip", "x-gzip":
    try:
      # Bounded while decoding (a forged ISIZE or a deflate bomb can't allocate past the cap);
      # over the cap fails like any bad stream and the body then fails as invalid XML.
      uncompressBounded(body, dfGzip, MaxDecompressedBytes)
    except CatchableError:
      body
  of "deflate":
    # RFC 7230 says "deflate" means a zlib-wrapped stream (RFC 1950), but
    # plenty of servers send raw DEFLATE (RFC 1951) instead -- try the
    # spec-correct form first, then fall back, mirroring how browsers cope
    # with this same real-world ambiguity.
    try:
      uncompressBounded(body, dfZlib, MaxDecompressedBytes)
    except CatchableError:
      try:
        uncompressBounded(body, dfDeflate, MaxDecompressedBytes)
      except CatchableError:
        body
  of "br":
    try:
      decompressBrotliSafe(body)
    except CatchableError:
      body
  else:
    body
