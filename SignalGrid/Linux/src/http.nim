## HTTP GET / POST for SignalGrid on Linux: the same surface as Windows/src/http.nim (WinHTTP), on top of
## std/httpclient through common/Linux/stdhttp (compile with -d:ssl; gzip/deflate/brotli bodies come back decoded).
import std/[strutils, tables, random, times, hashes]
import stdhttp_backend

type HttpRes* = object
  status*: int
  body*: string
  etag*, lastMod*, err*: string

const browserUas = [
  "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36",
  "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:125.0) Gecko/20100101 Firefox/125.0",
  "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.4 Safari/605.1.15",
  "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/123.0.0.0 Safari/537.36",
  "Mozilla/5.0 (X11; Linux x86_64; rv:125.0) Gecko/20100101 Firefox/125.0"]

proc httpPreload*(): bool = true      ## nothing to load lazily on Linux

proc httpGet*(url, etag, lastMod: string, maxBytes = 6_000_000): HttpRes =
  if not (url.startsWith("http://") or url.startsWith("https://")):
    result.err = "unsupported scheme"
    return
  # Random browser identity per request (some sites answer 403 to unknown agents). Local Rand: safe across fetch threads.
  var rng = initRand(int64(epochTime() * 1000) xor int64(hash(url)))
  let session = openSession(rng.sample(browserUas))
  try:
    let response = httpGet(session, url, 15000, etag, lastMod)
    result.status = response.statusCode
    result.etag = response.headers.getOrDefault("etag")
    result.lastMod = response.headers.getOrDefault("last-modified")
    if response.statusCode == 304: return
    if response.statusCode < 200 or response.statusCode >= 300:
      result.err = "HTTP " & $response.statusCode
      return
    result.body = if response.body.len > maxBytes: response.body[0 ..< maxBytes] else: response.body
  except CatchableError as e:
    result.err = "network error: " & e.msg

proc httpPostJson*(url, token, body: string, insecure: bool, timeoutMs = 6000,
                   headers: openArray[(string, string)] = []): HttpRes =
  ## POST <body> as JSON with a bearer token (the external feeddaemon's /rpc, AI endpoints). The body of a non-2xx
  ## answer is kept; `err` is set only when the request itself failed. `insecure` accepts an untrusted certificate.
  ## `headers`: extra request headers (e.g. `x-api-key`).
  if not (url.startsWith("http://") or url.startsWith("https://")):
    result.err = "unsupported scheme"
    return
  let session = openSession("SignalGrid/0.1 (RSS terminal)")
  try:
    let response = httpPostJson(session, url, timeoutMs, body, token, insecure, headers)
    result.status = response.statusCode
    result.body = if response.body.len > 8_000_000: response.body[0 ..< 8_000_000] else: response.body
  except CatchableError as e:
    result.err = "network error: " & e.msg
