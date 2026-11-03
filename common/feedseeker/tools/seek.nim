## seek <site> [--fast|--full] [--no-blind]: prints the feeds feedseeker finds on a site.
import std/[os, strutils, times]
import feedseeker

var opts = SeekOptions(userAgent: "Mozilla/5.0 (compatible; FeedSeeker/0.1)")
var site = ""
for arg in commandLineParams():
  case arg
  of "--fast": opts.mode = smFast
  of "--full": opts.mode = smFull
  of "--no-blind": opts.blind = false
  else: site = arg
if site.len == 0: quit("usage: seek <site> [--fast|--full] [--no-blind]", 1)
let started = epochTime()
let found = seekFeeds(site, opts)
echo found.site, "  (", formatFloat(epochTime() - started, ffDecimal, 1), " s)"
if found.error.len > 0: echo "  error: ", found.error
if found.challenged: echo "  bot protection got in the way"
for feed in found.feeds:
  echo "  ", ($feed.source)[2 .. ^1].alignLeft(7), feed.kind.alignLeft(5), feed.url, "  ", feed.title
if found.feeds.len == 0 and found.error.len == 0: echo "  no feed found"
