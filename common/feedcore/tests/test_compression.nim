import std/strutils
import unittest2
import zippy
import feedcore/compression
import feedcore/boundedinflate

suite "compression.decompressBody":
  test "no Content-Encoding is a passthrough":
    check decompressBody("plain text", "") == "plain text"

  test "an unrecognized Content-Encoding is a passthrough":
    check decompressBody("plain text", "identity") == "plain text"

  test "empty body is returned unchanged regardless of encoding":
    check decompressBody("", "gzip") == ""
    check decompressBody("", "br") == ""

  test "gzip round-trip":
    let original = "Hello, this is a test feed body! Hello, this is a test feed body!"
    let compressed = zippy.compress(original, dataFormat = dfGzip)
    check decompressBody(compressed, "gzip") == original

  test "x-gzip is treated the same as gzip":
    let original = "same as gzip"
    let compressed = zippy.compress(original, dataFormat = dfGzip)
    check decompressBody(compressed, "x-gzip") == original

  test "deflate (zlib-wrapped, RFC 1950) round-trip":
    let original = "Hello, this is a test feed body, zlib-wrapped!"
    let compressed = zippy.compress(original, dataFormat = dfZlib)
    check decompressBody(compressed, "deflate") == original

  test "deflate (raw, RFC 1951) round-trip -- the common real-world mislabeling":
    let original = "Hello, this is a test feed body, raw deflate!"
    let compressed = zippy.compress(original, dataFormat = dfDeflate)
    check decompressBody(compressed, "deflate") == original

  test "Content-Encoding value is case-insensitive with surrounding whitespace":
    let original = "case insensitive test"
    let compressed = zippy.compress(original, dataFormat = dfGzip)
    check decompressBody(compressed, "  GZIP  ") == original

  test "br round-trip using a known brotli-compressed byte sequence":
    # From neroist/brotli's own test suite (encoding "lazy test daaaaaataaaaaaa ssddddvfggggfdks meow :3c").
    let compressed =
      "\x1b2\x00\xf8\xc5\xf2\x96\xea\x85\xaei\xed\xe6\xbc\x80\x09g\x0c\xd8\x80\x13I\xc2\x01y\xb0\x81\xf0B \x9d\x0d\xfe\x17S\x11\x9b\x81-O\xb4\x1f\xea\xc6\xac\xeb\"\xa7\x02"
    check decompressBody(compressed, "br") == "lazy test daaaaaataaaaaaa ssddddvfggggfdks meow :3c"

  test "corrupted gzip data falls back to the original bytes rather than raising":
    let garbage = "\x1f\x8b\x08not actually valid gzip data"
    check decompressBody(garbage, "gzip") == garbage

  test "corrupted brotli data falls back to the original bytes rather than raising":
    let garbage = "not brotli data at all"
    check decompressBody(garbage, "br") == garbage

  test "empty-looking but non-empty brotli garbage doesn't crash":
    # Regression guard: a buggy brotli binding was found (during this
    # feature's development) to corrupt the heap -- an unrecoverable native
    # crash, not a catchable exception -- on malformed input like this. If
    # that regresses, this test process itself will crash rather than fail.
    for garbage in ["\x00", "\xFF\xFF\xFF\xFF", "a", "garbagegarbagegarbagegarbagegarbage"]:
      check decompressBody(garbage, "br") == garbage

  test "truncated (but validly-started) brotli data falls back rather than raising":
    let valid = "\x1b2\x00\xf8\xc5\xf2\x96\xea\x85\xaei\xed\xe6\xbc\x80\x09g\x0c\xd8\x80\x13I\xc2\x01y\xb0\x81\xf0B \x9d\x0d\xfe\x17S\x11\x9b\x81-O\xb4\x1f\xea\xc6\xac\xeb\"\xa7\x02"
    let truncated = valid[0 ..< 10]
    check decompressBody(truncated, "br") == truncated

suite "compression: output cap":
  const zeros = 1_000_000
  let plain = newString(zeros) # 1 MB of NULs: compresses ~1000:1

  test "uncompressBounded round-trips every format within the limit":
    for fmt in [dfGzip, dfZlib, dfDeflate]:
      check uncompressBounded(zippy.compress(plain, dataFormat = fmt), fmt, zeros) == plain

  test "uncompressBounded refuses output over the limit in every format":
    for fmt in [dfGzip, dfZlib, dfDeflate]:
      expect ZippyError:
        discard uncompressBounded(zippy.compress(plain, dataFormat = fmt), fmt, zeros - 1)

  test "the limit applies to stored (uncompressed) deflate blocks too":
    let text = "x".repeat(100_000)
    let stored = zippy.compress(text, level = NoCompression, dataFormat = dfDeflate)
    check uncompressBounded(stored, dfDeflate, text.len) == text
    expect ZippyError:
      discard uncompressBounded(stored, dfDeflate, text.len - 1)

  test "a gzip body with a forged small ISIZE is refused, not fully inflated":
    var forged = zippy.compress(plain, dataFormat = dfGzip)
    for offset in 1 .. 4: forged[forged.len - offset] = '\x00'
    expect ZippyError:
      discard uncompressBounded(forged, dfGzip, 1000)

  test "decompressBody falls back to the raw body for a deflate bomb over the cap":
    # One format only: compressing 64 MB is slow in a debug build; the others are covered above.
    let bomb = zippy.compress(newString(MaxDecompressedBytes + 1), dataFormat = dfZlib)
    check bomb.len < 200_000
    check decompressBody(bomb, "deflate") == bomb
