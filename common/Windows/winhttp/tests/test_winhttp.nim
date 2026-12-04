import std/[tables, strutils]
import unittest2
import winhttp_backend

suite "winhttp.isHttpsDowngrade":
  test "https to http is a downgrade, nothing else is":
    check isHttpsDowngrade("https://a.example/rss", "http://a.example/rss")
    check isHttpsDowngrade("HTTPS://a.example/rss", "http://b.example/")
    check not isHttpsDowngrade("http://a.example/rss", "https://a.example/rss")
    check not isHttpsDowngrade("https://a.example/rss", "https://b.example/rss")
    check not isHttpsDowngrade("http://a.example/rss", "http://b.example/rss")

suite "winhttp.parseRawHeaders":
  test "parses simple CRLF-joined headers":
    let headers = parseRawHeaders("Content-Type: text/xml\r\nContent-Length: 42\r\n")
    check headers["content-type"] == "text/xml"
    check headers["content-length"] == "42"

  test "keys are lowercased regardless of original casing":
    let headers = parseRawHeaders("ETag: \"abc123\"\r\nLast-Modified: Wed, 01 Jan 2025 00:00:00 GMT\r\n")
    check headers["etag"] == "\"abc123\""
    check headers["last-modified"] == "Wed, 01 Jan 2025 00:00:00 GMT"

  test "repeated headers are joined with commas, in order":
    let headers = parseRawHeaders("Link: <a>; rel=next\r\nX-Custom: first\r\nlink: <b>; rel=prev\r\nX-Custom: second\r\n")
    check headers["x-custom"] == "first, second"
    check headers["link"] == "<a>; rel=next, <b>; rel=prev"

  test "a repeated identical value is not duplicated":
    let headers = parseRawHeaders("Content-Type: text/xml\r\nContent-Type: text/xml\r\n")
    check headers["content-type"] == "text/xml"
    check headers.len == 1

  test "a malformed line without ': ' is skipped, not crashed on":
    let headers = parseRawHeaders("Content-Type: text/xml\r\ngarbageline\r\nX-Ok: yes\r\n")
    check headers.len == 2
    check headers["content-type"] == "text/xml"
    check headers["x-ok"] == "yes"

  test "empty input yields an empty table":
    check parseRawHeaders("").len == 0

  test "blank lines are ignored":
    let headers = parseRawHeaders("X-A: 1\r\n\r\nX-B: 2\r\n")
    check headers.len == 2

  test "value with surrounding whitespace is trimmed":
    let headers = parseRawHeaders("X-Spacey:   value with spaces  \r\n")
    check headers["x-spacey"] == "value with spaces"

suite "winhttp.proxyForWinHttp":
  test "keeps host:port as is":
    check proxyForWinHttp("proxy.example:8080") == "proxy.example:8080"

  test "strips a URL scheme and trailing slash":
    check proxyForWinHttp("http://proxy.example:8080/") == "proxy.example:8080"
    check proxyForWinHttp("HTTPS://proxy.example:3128") == "proxy.example:3128"

  test "blank input means no proxy":
    check proxyForWinHttp("   ") == ""

suite "winhttp.httpRequest URL validation":
  # All of these are rejected before any network access.
  var session: HINTERNET

  setup:
    session = openSession()

  teardown:
    closeSession(session)

  proc rejects(url: string): bool =
    try:
      discard httpRequest(session, "GET", url, 1000)
      false
    except WinHttpError:
      true

  test "non-numeric port raises WinHttpError":
    check rejects("http://example.com:abc/feed")

  test "port above 65535 raises WinHttpError instead of RangeDefect":
    check rejects("http://example.com:70000/feed")

  test "port 0 raises WinHttpError":
    check rejects("http://example.com:0/feed")

  test "unsupported scheme raises WinHttpError":
    check rejects("ftp://example.com/feed")
    check rejects("file:///c:/feed.xml")

  test "scheme-less URL raises WinHttpError":
    check rejects("example.com/feed")

  test "typo'd scheme raises WinHttpError":
    check rejects("htps://example.com/feed")

  test "missing host raises WinHttpError":
    check rejects("http:///feed")

suite "winhttp.buildHeaderBlock":
  test "always asks for compressed encodings and ends with CRLF":
    check buildHeaderBlock(@[]) == "Accept-Encoding: gzip, deflate, br\r\n"

  test "adds conditional headers only when non-empty":
    check buildHeaderBlock(@[], "\"abc\"", "") ==
      "Accept-Encoding: gzip, deflate, br\r\nIf-None-Match: \"abc\"\r\n"
    check "If-Modified-Since: x" in buildHeaderBlock(@[], "", "x")

  test "keeps extra headers in order":
    check buildHeaderBlock(@["A: 1", "B: 2"]) ==
      "Accept-Encoding: gzip, deflate, br\r\nA: 1\r\nB: 2\r\n"

  test "CR/LF/NUL in an extra header raises WinHttpError":
    expect WinHttpError: discard buildHeaderBlock(@["Authorization: Bearer x\r\nX-Evil: 1"])
    expect WinHttpError: discard buildHeaderBlock(@["A: b\nC: d"])
    expect WinHttpError: discard buildHeaderBlock(@["A: b\0c"])

  test "CR/LF in etag or lastModified raises WinHttpError":
    expect WinHttpError: discard buildHeaderBlock(@[], "\"a\"\r\nX: 1")
    expect WinHttpError: discard buildHeaderBlock(@[], "", "x\ny")

  test "non-ASCII values are accepted":
    check "Ünï" in buildHeaderBlock(@["X-Name: Ünï"])

suite "winhttp.effectiveTimeoutMs":
  test "positive timeouts are kept":
    check effectiveTimeoutMs(1) == 1'i32
    check effectiveTimeoutMs(15_000) == 15_000'i32

  test "zero and negative timeouts fall back to the default instead of meaning infinite":
    check effectiveTimeoutMs(0) == DefaultTimeoutMs.int32
    check effectiveTimeoutMs(-1) == DefaultTimeoutMs.int32

  test "values beyond int32 are clamped instead of wrapping":
    check effectiveTimeoutMs(int32.high.int + 1) == int32.high
    check effectiveTimeoutMs(1 shl 40) == int32.high


suite "winhttp.winHttpErrorText":
  test "known codes read as a reason and keep the number":
    check winHttpErrorText(12175) == "the server's security certificate was not accepted (invalid, expired or for another name) (WinHTTP error 12175)"
    check "12029" in winHttpErrorText(12029)

  test "unknown codes still name the number":
    check winHttpErrorText(1) == "the request failed (WinHTTP error 1)"
