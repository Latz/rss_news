## One system message for the new stories of the feeds with Alert on (right-click menu, `:alert`) that arrived together.
##
## Input:  the newest story id before new stories were stored; the feeds with an alert and the :mute words of the shared state.
## Output: the message on the desktop, or a window at the program's start (alertNew, showStartAlerts); the stories it is for (alertStories) and its texts (alertMessage).
import std/[sequtils, sets, strutils]
from types import fit
from feedseeker import FoundFeed
import queries/queries
import win
import ../state/state, ../undo/undo
import gettext_i18n

useDomain "feedmatrix"

const
  AlertLines = 4         # a Windows message shows about four lines ...
  AlertLineChars = 60    # ... and takes 255 characters

proc alertStories*(afterId: int64): seq[StoryRow] =
  ## The unread stories stored since then that are announced; those with a :mute word are not.
  ## Input:  afterId: the newest story id before
  ## Output: the stories, in the order they were stored
  if alerts.len == 0: return
  let feedIds = feedList.filterIt(it.url in alerts).mapIt(it.id)
  database.storiesAfter(afterId).filterIt(it.feedId in feedIds and not it.read and not isMuted(it.title, muted))

proc alertMessage*(stories: seq[StoryRow]): tuple[title, text: string] =
  ## The message for stories that arrived together: feed title above the headlines; from several feeds each line names its feed.
  ## Input:  stories: at least one
  ## Output: title and text; what does not fit is counted in the last line
  if stories.len == 1: return (stories[0].feedTitle, stories[0].title)
  let count = trn("$1 new story", "$1 new stories", stories.len, stories.len)
  let oneFeed = stories.allIt(it.feedId == stories[0].feedId)
  result.title = if oneFeed: stories[0].feedTitle.fit(40) & " - " & count else: count
  let shown = if stories.len > AlertLines: AlertLines - 1 else: stories.len
  var lines = stories[0 ..< shown].mapIt((if oneFeed: it.title else: it.feedTitle.fit(20) & ": " & it.title).fit(AlertLineChars))
  if shown < stories.len: lines.add tr("... and $1 more", [$(stories.len - shown)])
  result.text = lines.join("\n")

var startAlerts: seq[StoryRow]   # wait for showStartAlerts

proc alertNew*(afterId: int64, atStart: bool): bool =
  ## Announces what arrived: listed under ALERTS, and shown as a system message or, at the program's start, in a window.
  ## Input:  afterId: the newest story id before the new ones were stored; atStart: they came with the start's fetch
  ## Output: true: there were some, the counts have to be loaded again; the message, or startAlerts for showStartAlerts
  let stories = alertStories(afterId)
  if stories.len == 0: return
  database.addAlerts(stories.mapIt(it.id))
  if atStart: startAlerts.add stories
  else:
    let (title, text) = alertMessage(stories)
    showAlert(title, text)
  true

proc showStartAlerts*() =
  ## Opens the window with the start's new alert stories, or adds them to the open one; waits while something else is open or typed.
  ## Input:  none (startAlerts, the picker... variables)
  ## Output: `picker` with a line per story, pickerStories
  if startAlerts.len == 0 or (picker.len > 0 and pickerStories.len == 0) or showHelp or undoOpen or mode != mNormal or deleting.kind != nkAll: return
  if picker.len == 0: pickerSel = 0
  for story in startAlerts:
    picker.add FoundFeed(title: story.feedTitle, url: story.title)
    pickerStories.add story.id
  startAlerts.setLen(0)
  invalidate()
