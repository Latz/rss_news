## Small helpers on the shared state: time and ages, a feed's view, switching theme and font.
##
## Input:  seconds, a feed id, a feed text with its view, a theme's name; the font and density of the shared state.
## Output: a text, view or width; setTheme and applyFont change colours, title bar and line height at once.
import std/[times, math]
import queries/queries
import gfx, win
import ../prefs/theme
import types, colors, variables
import gettext_i18n

useDomain "feedmatrix"

proc nowUnix*(): int64 =
  ## The current time.
  ## Input:  none
  ## Output: seconds since 1970
  getTime().toUnix

proc ageStr*(seconds: int64): string =
  ## An age as short text: "now", "5m", "3h", "2d", "4w", "1.5y".
  ## Input:  seconds: the age
  ## Output: the text
  if seconds < 60: tr("now")   # translators: age of a headline in a narrow column, at most 4 characters
  elif seconds < 3600: $(seconds div 60) & "m"
  elif seconds < 86400: $(seconds div 3600) & "h"
  elif seconds < 86400 * 14: $(seconds div 86400) & "d"
  elif seconds div 86400 div 7 <= 52: $(seconds div 86400 div 7) & "w"
  else:
    let halves = seconds * 2 div (86400 * 365) # years in steps of 0.5
    $(halves div 2) & (if halves mod 2 == 1: ".5y" else: "y")

proc viewOf*(feedId: int64): ReadView =
  ## The view READ uses for the feed's stories: its own, else the default.
  ## Input:  feedId: the feed's id
  ## Output: the view, never rvDefault for a feed with its own
  result = defaultView
  for feed in feedList:
    if feed.id == feedId and feed.view != rvDefault: return feed.view

proc wantsPage*(feedText: string, view: ReadView): bool =
  ## The article page is loaded for the story. Auto decides here (later perhaps a model).
  ## Input:  feedText: the text the feed delivered; view: the view used
  ## Output: true: load the page
  case view
  of rvFeed: false
  of rvText, rvStory: true
  of rvAuto, rvDefault: feedText.len < FeedFullChars or '\n' notin feedText   # a long feed text without paragraphs: the page has them

proc setTheme*(name: string): bool {.discardable.} =
  ## Switches to theme `name` at runtime (colours, title bar, repaint); false for an unknown name.
  ## Input:  name: the theme's name or "auto"
  ## Output: true: the theme is set
  if not applyTheme(name): return false
  themeName = name
  readKey = ""                       # the READ lines carry their colours
  titleBar(activePalette.dark, activePalette.bg)
  invalidate()
  true

proc readMargin*(): float32 =
  ## Where the READ text starts right of the pane's border: one character, two in the light layout (more white space).
  ## Input:  none (density, cw)
  ## Output: pixels
  if density == 0: cw * 2 else: cw

proc applyFont*() =
  ## Sets the font and the row height for the size, the screen's scale and the row spacing.
  ## Input:  none (fontName, fontPt, dpiScale, density)
  ## Output: the font of gfx, cw, rh and tOff
  let px = float32(fontPt) * dpiScale
  gfxFont(fontName, px)
  # every pane counts in rh; light: normal + 15 %; normal = the font's line + 3 px; dense: no padding and no line gap of the font; insane: even below the line
  let target = case density
               of 0: ceil(rh * 1.15)
               of 2: ceil(px * 1.05) + 1
               of 3: ceil(px * 0.95)
               else: rh
  if target != rh and (density == 0 or target < rh):
    tOff += (target - rh) / 2
    rh = target
