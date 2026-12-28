## :add: subscribing a feed address, or looking for the feeds of a website in the background; also a new address for a failed feed.
##
## Input:  the arguments of :add (address, folder), the found feeds when the search is done (collectSeek), an old and a new address.
## Output: the feed in the database, feeds.json and the feed link, with its undo entry; several found feeds in the picker; a
##         status message (on Windows also a notice, when the statistics window started the search).
import std/[sets, strutils]
import feedcore/feedrules
import feedseeker
import feedlink
import store/store
import win, feedmenu
import ../state/state, ../model/model, ../fetching/fetching, ../undo/undo
import folders
import gettext_i18n

useDomain "feedmatrix"

proc feedKey(url: string): string =
  ## What two addresses of the same feed have in common.
  ## http/https, "www." and a trailing "/" do not make another feed.
  ## Input:  url: a feed's address
  ## Output: the shortened address, only for comparing
  result = url.toLowerAscii().strip(chars = {'/'})
  let scheme = result.find("://")
  if scheme >= 0: result = result[scheme + 3 .. ^1]
  result.removePrefix("www.")

proc subscribed(url: string): string =
  ## The title of the feed already in the list under this address, "" if none.
  ## Input:  url: a feed's address
  ## Output: the feed's title (its address if it has none), "" = not subscribed
  let key = feedKey(url)
  for knownFeed in feedList:
    if feedKey(knownFeed.url) == key: return (if knownFeed.title.len > 0: knownFeed.title else: knownFeed.url)

proc known(url: string): bool =
  ## The feed is in the list already.
  ## Input:  url: a feed's address
  ## Output: true: subscribed
  subscribed(url).len > 0

proc addCheckedFeed*(url, title: string) =
  ## Subscribes a feed that was already found to be one, into :add's folder (by name, else the one selected then).
  ## Input:  url: the feed's address; title: its title, may be empty
  ## Output: the feed in the store, feeds.json and the daemon's list, an undo entry, statusMessage
  let folder = if seekFolder.len > 0: folderNamed(seekFolder) else: seekInto
  let name = title.splitWhitespace().join(" ")
  let rows = cleanFeedRows(@[FeedRow(url: url, name: name, enabled: true)])   # fills a missing name from the host
  if rows.len == 0: return
  let feedId = database.addFeed(rows[0].url, rows[0].name, folder)
  if not alerts.missingOrExcl(rows[0].url): savePrefs()   # deleted with its alert on and added again: not a message for every old story
  pushUndo(UndoEntry(kind: ukAddFeed, id: feedId, text: rows[0].url, label: tr("added feed $1", [rows[0].name])))
  reloadCounts()
  writeFeedsFile()
  linkAddFeed(rows[0].url, name)
  if linkBuiltinActive(): startRefreshNow()
  statusMessage = tr("feed added: $1", [rows[0].name])

proc seekFeeds(url: string, args: seq[string]) =
  ## Starts the search for the feeds at an address.
  ## Input:  url: the cleaned address; args: of :add, the folder's words after the address
  ## Output: a search started (seek... variables, SeekTimer), or statusMessage saying why not
  seekFolder = if args.len > 1: args[1 .. ^1].join(" ") else: ""
  seekInto = selectedFolder()
  let mode = if blindSearch == "fast": smFast elif blindSearch == "full": smFull else: smStandard
  if not startSeek(url, SeekOptions(userAgent: "feedmatrix/0.1", blind: blindSearch != "off", mode: mode), wakeContext, int(hwnd)):
    statusMessage = tr("still looking for feeds on the last site")
  else:
    seekSite = url
    setTimer(SeekTimer, 100)

proc addFeedCmd*(args: seq[string]) =
  ## A feed address is added as it is; for a web page the site's feeds are looked for in the background (collectSeek).
  ## Input:  args: the address, then the words of a folder's name (optional)
  ## Output: a search started (seek... variables, SeekTimer), or statusMessage saying why not
  if args.len == 0:
    statusMessage = tr("usage: :add <url|website> [folder]")
    return
  let rows = cleanFeedRows(@[FeedRow(url: normalizeSite(args[0]), enabled: true)])
  if rows.len == 0:
    statusMessage = tr("not a valid http(s) address")
    return
  let already = subscribed(rows[0].url)
  if already.len > 0: statusMessage = tr("already subscribed: $1", [already])
  else: seekFeeds(rows[0].url, args)

var seekReplace* = ""   # the failed feed whose stats window started the search: the found feed takes its address

proc replaceFeedUrl*(oldUrl, newUrl: string): bool =
  ## The failed feed gets the found address (name, folder, stories stay) and leaves ⚠ ERRORS at once.
  ## shortcut: no undo entry, add one if a replaced address ever needs taking back.
  ## Input:  oldUrl: the failed feed's address; newUrl: the found one
  ## Output: true: replaced in the store, feeds.json and the daemon's list; false: no feed has oldUrl
  var title = ""
  for feed in feedList:
    if feed.url == oldUrl: title = feed.title
  if title.len == 0: return false
  let update = database.prepare("UPDATE feed SET url = ?2, error = '' WHERE url = ?1")
  update.bindText(1, oldUrl); update.bindText(2, newUrl); discard update.step(); update.finalize()
  if oldUrl in alerts:
    alerts.excl oldUrl; alerts.incl newUrl
    savePrefs()
  reloadCounts()
  rebuildView()
  writeFeedsFile()
  linkRemoveFeed(oldUrl)
  linkAddFeed(newUrl, title)
  if linkBuiltinActive(): startRefreshNow()
  statusMessage = tr("feed address replaced: $1 now reads $2", [title, newUrl])
  true

proc takeFoundFeed*(url, title: string) =
  ## A found feed is taken: it replaces the failed one it was looked for (seekReplace), else it is subscribed.
  ## Input:  url: the feed's address; title: its title
  ## Output: the feed list changed, seekReplace cleared
  let failed = seekReplace
  seekReplace = ""
  if failed.len == 0 or not replaceFeedUrl(failed, url): addCheckedFeed(url, title)

when defined(windows):   # the Windows stats window's "Find feed" button (Wayland's has none)
  var seekFromStats* = false   # collectSeek shows its outcome in a window, not only in the status line
  proc findFromStats(address, failedUrl: string) =
    ## "Find feed" of the stats window: looks for the site's feeds as :add does, the outcome comes in a window.
    ## Input:  address: the website or feed address; failedUrl: address of the failed feed to replace
    ## Output: a search started (seekFromStats, seekReplace), or a notice saying why not
    let busyBefore = seekSite.len > 0
    addFeedCmd(@[address])
    if not busyBefore and seekSite.len > 0:
      seekFromStats = true
      seekReplace = failedUrl
    else: showNotice(hwnd, tr("Find feed"), statusMessage)   # refused at once (bad address, a search still running)
  feedmenu.findFeed = findFromStats

proc collectSeek*() =
  ## The search started by :add finished: one new feed is added, several open the picker.
  ## Input:  none (the background search, pollSeek)
  ## Output: a feed added, `picker` filled or statusMessage set; nothing while the search still runs
  let (ready, found) = pollSeek()
  if not ready: return
  killTimer(SeekTimer)
  seekSite = ""
  var fresh: seq[FoundFeed]
  for feed in found.feeds:
    if not known(feed.url): fresh.add feed
  if fresh.len == 1:
    takeFoundFeed(fresh[0].url, fresh[0].title)
  elif fresh.len > 1:
    picker = fresh
    pickerFill = ""   # replaces a name choice or feed menu that was open
    pickerMenu.setLen(0)
    pickerGo = false
    pickerStories.setLen(0)
    pickerDel = false
    pickerSel = 0
    pickerSite = found.site
    statusMessage = trn("$1 feed on $2", "$1 feeds on $2", fresh.len, fresh.len, found.site)
  elif found.feeds.len > 0: statusMessage = tr("the feeds of $1 are already in the list", [found.site])
  elif found.error.len > 0: statusMessage = found.site & ": " & found.error
  elif found.challenged: statusMessage = tr("no feed found on $1 (its bot protection got in the way)", [found.site])
  else: statusMessage = tr("no feed found on $1", [found.site])
  if fresh.len == 0: seekReplace = ""
  when defined(windows):
    if seekFromStats and fresh.len <= 1:   # with the picker open the notice would take its keys: pickerChoose shows it
      seekFromStats = false
      showNotice(hwnd, tr("Find feed"), statusMessage)
