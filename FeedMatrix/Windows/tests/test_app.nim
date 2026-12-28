## The window's logic without a window: the shared state (state.nim) is exported, so it is visible; keys go in through
## appChar / appKey like the window procedure sends them, and the state is read back.
## render() never runs (no Direct2D), so syncRead is called by hand where a frame would have.
##
## Input:  typed keys and commands, mouse positions, edited settings.json / feeds.json; a throw-away database.
## Output: the test results.
import std/[os, strutils, sequtils, json, sets, tables, times, algorithm]
from std/unicode import runeLen
import unittest2
import winim/lean
import ../../common/src/feedmatrix/app/app
import ../../common/src/feedmatrix/[state/state, model/model, readtext/pictures, readtext/readtext, fetching/fetching, commands/commands, input/input, draw/draw, undo/undo]
import store/store
import gfx, win
import queries/queries, fulltext, opml/opml
import ../../common/src/feedmatrix/cmdline/cmdline
import feedseeker
import gettext_i18n
import ../../common/src/feedmatrix/prefs/language
from feedbackend import nil
from types import fit
from glassui/imguilite import Pixels
import ../../../reader2/Windows/src/reader2/settings

let dir = getTempDir() / ("feedmatrix_app_" & $getCurrentProcessId())
createDir(dir)
let testDb = openStore(dir / "feedmatrix.db")

let feedA = testDb.addFeed("https://a.example/rss", "Alpha")
let feedB = testDb.addFeed("https://b.example/rss", "Beta")
for (feed, title) in [(feedA, "apple pie"), (feedA, "banana split"), (feedA, "cherry tart"), (feedB, "apricot jam"),
                      (feedB, "blueberry muffin")]:
  # no url and a body: nothing is fetched from the network when a story is shown
  testDb.exec("INSERT INTO story (feed_id, guid_key, title, published, text) VALUES (" & $feed & ", '" & title & "', '" & title &
              "', " & $(1000 + testDb.stories().len) & ", 'one two three four')")

testDb.ensureCache()   # as main() does
writeFile(dir / "settings.json", """{"language": "en"}""")   # the texts checked here are the source texts, whatever Windows speaks
hwnd = CreateWindowEx(0, "STATIC", "test", 0, 0, 0, 10, 10, 0, 0, 0, nil)   # hidden; invalidate() and timers need a handle
appInit(testDb, dir, dir / "feedstate.json")
defaultView = rvFeed

proc reset() =
  ## Puts the store and the shared state back to the start, so that the tests do not depend on each other.
  ## Input:  none
  ## Output: store and shared state
  testDb.exec("UPDATE story SET read = 0, starred = 0, later = 0")
  testDb.exec("UPDATE feed SET rank = 0, rank_at = 0")
  mode = mNormal; query = ""; commandText = ""; statusMessage = ""; unreadOnly = false; hideEmpty = false; sortCol = scNone; sortRev = false
  undoLog = @[]; undoOpen = false; undoByteLimit = UndoByteLimit; selSince = 0; selMouse = false; muted = @[]; savedSearches = @[]; searchCounts.clear()
  focus = pStories; pending = Pending(); deleting = NavRow(); showHelp = false; picked = false; readFor = 0
  selectedNavIndex = 0; firstVisibleNavIndex = 0; firstVisibleStoryIndex = 0; hoverRow = -1; hoverLink = 0; hoverText = ""; lineMark = false; listFree = false; navFree = false
  layoutNavWidth = 0; layoutStoriesX = 0; layoutStoriesWidth = 0; layoutReadX = 0; layoutTopY = 0; layoutListY = 0; layoutListRows = 0; layoutNavRows = 0; layoutReadRows = 0; layoutListHeight = 0
  storyMarkId = 0; cmdHistory = @[]; searchHistory = @[]; historyAt = -1; jumps = Jumps()
  reloadCounts()
  rebuildView(0)
  selectedStoryIndex = 0

proc keys(s: string) =
  ## Types a text into the window.
  ## Input:  s: the characters
  ## Output: appChar called for each
  for c in s: appChar(ord(c))

proc titles(): seq[string] =
  ## The headlines listed.
  ## Input:  none (view)
  ## Output: their titles in order
  view.mapIt(it.title)

include app_lists, app_reading, app_commands, app_helpers, app_undo, app_undoedges, app_panes, app_mouse

close(testDb)
removeDir(dir)
