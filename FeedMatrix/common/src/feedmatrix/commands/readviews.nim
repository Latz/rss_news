## What READ shows of a feed: its view (:view, `v`), pictures (:images, `i`), the page loaded again (:reload).
##
## Input:  the arguments of the command, or a feed id with the wanted view or switch.
## Output: the setting of the feed in the database and feeds.json, or that for all feeds in the settings; READ built anew, a
##         status message. picturesFeed: the feed meant, 0 = none.
import std/[strutils, sets]
import queries/queries
from fulltext import forgetText
import ../cmdline/cmdline
import ../state/state, ../model/model, ../readtext/pictures
import gettext_i18n

useDomain "feedmatrix"

proc picturesFeed*(): int64 =
  ## The feed `i` and :images switch: the selected one in SOURCES, else the selected story's; 0 = none.
  if focus == pSources: (if nav[selectedNavIndex].kind == nkFeed: nav[selectedNavIndex].id else: 0'i64)
  elif selectedStoryIndex < view.len: view[selectedStoryIndex].feedId
  else: 0'i64

proc setPictures*(feedId: int64, on: bool) =
  ## READ shows the feed's pictures, or not; kept in the store and in feeds.json.
  var title = ""
  for feed in feedList:
    if feed.id == feedId: title = feed.title
  if title.len == 0: return
  database.setFeedImages(feedId, on)
  reloadCounts()
  writeFeedsFile()
  readFor = 0   # shown again, with its pictures asked for
  statusMessage = (if on: tr("pictures on for $1", [title]) else: tr("pictures off for $1", [title])) &
                  (if imagesAll: tr("  (all feeds show pictures now: :images all off)") else: "")

proc togglePictures*() =
  let feedId = picturesFeed()
  if feedId == 0: statusMessage = tr("select a feed or a story first")
  else: setPictures(feedId, not feedPictures(feedId))

proc setView*(feedId: int64, readView: ReadView) =
  ## What READ shows of the feed's stories; kept in the store and in feeds.json.
  var title = ""
  for feed in feedList:
    if feed.id == feedId: title = feed.title
  if title.len == 0: return
  database.setFeedView(feedId, readView)
  reloadCounts()
  writeFeedsFile()
  readFor = 0   # shown again in the new view
  statusMessage = tr("view $1 for $2", [$readView, title])

proc setViewCmd*(readView: ReadView) =
  ## The view of the feed `i` would switch (picturesFeed).
  let feedId = picturesFeed()
  if feedId == 0: statusMessage = tr("select a feed or a story first")
  else: setView(feedId, readView)

proc cycleView*() =
  ## `v`: Auto -> Feed -> Text -> Story -> Auto for the feed.
  let feedId = picturesFeed()
  if feedId == 0: statusMessage = tr("select a feed or a story first")
  else: setView(feedId, if viewOf(feedId) == rvStory: rvAuto else: succ(viewOf(feedId)))

proc setPicturesAll*(on: bool) =
  ## Pictures for every feed, over the setting per feed, which stays: off again, the feeds switched on before keep theirs.
  imagesAll = on
  savePrefs()
  readFor = 0
  var own = 0
  for feed in feedList:
    if feed.images: inc own
  statusMessage = if on: tr("pictures on for all feeds")
                  else: trn("pictures for all feeds off ($1 feed keeps its own)", "pictures for all feeds off ($1 feeds keep theirs)", own, own)

proc defaultViewCmd(wanted: ReadView) =
  ## :view default <view>; rvDefault: only shows the current one.
  if wanted == rvDefault:
    statusMessage = tr("default view: $1", [$defaultView]) & "  (:view default auto|feed|text|story)"
    return
  defaultView = wanted
  savePrefs()
  readFor = 0
  statusMessage = tr("default view $1", [$defaultView])

proc viewCmd*(args: seq[string]) =
  let isDefault = args.len > 0 and args[0].toLowerAscii == "default"
  let rest = if isDefault: args[1 .. ^1] else: args
  let wanted = if rest.len > 0: parseEnum[ReadView](rest[0].toLowerAscii, rvDefault) else: rvDefault
  if rest.len > 0 and wanted == rvDefault:
    statusMessage = tr("unknown view: $1", [rest[0]]) & "  (auto | feed | text | story)"
  elif isDefault: defaultViewCmd(wanted)
  elif rest.len == 0:
    let feedId = picturesFeed()
    statusMessage = (if feedId == 0: tr("default view: $1", [$defaultView]) else: tr("view: $1", [$viewOf(feedId)])) &
                    "  (:view auto|feed|text|story, :view default <view>)"
  else: setViewCmd(wanted)

proc reloadPageCmd*() =
  ## Developer command, not in the help: forget the selected story's cached page, it is loaded again.
  if selectedStoryIndex notin 0 ..< view.len: statusMessage = tr("select a story first")
  elif viewOf(view[selectedStoryIndex].feedId) == rvFeed: statusMessage = tr("the feed's view is Feed: no page")
  else:
    let id = view[selectedStoryIndex].id
    database.forgetText(id)
    requested.excl id
    readFor = 0
    statusMessage = tr("reloading page")

proc imagesCmd*(args: seq[string]) =
  let all = args.len > 0 and args[0].toLowerAscii == "all"
  let rest = if all: args[1 .. ^1] else: args
  let switchValue = if rest.len > 0: onOff(rest[0]) else: -1
  if all: setPicturesAll(if switchValue < 0: not imagesAll else: switchValue == 1)
  elif switchValue < 0: togglePictures()
  elif picturesFeed() == 0: statusMessage = tr("select a feed or a story first")
  else: setPictures(picturesFeed(), switchValue == 1)
