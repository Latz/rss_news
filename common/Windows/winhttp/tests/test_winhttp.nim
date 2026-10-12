import std/tables
import unittest2
import winhttp_backend

suite "winhttp.parseRawHeaders":
  test "parses simple CRLF-joined headers":
    let headers = parseRawHeaders("Content-Type: text/xml\r\nContent-Length: 42\r\n")
    check headers["content-type"] == "text/xml"
    check headers["content-length"] == "42"

  test "keys are lowercased regardless of original casing":
    let headers = parseRawHeaders("ETag: \"abc123\"\r\nLast-Modified: Wed, 01 Jan 2025 00:00:00 GMT\r\n")
    check headers["etag"] == "\"abc123\""
    check headers["last-modified"] == "Wed, 01 Jan 2025 00:00:00 GMT"

  test "duplicate headers: last one wins":
    let headers = parseRawHeaders("X-Custom: first\r\nX-Custom: second\r\n")
    check headers["x-custom"] == "second"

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
