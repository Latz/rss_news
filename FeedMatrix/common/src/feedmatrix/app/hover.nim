## The status line text for what is under the mouse.
##
## Input:  a mouse position in window coordinates and the row of STORIES there (-1 = none).
## Output: the text: a button with its key, a feed's address and error, a headline cut short, a picture's address; "" = none.
import std/times
from std/unicode import runeLen
import queries/queries
import gfx
import ../state/state, ../draw/draw
import hittest
import gettext_i18n

useDomain "feedmatrix"

proc keyName(key: char): string =
  ## The name of a button's key as the user knows it.
  ## Input:  key: the button's key code
  ## Output: the text for the status line
  case key
  of AddKey: ":add"
  of DelKey: tr("Del")   # translators: the key on the keyboard
  of UndoKey: tr("Ctrl-z")
  of ModeKey: "F11"
  of RefreshKey: "F5"
  else: $key

proc feedHover(navIndex: int): string =
  ## Address and error of the feed in this row of SOURCES, "" for any other row.
  ## Input:  navIndex: index into nav, may be out of range
  ## Output: address and error as one text, "" = no feed
  if navIndex notin 0 ..< nav.len or nav[navIndex].kind != nkFeed: return
  result = nav[navIndex].url
  for feed in feedList:
    if feed.id == nav[navIndex].id and feed.error.len > 0: result.add "   ⚠ " & feed.error

proc storyHover(story: StoryRow): string =
  ## A headline cut short in STORIES: all of it, source, author, time.
  ## Input:  story: a row of STORIES
  ## Output: the text for the status line, "" when the headline is shown in full
  if story.title.runeLen <= layoutTitleChars * (if wrapHeadlines: 2 else: 1): return   # shortcut: wrapped lines counted as full, a title just over the edge may stay unshown
  story.title & "   · " & story.feedTitle & (if story.author.len > 0: " · " & story.author else: "") & " · " &
    story.published.fromUnix.local.format("yyyy-MM-dd HH:mm")

proc hoverInfo*(mouseX, mouseY: float32, storyRow: int): string =
  ## The status line text for what is under the mouse: a button (with its key), a feed in SOURCES (address, error),
  ## a headline cut short in STORIES (all of it, source, author, time), a picture in READ (its address).
  ## Input:  mouse position; storyRow: what storyRowAt gives for it
  ## Output: the text for the status line, "" = nothing to tell
  let button = buttonAt(mouseX, mouseY)
  if button >= 0: return tr("$1   key $2", [buttons[button].label, keyName(buttons[button].key)])
  if mouseX < layoutNavWidth and mouseY >= layoutTopY + rh and (layoutBottomY == 0 or mouseY < layoutBottomY):
    return feedHover(firstVisibleNavIndex + int((mouseY - layoutTopY - rh) / rh))
  if storyRow >= 0: return storyHover(view[firstVisibleStoryIndex + storyRow])
  pictureUnder(mouseX, mouseY)
