import std/unittest
import midashigawa/fetcher/charset

suite "charset.detectCharset":
  test "charset from Content-Type header":
    check detectCharset("text/xml; charset=iso-8859-1", "") == "iso-8859-1"

  test "charset param is case-insensitive and quotes are stripped":
    check detectCharset("text/xml; CHARSET=\"UTF-8\"", "") == "utf-8"

  test "UTF-8 BOM is detected from the body prefix when no header charset":
    check detectCharset("", "\xEF\xBB\xBF<?xml version=\"1.0\"?>") == "utf-8"

  test "UTF-16LE BOM is detected":
    check detectCharset("", "\xFF\xFE<\x00?\x00") == "utf-16le"

  test "UTF-16BE BOM is detected":
    check detectCharset("", "\xFE\xFF\x00<\x00?") == "utf-16be"

  test "XML declaration encoding attribute (double quotes) is used when no header/BOM":
    check detectCharset("", "<?xml version=\"1.0\" encoding=\"ISO-8859-1\"?><rss></rss>") == "iso-8859-1"

  test "XML declaration encoding attribute (single quotes)":
    check detectCharset("", "<?xml version='1.0' encoding='windows-1252'?>") == "windows-1252"

  test "returns empty when nothing is found":
    check detectCharset("text/xml", "<rss></rss>") == ""

  test "Content-Type charset takes priority over BOM and XML declaration":
    check detectCharset("text/xml; charset=utf-8", "\xFE\xFF<?xml encoding=\"iso-8859-1\"?>") == "utf-8"

suite "charset.transcodeToUtf8":
  test "empty charset is a passthrough":
    check transcodeToUtf8("hello", "") == "hello"

  test "utf-8 charset is a passthrough":
    check transcodeToUtf8("hello", "utf-8") == "hello"

  test "unrecognized charset falls back to passthrough":
    check transcodeToUtf8("hello", "shift_jis") == "hello"

  test "leading UTF-8 BOM is stripped when charset is utf-8 or empty":
    check transcodeToUtf8("\xEF\xBB\xBFhello", "utf-8") == "hello"
    check transcodeToUtf8("\xEF\xBB\xBFhello", "") == "hello"

  test "iso-8859-1 e-acute transcodes correctly to UTF-8":
    let raw = "caf" & "\xE9"
    let expected = "caf" & "\xC3\xA9"
    check transcodeToUtf8(raw, "iso-8859-1") == expected

  test "windows-1252 curly right-quote (0x92) transcodes correctly to UTF-8":
    let raw = "\x92"
    let expected = "\xE2\x80\x99" # U+2019 in UTF-8
    check transcodeToUtf8(raw, "windows-1252") == expected

  test "utf-16le transcodes to UTF-8":
    check transcodeToUtf8("\x41\x00\x42\x00", "utf-16le") == "AB"

  test "utf-16be transcodes to UTF-8":
    check transcodeToUtf8("\x00\x41\x00\x42", "utf-16be") == "AB"

  test "empty raw body is returned unchanged for a recognized charset":
    check transcodeToUtf8("", "iso-8859-1") == ""
