## :site and :stats: the website and the statistics of a feed.
##
## Input:  a feed's name, or none for the selected feed (:site also the selected story's).
## Output: the website in the browser, the statistics window; a status message. siteOf: the address, "" = none.
import std/[strutils, times, tables]
import queries/queries
import win, feedmenu
import ../state/state
import gettext_i18n

useDomain "feedmatrix"

proc siteOf*(args: seq[string]): string =
  ## :site's address: the website of the named feed, else of the selected SOURCES feed, else of the selected story's feed.
  var feedId = 0'i64
  if args.len > 0:
    for feed in feedList:
      if cmpIgnoreCase(feed.title, args.join(" ")) == 0: feedId = feed.id
    if feedId == 0: return ""
  elif nav[selectedNavIndex].kind == nkFeed: feedId = nav[selectedNavIndex].id
  elif selectedStoryIndex < view.len: feedId = view[selectedStoryIndex].feedId
  if feedId != 0: result = database.feedStats(feedId, nowUnix()).site

proc siteCmd*(args: seq[string]) =
  let site = siteOf(args)
  if site.len == 0:
    statusMessage = if args.len > 0: tr("no feed named $1", [args.join(" ")]) else: tr("select a feed or a story first")
  else:
    openUrl(site)
    statusMessage = tr("opened $1", [site])

proc statsCmd*(args: seq[string]) =
  ## :stats opens the statistics window of the selected feed, :stats <name> of the feed with that name.
  var row = nav[selectedNavIndex]
  if args.len > 0:
    row = NavRow()
    for navRow in nav:
      if navRow.kind == nkFeed and cmpIgnoreCase(navRow.label, args.join(" ")) == 0: row = navRow
  if row.kind != nkFeed: statusMessage = (if args.len > 0: tr("no feed named $1", [args.join(" ")]) else: tr("select a feed first"))
  else: showStats(hwnd, row.label, database.feedStats(row.id, epochTime().int64), @(heatMap.counts.getOrDefault(row.id)))
