## seekFeeds end to end against a small local HTTP server: the page itself a feed, <link> and anchor feeds,
## blind search, a bot wall, an unreachable site, and the background search.
import std/[net, strutils, os, sequtils]
import unittest2
import feedseeker
from feedseeker/candidates import blindCandidates

const
  Rss = """<?xml version="1.0"?><rss version="2.0"><channel><title>Main RSS</title><link>http://x/</link>
<description>d</description><item><title>One</title><link>http://x/1</link></item></channel></rss>"""
  Atom = """<?xml version="1.0"?><feed xmlns="http://www.w3.org/2005/Atom"><title>Main Atom</title><id>urn:x</id>
<updated>2026-01-01T00:00:00Z</updated><entry><title>One</title><link href="http://x/1"/><id>1</id><updated>2026-01-01T00:00:00Z</updated></entry></feed>"""
  EmptyRss = """<?xml version="1.0"?><rss version="2.0"><channel><title>Quiet</title><link>http://x/</link>
<description>d</description></channel></rss>"""
  Home = """<html><head><link rel="alternate" type="application/rss+xml" title="Posts" href="/rss.xml">
<link rel="alternate" type="application/atom+xml" href="/rss.xml/"></head>
<body><a href="/atom">Atom</a> <a href="/quiet.xml">x</a> <a href="/about">About</a></body></html>"""
  Plain = "<html><body>No feed links here.</body></html>"
  Challenge = """<html><body><div id="challenge-error-text">Enable JavaScript and cookies</div></body></html>"""

let port = 47000 + getCurrentProcessId() mod 2000

proc answer(path: string): tuple[status, contentType, body: string] =
  case path
  of "/", "/plain", "/wall": (if path == "/": ("200 OK", "text/html", Home)
                              else: ("200 OK", "text/html", Plain))
  of "/rss.xml", "/rss.xml/", "/self.xml": ("200 OK", "application/rss+xml", Rss)
  of "/atom": ("200 OK", "application/atom+xml", Atom)
  of "/quiet.xml": ("200 OK", "application/rss+xml", EmptyRss)
  of "/feed": ("200 OK", "application/rss+xml", Rss)
  else:
    if path.startsWith("/wall/"): ("403 Forbidden", "text/html", Challenge)
    else: ("404 Not Found", "text/plain", "nope")

proc serve(port: int) {.thread.} =
  let server = newSocket()
  server.setSockOpt(OptReuseAddr, true)
  server.bindAddr(Port(port), "127.0.0.1")
  server.listen()
  while true:
    var client: Socket
    server.accept(client)
    try:
      let requestLine = client.recvLine(timeout = 5000)
      while true:
        let header = client.recvLine(timeout = 5000)
        if header.len == 0 or header == "\r\n": break
      var path = requestLine.split(' ')[1]
      let query = path.find('?')
      if query >= 0: path = path[0 ..< query]
      let (status, contentType, body) = answer(path)
      client.send("HTTP/1.1 " & status & "\r\nContent-Type: " & contentType & "\r\nContent-Length: " & $body.len &
                  "\r\nConnection: close\r\n\r\n" & body)
    except CatchableError: discard
    client.close()

var server: Thread[int]
createThread(server, serve, port)
sleep(200)
let site = "http://127.0.0.1:" & $port
let quick = SeekOptions(timeoutSec: 5, mode: smFast, concurrency: 4)

suite "seekFeeds":
  test "an address that is a feed itself":
    let found = seekFeeds(site & "/self.xml", quick)
    check found.error == "" and found.feeds.len == 1
    check found.feeds[0].source == fsSelf and found.feeds[0].kind == "rss" and found.feeds[0].title == "Main RSS"

  test "<link> and anchor feeds, the same feed once; no blind search when they found some":
    let found = seekFeeds(site, quick)
    check found.error == ""
    check found.feeds.mapIt(it.url) == @[site & "/rss.xml", site & "/atom", site & "/quiet.xml"]
    check found.feeds[0].source == fsMeta and found.feeds[0].linkTitle == "Posts" and found.feeds[0].title == "Main RSS"
    check found.feeds[1].source == fsAnchor and found.feeds[1].kind == "atom" and found.feeds[1].title == "Main Atom"
    check found.feeds[2].title == "Quiet"                  # a feed without items still counts, its title from the head

  test "maxFeeds stops early":
    var opts = quick
    opts.maxFeeds = 1
    check seekFeeds(site, opts).feeds.len == 1

  test "blind search finds /feed when the page names none":
    let found = seekFeeds(site & "/plain", quick)
    # stops once RSS and Atom are found; probes already under way (here /rss.xml) may still add theirs
    check found.feeds.len >= 2 and found.feeds[0].url == site & "/feed" and found.feeds[1].url == site & "/atom"
    check found.feeds.allIt(it.source == fsBlind)
    var noBlind = quick
    noBlind.blind = false
    check seekFeeds(site & "/plain", noBlind).feeds.len == 0

  test "blind search gives up on a bot wall and says so":
    let found = seekFeeds(site & "/wall", quick)
    check found.challenged and found.feeds.len == 0

  test "a site without working HTTPS is searched over plain http":
    let found = seekFeeds("https://127.0.0.1:" & $port & "/self.xml", quick)   # the test server speaks no TLS
    check found.error == "" and found.site == site & "/self.xml" and found.feeds.len == 1

  test "an unreachable site is an error":
    let found = seekFeeds("http://127.0.0.1:" & $(port + 1), quick)
    check found.error.len > 0 and found.feeds.len == 0
    check seekFeeds("mailto:x@y.z", quick).error.len > 0

  test "in the background: startSeek, then pollSeek":
    check startSeek(site, quick)
    check not startSeek(site, quick)                      # one at a time
    var done: tuple[ready: bool, result: SeekResult]
    for _ in 0 ..< 200:
      done = pollSeek()
      if done.ready: break
      sleep(50)
    check done.ready and done.result.feeds.len == 3 and not seekBusy()
    check seekProgress() == (0, 0)                        # idle

  test "the background search counts its probes":
    check startSeek(site & "/plain", quick)
    var seen: tuple[done, total: int]
    var done: tuple[ready: bool, result: SeekResult]
    for _ in 0 ..< 200:
      let p = seekProgress()
      if p.total > 0: seen = p
      done = pollSeek()
      if done.ready: break
      sleep(5)
    check done.ready and seen.total >= 1 + blindCandidates(site & "/plain", smFast).len
    check seen.done <= seen.total
