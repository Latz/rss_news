## Alert on / off for a feed: a system message for its new stories (right-click menu, `:alert`).
##
## Input:  a feed id with the wanted state, or the arguments of `:alert`.
## Output: the setting in settings.json, a status message.
import std/[sets, strutils]
import ../cmdline/cmdline
import ../state/state
import readviews
import gettext_i18n

useDomain "feedmatrix"

proc feedAlert*(feedId: int64): bool =
  ## Whether the feed's new stories are announced.
  ## Input:  feedId: the feed's id
  ## Output: true: they are
  for feed in feedList:
    if feed.id == feedId: return feed.url in alerts

proc setAlert*(feedId: int64, on: bool) =
  ## Switches a feed's alert.
  ## Input:  feedId: the feed's id, an unknown one is ignored; on: true = announce its new stories
  ## Output: alerts, settings.json, statusMessage
  for feed in feedList:
    if feed.id != feedId: continue
    if on: alerts.incl feed.url else: alerts.excl feed.url
    statusMessage = if on: tr("alert on for $1", [feed.title]) else: tr("alert off for $1", [feed.title])
    savePrefs()   # last: it reports a failed write

proc alertCmd*(args: seq[string]) =
  ## :alert [name] [on or off] for the named feed, else the selected one or the selected story's; without a value it switches over.
  ## Input:  args: the words of a feed's name and / or the value, may be empty
  ## Output: the setting changed, or statusMessage when there is no such feed
  var name = args.join(" ")
  var value = -1
  proc named(): int64 =
    ## The feed with that name.
    ## Input:  none (name)
    ## Output: the feed's id, 0 = none
    for feed in feedList:
      if cmpIgnoreCase(feed.title, name) == 0: return feed.id
  var feedId = named()
  if feedId == 0 and args.len > 0 and onOff(args[^1]) >= 0:   # a feed's title may itself end with "on"
    value = onOff(args[^1])
    name = args[0 ..< ^1].join(" ")
    feedId = named()
  if name.len == 0: feedId = picturesFeed()
  if feedId == 0: statusMessage = if name.len > 0: tr("no feed named $1", [name]) else: tr("select a feed or a story first")
  else: setAlert(feedId, if value < 0: not feedAlert(feedId) else: value == 1)
