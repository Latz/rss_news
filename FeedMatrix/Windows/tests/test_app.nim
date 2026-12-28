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

suite "app: navigation":
  setup: reset()

  test "start: newest story first and selected, counts loaded":
    check view.len == 5 and view[0].title == "blueberry muffin" and selectedStoryIndex == 0
    check nav[0].kind == nkAll and nav[0].unread == 5

  test "j k with counts, gg G, clamped at both ends":
    keys "j"; check selectedStoryIndex == 1
    keys "k"; check selectedStoryIndex == 0
    keys "k"; check selectedStoryIndex == 0
    keys "3j"; check selectedStoryIndex == 3
    keys "99j"; check selectedStoryIndex == 4
    keys "gg"; check selectedStoryIndex == 0
    keys "G"; check selectedStoryIndex == 4
    keys "2G"; check selectedStoryIndex == 1

  test "a count waits for its key":
    keys "5"
    check pending.count == 5
    keys "j"
    check pending.count == 0 and selectedStoryIndex == 4

  test "h l switch the pane, but not into a READ pane that is not drawn":
    keys "h"; check focus == pSources
    keys "l"; check focus == pStories
    keys "l"; check focus == pStories     # layoutReadRows = 0: READ was not laid out
    keys "h"; keys "j"                    # SOURCES: j moves the source and shows its stories
    check selectedNavIndex == 1 and nav[selectedNavIndex].kind == nkStar and view.len == 0

  test "J K step through the sources and reset the search":
    keys "J"; check selectedNavIndex == 1
    keys "J"; check nav[selectedNavIndex].kind == nkLater
    keys "J"; check nav[selectedNavIndex].kind == nkFeed
    check view.len in 2 .. 3
    keys "K"; keys "K"; keys "K"; check selectedNavIndex == 0 and view.len == 5

  test "the help opens with ? and closes with q":
    keys "?"; check showHelp
    keys "q"; check not showHelp

suite "app: layout":
  # What drawing sets for the mouse and scrolling is set by hand: 10 x 20 px cells, SOURCES 100 px, STORIES from x = 100.
  setup:
    reset()
    cw = 10; rh = 20
    layoutNavWidth = 100; layoutStoriesX = 100; layoutStoriesWidth = 500; layoutReadX = 600; layoutTopY = rh; layoutListY = rh * 3
    layoutListRows = 3; layoutNavRows = 2

  test "the list scrolls to keep the selection in view":
    check listRows() == 3
    keys "j"; check firstVisibleStoryIndex == 0
    keys "4j"; check selectedStoryIndex == 4 and firstVisibleStoryIndex == 2        # last row of a 3-row window
    keys "G"; check firstVisibleStoryIndex == 2
    keys "gg"; check firstVisibleStoryIndex == 0
    layoutListRows = 0
    check listRows() == 1                                # never 0: no division or empty window

  test "a long list goes on at its end: selection and scroll position stay, nothing unseen is marked read":
    let long = testDb.addFeed("https://long.example/rss", "Long")
    testDb.exec("WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 1000) INSERT INTO story " &
                "(feed_id, guid_key, title, published, text) SELECT " & $long & ", i, 'long ' || i, 10000 + i, 'text' FROM n")
    defer:
      testDb.exec("DELETE FROM feed WHERE id = " & $long)
      reset()
    proc open() =
      ## Selects the feed with the 1000 stories.
      ## Input:  none
      ## Output: its short list
      reset(); layoutListRows = 3
      for index, row in nav:
        if row.kind == nkFeed and row.id == long: selectedNavIndex = index
      rebuildView(0)
    open()
    growNearEnd(); check view.len == 300 and moreStories           # the end is far away
    keys "290j"; growNearEnd(); check view.len == 300
    keys "8j"
    let top = firstVisibleStoryIndex
    growNearEnd()
    check view.len == 600 and view[selectedStoryIndex].title == "long 702" and firstVisibleStoryIndex == top
    check view.countIt(it.read) == 2                               # the two headlines left, not those passed over
    rebuildView(); check view.len == 600                           # a refresh keeps the length
    keys "G"; check selectedStoryIndex == 999 and view[999].title == "long 1" and not moreStories
    open(); check view.len == 300
    keys "700G"; check selectedStoryIndex == 699
    # the wheel and the scrollbar
    open(); appWheel(-99, false, 300); growNearEnd()
    check view.len == 600 and firstVisibleStoryIndex == 297 and selectedStoryIndex == 0 and view.countIt(it.read) == 297
    open(); firstVisibleStoryIndex = 299; dragging = 3
    growNearEnd(); check view.len == 300
    dragging = 0; growNearEnd(); check view.len == 600
    # n goes on where unread ones are left, and only there
    open(); testDb.exec("UPDATE story SET read = 1 WHERE title <> 'long 5' AND feed_id = " & $long); reloadCounts(); rebuildView(0)
    keys "n"; check view[selectedStoryIndex].title == "long 5"
    open(); testDb.exec("UPDATE story SET read = 1 WHERE feed_id = " & $long); reloadCounts(); rebuildView(0)
    keys "n"; check view.len == 300 and statusMessage == "no more unread"
    # by age, oldest first: the oldest of all, not of the newest 300
    sortCol = scAge; sortRev = true; rebuildView(0)
    check view[0].title == "long 1"
    selectedStoryIndex = 299; growNearEnd(); check view.len == 600 and view[299].title == "long 300" and selectedStoryIndex == 299
    # by headline the new ones would land between the old ones: the list keeps its length
    sortCol = scTitle; sortRev = false; rebuildView(0)
    selectedStoryIndex = 299; growNearEnd(); check view.len == 300 and moreStories
    # a search, and a list whose first headlines are all muted
    open(); query = "long"; rebuildView(0)
    selectedStoryIndex = 299; growNearEnd(); check view.len == 600 and view.mapIt(it.id).deduplicate.len == 600
    open(); testDb.exec("UPDATE story SET title = 'xyz' WHERE published > 10100 AND feed_id = " & $long)
    muted = @["xyz"]; rebuildView(0); check view.len == 0
    growNearEnd(); check view.len == 100 and not moreStories

  test "SOURCES scrolls with its selection":
    focus = pSources
    keys "j"; keys "j"; keys "j"
    check selectedNavIndex == 3 and firstVisibleNavIndex == 2
    keys "gg"
    check selectedNavIndex == 0 and firstVisibleNavIndex == 0

  test "the wheel scrolls the pane under the mouse, the selection stays":
    layoutListRows = 2; layoutNavRows = 1
    appWheel(-1, false, 300)                            # down in STORIES
    check firstVisibleStoryIndex == 3 and selectedStoryIndex == 0 and focus == pStories and listFree
    appWheel(-99, false, 300); check firstVisibleStoryIndex == view.len      # the last headline leaves over the top edge, not further
    appWheel(99, false, 300); check firstVisibleStoryIndex == 0
    check view[0].read and view[view.high].read              # scrolled over the top edge = read
    rebuildView(); check firstVisibleStoryIndex == 0 and listFree       # a refresh keeps the scrolled list
    appWheel(-1, false, 50)                             # over SOURCES
    check firstVisibleNavIndex == min(3, nav.len - 1) and selectedNavIndex == 0 and focus == pStories and navFree
    keys("j"); check not listFree and selectedStoryIndex == 1       # moving the selection brings it back into view

  test "the pane borders can be dragged":
    layoutWidth = 800; layoutReadRows = 2; navCols = 32; readPct = 55; dragging = 0
    check appOverBorder(102) and appOverBorder(598) and not appOverBorder(300)
    appClick(102, layoutListY + 1, false)                   # on the border: no story is selected
    check dragging == 1 and selectedStoryIndex == 0
    appMouseMove(400, layoutListY)
    check navCols == 40
    appMouseMove(5, layoutListY)
    check navCols == NavCols.a                          # clamped
    appMouseUp()
    check dragging == 0
    layoutNavWidth = 100; layoutReadX = 600
    appClick(600, layoutListY + 1, false)
    check dragging == 2
    appMouseMove(450, layoutListY)                          # READ from x = 450 of 800, feed list 100 px
    check readPct == 50
    appMouseUp()

  test "a click selects a story, a double click opens it and counts as read":
    appClick(300, layoutListY + rh * 2 + 1, false)
    check focus == pStories and selectedStoryIndex == 2 and picked
    appClick(300, layoutListY + 1, true)
    check selectedStoryIndex == 0 and view[0].read

  test "a click below the last story selects nothing":
    appClick(300, layoutListY + rh * 2 + 1, false)
    let before = selectedStoryIndex
    firstVisibleStoryIndex = 4                                           # window scrolled so that row 2 would be story 6
    appClick(300, layoutListY + rh * 2 + 1, false)
    check selectedStoryIndex == before

  test "a click in SOURCES selects the source and shows its stories":
    appClick(50, layoutTopY + rh + rh * 4 + 1, false)         # 5th row: Beta
    check focus == pSources and nav[selectedNavIndex].label == "Beta" and view.len == 2 and firstVisibleStoryIndex == 0
    appClick(50, layoutTopY + 1, false)                       # the panel title changes nothing
    check nav[selectedNavIndex].label == "Beta"

  test "the column titles sort, and headerCol maps x to the column":
    check headerCol(0) == scNone and headerCol(cw * 5) == scAge and headerCol(cw * 12) == scSource and headerCol(cw * 30) == scTitle
    appClick(layoutStoriesX + cw * 25, layoutListY - rh + 1, false)
    check sortCol == scTitle and titles()[0] == "apple pie"
    appClick(layoutStoriesX + cw * 25, layoutListY - rh + 1, false)
    check sortRev and titles()[0] == "cherry tart"

  test "hover follows the row under the mouse and leaves with it":
    appMouseMove(300, layoutListY + rh + 1)
    check hoverRow == 1
    appMouseMove(300, layoutListY + rh * 9)                  # below the 5 stories
    check hoverRow == -1
    appMouseMove(300, layoutListY + 1)
    appMouseMove(50, layoutListY + 1)                        # over SOURCES
    check hoverRow == -1
    appMouseMove(300, layoutListY + 1); appMouseLeave()
    check hoverRow == -1

suite "app: search":
  setup: reset()

  test "one or two letters wait, the third letter searches":
    keys "/ap"
    check mode == mSearch and query == "ap" and view.len == 5      # not searched yet
    keys "p"
    check view.len == 5                                            # waits for a pause in typing
    appTimer(SearchTimer)
    check titles() == @["apple pie"]

  test "Enter searches a short query and leaves the search line":
    keys "/ap"
    appChar(13)
    check mode == mNormal and focus == pStories
    check view.len == 2 and "apple pie" in titles() and "apricot jam" in titles()

  test "Enter searches at once, without waiting for the pause":
    keys "/apple"
    check view.len == 5
    appChar(13)
    check view.len == 1 and mode == mNormal

  test "Esc clears the query and the full list returns":
    keys "/apple"
    appTimer(SearchTimer)
    check view.len == 1
    appChar(27)
    check mode == mNormal and query == "" and view.len == 5

  test "Backspace down to nothing shows everything, once more leaves the line":
    keys "/app"
    appTimer(SearchTimer)
    check view.len == 1
    for _ in 1 .. 3: appChar(8)
    check query == "" and view.len == 5 and mode == mSearch
    appChar(8)
    check mode == mNormal

  test "multi-byte input survives a Backspace":
    keys "/"
    appChar(0xFC)                         # ü
    check query == "ü"
    appChar(8)
    check query == ""

suite "app: saved searches":
  setup: reset()

  proc labels(): seq[string] =
    ## The rows of SOURCES.
    ## Input:  none (nav)
    ## Output: their labels in order
    nav.mapIt(it.label)
  proc save(line: string) =
    ## Enters a line with Enter.
    ## Input:  line: the characters
    ## Output: appChar called for each
    keys line
    appChar(13)

  test "/ SEARCH is listed only while there are saved searches":
    check "/ SEARCH" notin labels()
    save "/apple > Fruit"
    check mode == mNormal and query == "" and focus == pStories
    check nav[selectedNavIndex].kind == nkSearch and nav[selectedNavIndex].label == "Fruit" and titles() == @["apple pie"]
    check labels()[3 .. 4] == @["/ SEARCH", "Fruit"]
    runCmd("del")
    keys "y"
    check savedSearches.len == 0 and "/ SEARCH" notin labels() and testDb.stories().len == 5

  test "the words before the > are searched while the name is typed":
    keys "/apple > Fr"
    appTimer(SearchTimer)
    check titles() == @["apple pie"]
    appChar(27)
    check savedSearches.len == 0

  test "no name: the words are it; the same name gets the new words; no words: nothing saved":
    save "/ap >"
    check savedSearches.mapIt(it.name) == @["ap"] and titles() == @["apricot jam", "apple pie"]   # newest first
    save "/cherry > AP"
    check savedSearches.len == 1 and titles() == @["cherry tart"]
    save "/ > x"
    check savedSearches.len == 1 and "before the >" in statusMessage and query == ""

  test "/ SEARCH itself lists the stories of all of them, z folds it":
    save "/apple > One"
    save "/cherry > Two"
    runCmd("go search")
    check titles() == @["cherry tart", "apple pie"]
    keys "z"
    check "One" notin labels() and "/ SEARCH" in labels()
    keys "z"
    check "One" in labels()

  test "R marks only what the search finds, u hides it":
    save "/ap > Fruit"
    unreadOnly = true
    rebuildView()
    keys "R"
    check testDb.unreadIds().len == 3 and statusMessage == "marked 2 read in Fruit"
    setFocus(pSources)
    check view.len == 0

  test "a search whose words hold no letters finds nothing and marks nothing":
    save "/++ > Plus"
    check view.len == 0
    keys "R"
    check testDb.unreadIds().len == 5
    save "/apple > Fruit"
    runCmd("go search")
    check titles() == @["apple pie"]

  test "the unread counts follow new and read stories":
    proc counted(): seq[int] =
      ## What frames do until the thread has answered the newest request.
      ## Input:  none (nav)
      ## Output: the unread counts of the / SEARCH rows
      for _ in 1 .. 500:
        collectSearchCounts()
        if not searchesStale and not countingSearches(): break
        sleep(10)
      nav.filterIt(it.kind in {nkSearches, nkSearch}).mapIt(it.unread)
    save "/ap > Fruit"
    save "/apple > Apples"
    check counted() == @[2, 2, 1]                  # / SEARCH counts the apple pie once
    testDb.exec("INSERT INTO story (feed_id, guid_key, title, published, text) VALUES (" & $feedA & ", 'new', 'apple strudel', 5000, 'x')")
    defer:
      testDb.exec("DELETE FROM story WHERE guid_key = 'new'")
      reset()
    reloadCounts()                                 # as after a refresh
    rebuildView()
    check counted() == @[3, 3, 2] and titles() == @["apple strudel", "apple pie"]
    markRead(0, true)
    check counted() == @[2, 2, 1]
    runCmd("del")
    keys "y"
    check counted() == @[2, 2]

  test ":ren, :go, settings.json":
    save "/apple > One"
    save "/cherry > Two"
    runCmd("ren one")
    check "already" in statusMessage
    runCmd("ren Tart")
    check nav[selectedNavIndex].label == "Tart" and savedSearches[1].words == "cherry"
    runCmd("go one")
    check titles() == @["apple pie"] and parseSourceKey(sourceKey(nav[selectedNavIndex])) == (nkSearch, 1'i64)
    savedSearches = @[]
    loadPrefs()
    check savedSearches.mapIt(it.name) == @["One", "Tart"]
    savedSearches = @[]
    savePrefs()

suite "app: reading state":
  setup: reset()

  test "READ stays empty while SOURCES has the focus, the story shows once in the headlines":
    setFocus(pSources)
    syncRead()
    check readFor == 0
    discard appKey(kTab, '\0')                   # Tab: into the headlines
    syncRead()
    check focus == pStories and readFor == view[0].id

  test "Shift-Tab goes back a pane (SOURCES wraps to the last), b pages up outside READ too":
    setFocus(pStories)
    discard appKey(kBackTab, '\0')
    check focus == pSources
    discard appKey(kBackTab, '\0')
    check focus == maxPane()
    setFocus(pStories)
    keys "G"
    let last = selectedStoryIndex
    discard appKey(kShiftSpace, '\0')
    check last > 0 and selectedStoryIndex < last

  test "the story selected automatically is not read, a picked one is":
    syncRead()
    check readFor == view[0].id and not view[0].read
    keys "j"
    syncRead()
    check view[0].read and view[1].read and readFor == view[1].id   # the left one and the picked one
    check nav[0].unread == 3                       # counts follow without a restart

  test "m toggles, :read marks the whole view, u shows only the unread":
    keys "r"; check view[0].read and nav[0].unread == 4
    keys "r"; check not view[0].read and nav[0].unread == 5
    keys "r"
    keys "u"
    check unreadOnly and view.len == 4
    keys ":read"; appChar(13)
    check view.allIt(it.read) and nav[0].unread == 0 and statusMessage == "marked 4 read"

  test "e hides feeds without unread, the selected row stays":
    let all = nav.len
    keys ":read"; appChar(13)                                       # everything in ALL read
    keys "e"
    check hideEmpty and nav.len < all
    keys "e"
    check nav.len == all

  test "R marks the selected feed or ALL read, but not STARRED":
    selectedNavIndex = nav.mapIt(it.kind).find(nkStar); rebuildView(0)
    keys "R"; check statusMessage == "select a feed or folder" and nav[0].unread == 5
    selectedNavIndex = 3; rebuildView(0)
    check nav[selectedNavIndex].kind == nkFeed
    keys "R"
    check nav[selectedNavIndex].unread == 0 and view.allIt(it.read) and nav[0].unread > 0
    selectedNavIndex = 0; rebuildView(0)
    keys "R"
    check nav[0].unread == 0 and view.allIt(it.read)

  test "R on a folder marks the feeds in it and in its subfolders read, no others":
    let outer = testDb.addFolder("Outer R")
    let inner = testDb.addFolder("Inner R", outer)
    try:
      testDb.exec("UPDATE feed SET folder_id = " & $inner & " WHERE id = " & $feedA)
      reloadCounts()
      selectedNavIndex = nav.mapIt(it.kind == nkFolder and it.id == outer).find(true)
      rebuildView(0)
      keys "R"
      check testDb.stories(feedId = feedA, unreadOnly = true).len == 0
      check testDb.stories(feedId = feedB, unreadOnly = true).len == 2
      check undoLog.len == 1 and undoLog[0].ids.len == 3
    finally:
      testDb.exec("UPDATE feed SET folder_id = NULL WHERE id = " & $feedA)
      testDb.exec("DELETE FROM folder WHERE id = " & $inner)
      testDb.exec("DELETE FROM folder WHERE id = " & $outer)
      reset()

  test "s stars, S switches to the starred view and back":
    keys "s"; check view[0].starred
    keys "S"
    check nav[selectedNavIndex].kind == nkStar and view.len == 1 and view[0].title == "blueberry muffin"
    keys "S"
    check selectedNavIndex == 0 and view.len == 5

  test "x marks read later, X switches to the read-later view and back":
    keys "x"; check view[0].later > 0 and not view[0].starred and later == 1
    keys "X"
    check nav[selectedNavIndex].kind == nkLater and view.len == 1 and view[0].later > 0 and nav[selectedNavIndex].unread == 1
    keys "x"; check later == 0 and nav[selectedNavIndex].unread == 0   # unmarked in its own view
    keys "X"
    check selectedNavIndex == 0 and view.len == 5

  test "read later: opening in the browser takes it off in any view, scrolling past does not":
    keys "x"; keys "j"; keys "x"                  # two stories on the list
    keys "X"; check view.len == 2
    layoutListRows = 2
    appWheel(-99, false, 300)                     # both scrolled off the top in READ LATER: read, but still on the list
    check later == 2 and view.allIt(it.read)
    keys "X"; selectedStoryIndex = 1              # back in ALL, on the second one
    keys "o"; check later == 1 and view[1].later == 0

  test ":read in READ LATER empties the list, also of stories already read, in one undo step":
    keys "x"; keys "j"; keys "x"
    testDb.setRead(view[0].id)                    # one was read elsewhere, still on the list
    keys "X"; check view.len == 2 and later == 2
    keys ":read"; appChar(13)
    check later == 0 and view.allIt(it.read and it.later == 0) and "2 off read later" in statusMessage
    check undoLog.len == 3 and undoLog[^1].ids.len == 1 and undoLog[^1].laters.len == 2
    check restoreEntry(undoLog[^1]) == ""
    reloadCounts()
    check later == 2
    keys "X"; check selectedNavIndex == 0
    keys ":read"; appChar(13); check later == 2                    # in ALL, :read leaves the list alone

  test "deleting a feed names its starred and read-later stories":
    selectedNavIndex = 3; rebuildView(0)
    check nav[selectedNavIndex].kind == nkFeed and keptNote(nav[selectedNavIndex].id) == ""
    keys "s"; keys "j"; keys "x"
    check keptNote(nav[selectedNavIndex].id) == " (1 starred, 1 read later)"
    deleteCmd()
    check "stories (1 starred, 1 read later)?" in statusMessage
    deleting = NavRow()

  test "t cycles time -> age -> source -> title -> time, T reverses":
    keys "T"
    check sortCol == scNone and "cannot be reversed" in statusMessage
    keys "t"; check sortCol == scAge
    keys "t"; check sortCol == scSource
    keys "t"
    check titles() == @["apple pie", "apricot jam", "banana split", "blueberry muffin", "cherry tart"]
    keys "T"
    check titles()[0] == "cherry tart" and sortRev
    keys "t"
    check sortCol == scNone and not sortRev and view[0].title == "blueberry muffin"

  test "links of the page text are numbered; <N>o for a link without address only says so":
    syncRead()
    let was = defaultView
    defaultView = rvAuto
    full = "A " & LinkOn & "alpha" & LinkOff & " and " & LinkOn & "mail" & LinkOff & " and more words here"
    loadedPageLinks = @["https://a.example/", ""]
    buildReadLines(60)
    check readWrapped.anyIt("alpha[1]" in plainText(it.text))
    check readWrapped.allIt("mail[" notin plainText(it.text))
    let row = readWrapped.mapIt(plainText(it.text)).find("A alpha[1] and mail and more words here")
    check row >= 0
    check linkAt(row, 2) == 1 and linkAt(row, 6) == 1     # on "alpha"
    check linkAt(row, 0) == 0 and linkAt(row, 7) == 0     # "A", the label
    check linkAt(row, 16) == 0                            # "mail" has no address
    check linkAt(row, 99) == 0 and linkAt(-1, 2) == 0
    layoutReadX = 100; layoutTopY = 0; layoutReadRows = 20; readFirstVisibleLine = 0   # hand cursor: same hit test as the click
    let lineY = layoutTopY + rh * 1.5 + float32(row) * rh + 1
    proc cellX(col: int): float32 =
      ## A point just inside the left edge of a cell of READ.
      ## Input:  col: the column
      ## Output: x in the window
      layoutReadX + 1 + cw + float32(col) * cw + 1
    check appOverTitle(cellX(2), lineY)                   # on "alpha"
    check not appOverTitle(cellX(0), lineY)               # "A"
    check not appOverTitle(cellX(16), lineY)              # "mail" has no address
    appMouseMove(cellX(2), lineY)                         # its address goes to the status line
    check hoverLink == 1
    appMouseMove(cellX(0), lineY)
    check hoverLink == 0
    appMouseMove(cellX(2), lineY); appMouseLeave()
    check hoverLink == 0
    layoutReadRows = 0
    keys "2o"
    check statusMessage == "no link 2"
    keys "7o"
    check statusMessage == "no link 7"
    full = LinkOn & "one two three four five" & LinkOff & " end"   # a link wrapped over three lines
    loadedPageLinks = @["https://a.example/"]
    buildReadLines(12)
    let first = readWrapped.mapIt(plainText(it.text)).find("one two")
    check first >= 0
    check linkAt(first, 0) == 1 and linkAt(first + 1, 3) == 1 and linkAt(first + 2, 1) == 1
    check linkAt(first + 2, 10) == 0                      # " end"
    full = "see https://b.example/x. and " & LinkOn & "alpha" & LinkOff & "\n" & ImageMarker & "https://c.example/p.jpg"
    loadedPageLinks = @["https://a.example/"]
    buildReadLines(60)
    let bare = readWrapped.mapIt(plainText(it.text)).find("see https://b.example/x[1]. and alpha[2]")
    check bare >= 0
    check linkAt(bare, 4) == 1 and linkAt(bare, 22) == 1 and linkAt(bare, 33) == 2
    check linkAt(bare, 0) == 0 and linkAt(bare, 26) == 0   # "see", "."
    check shownLinks == @["https://b.example/x", "https://a.example/"]   # the picture address is no link
    full = ""
    loadedPageLinks = @[]
    defaultView = was

  test "a bare address in the feed text is a link":
    syncRead()
    let was = (defaultView, body.text)
    defaultView = rvFeed
    body.text = "more at https://d.example/a?b=1, really"
    buildReadLines(60)
    check readWrapped.anyIt("https://d.example/a?b=1[1], really" in plainText(it.text))
    check shownLinks == @["https://d.example/a?b=1"]
    (defaultView, body.text) = was

  test "dragging in READ marks text, Ctrl-c copies it with the paragraph's lines joined":
    syncRead()
    let was = defaultView
    defaultView = rvAuto
    full = "one two three four five six"
    buildReadLines(12)
    let first = readWrapped.mapIt(plainText(it.text)).find("one two")
    check first >= 0 and readWrapped[first + 1].joins
    layoutReadX = 100; layoutTopY = 0; layoutReadRows = 20; readFirstVisibleLine = 0
    proc gapX(col: int): float32 =
      ## A point just right of the gap before a cell of READ.
      ## Input:  col: the column
      ## Output: x in the window
      layoutReadX + 1 + cw + float32(col) * cw + 1
    proc rowY(row: int): float32 =
      ## A point in a line of READ.
      ## Input:  row: the line counted from the first one shown
      ## Output: y in the window
      layoutTopY + rh * 1.5 + float32(row) * rh + 1
    appClick(gapX(4), rowY(first), false)
    check dragging == 6 and focus == pRead
    appMouseMove(gapX(5), rowY(first + 1))
    appMouseUp()
    check markedText() == "two three"
    check ctrlLetter('C') and statusMessage == "text copied" and fromClipboard() == "two three"
    appClick(gapX(2), rowY(first), false)                 # a click without dragging: no mark, Ctrl-c copies the link
    appMouseUp()
    check markedText() == ""
    layoutReadRows = 0
    full = ""
    defaultView = was

  test "the READ text is wrapped with its header lines":
    syncRead()
    buildReadLines(40)
    check readWrapped[0].text == "blueberry muffin" and readWrapped[0].bold
    check not readWrapped.anyIt(it.key == "SRC")
    check readWrapped.anyIt(it.key == "READ" and "4 words" in it.text)
    check readWrapped[^2].text == "one two three four"

suite "app: hiding what is read":
  setup:
    reset()
    hideEmpty = true
    reloadCounts()

  proc labels(): seq[string] =
    ## The rows of SOURCES.
    ## Input:  none (nav)
    ## Output: their labels in order
    nav.mapIt(it.label)

  test "feeds without unread headlines disappear, e brings them back":
    testDb.exec("UPDATE story SET read = 1 WHERE feed_id = " & $feedA)
    reloadCounts()
    check "Alpha" notin labels() and "Beta" in labels()
    keys "e"
    check not hideEmpty and "Alpha" in labels()
    keys "e"
    check "Alpha" notin labels()

  test "the selected feed stays visible while it has nothing unread":
    hideEmpty = false
    reloadCounts()
    selectedNavIndex = labels().find("Alpha")
    testDb.exec("UPDATE story SET read = 1 WHERE feed_id = " & $feedA)
    hideEmpty = true
    reloadCounts()
    check nav[selectedNavIndex].label == "Alpha"
    selectedNavIndex = 0
    reloadCounts()
    check "Alpha" notin labels()

  test "a feed marked read with r disappears once another source is chosen":
    selectedNavIndex = labels().find("Alpha")
    rebuildView(0)
    focus = pSources
    keys "R"
    check "Alpha" in labels()
    keys "k"
    check "Alpha" notin labels() and nav[selectedNavIndex].label == "» READ LATER"

  test "a folder without unread feeds disappears with its feeds":
    let folder = testDb.addFolder("News")
    try:
      testDb.exec("UPDATE feed SET folder_id = " & $folder & " WHERE id = " & $feedA)
      reloadCounts()
      check "News" in labels() and "Alpha" in labels()
      testDb.exec("UPDATE story SET read = 1 WHERE feed_id = " & $feedA)
      reloadCounts()
      check "News" notin labels() and "Alpha" notin labels() and "Beta" in labels()
    finally:
      testDb.deleteFolder(folder)          # its feeds fall back to the top level
      reloadCounts()

  test "z closes the folder of the selection, Z closes / opens all":
    let folder = testDb.addFolder("News")
    try:
      testDb.exec("UPDATE feed SET folder_id = " & $folder & " WHERE id = " & $feedA)
      reloadCounts()
      focus = pSources
      selectedNavIndex = nav.mapIt(it.label).find("Alpha")       # a feed: z closes its folder and selects it
      keys "z"
      check "Alpha" notin labels() and nav[selectedNavIndex].label == "News" and nav[selectedNavIndex].folded and collapsed.len == 1
      keys "z"
      check "Alpha" in labels() and not nav[selectedNavIndex].folded and collapsed.len == 0
      keys "Z"
      check "Alpha" notin labels() and "Beta" in labels() and folder in collapsed and ErrorsFoldId in collapsed   # Z folds ⚠ ERRORS too
      keys "Z"
      check "Alpha" in labels() and collapsed.len == 0
    finally:
      collapsed.clear()
      testDb.deleteFolder(folder)
      reloadCounts()

  test "read headlines stay in the unread-only list until another feed is chosen":
    unreadOnly = true
    rebuildView(0)
    check view.len == 5
    keys "r"                                       # newest read
    let readId = view[0].id
    rebuildView()                                  # as after new stories or a sort change
    check view.len == 5 and view[0].id == readId and view[0].read
    keys "tttt"                                # sorting keeps it too
    check view.len == 5 and view[0].id == readId
    keys "J"; keys "K"                             # another source and back: now it is gone
    check view.len == 4 and view.allIt(it.id != readId)

  test "leaving the headlines column marks the selected headline read":
    keys "h"
    check focus == pSources and view[0].read and nav[0].unread == 4

  test "the last headline counts as read when its column is left":
    keys "G"
    keys "h"
    check view[4].read

  test "moving to another headline marks the one left read":
    keys "j"
    check view[0].read and nav[0].unread == 4

  test "r marks a whole feed read and keeps the feed selected":
    selectedNavIndex = labels().find("Beta")
    rebuildView(0)
    keys "R"
    check nav[selectedNavIndex].label == "Beta" and nav[selectedNavIndex].unread == 0 and view.allIt(it.read)
    check testDb.stories(feedId = feedB, unreadOnly = true).len == 0
    check testDb.stories(feedId = feedA, unreadOnly = true).len == 3   # other feeds untouched

  test "r keeps the headlines listed until the headlines column is left":
    unreadOnly = true
    selectedNavIndex = labels().find("Beta")
    rebuildView(0)
    focus = pStories
    let n = view.len
    keys "R"
    check view.len == n and n > 0 and view.allIt(it.read)
    setFocus(pRead)
    check view.len == 0

  test "3r on ALL marks only what is older than 3 days read":
    testDb.exec("UPDATE story SET published = " & $nowUnix() & " WHERE title = 'cherry tart'")
    defer: testDb.exec("UPDATE story SET published = 1002 WHERE title = 'cherry tart'")
    check nav[selectedNavIndex].kind == nkAll
    keys "3R"
    check statusMessage == "marked read: older than 3 days"
    check testDb.stories(unreadOnly = true).mapIt(it.title) == @["cherry tart"] and nav[0].unread == 1
    testDb.exec("UPDATE story SET read = 0")
    keys ":3r"; appChar(13)                                   # the same as a command
    check statusMessage == "marked read: older than 3 days" and testDb.stories(unreadOnly = true).len == 1

suite "app: vim keys":
  setup: reset()

  proc unread(): int =
    ## The unread headlines listed.
    ## Input:  none (view)
    ## Output: their number
    view.countIt(not it.read)

  test "3m marks three in one undo step":
    let all = unread()
    keys "3r"
    check unread() == all - 3 and undoLog.len == 1
    check restoreEntry(undoLog[0]) == ""
    rebuildView()
    check unread() == all

  test "V: moving marks nothing, m takes exactly the range":
    let all = unread()
    keys "Vjj"
    check unread() == all and markedStories() == 0 .. 2
    keys "r"
    check storyMarkId == 0 and unread() == all - 3 and view[3].read == false
    keys "Vkkr"                                       # all read: back to unread
    check unread() == all

  test "V with s and x, each undone at once; Esc ends":
    keys "Vjs"
    check view[0].starred and view[1].starred and not view[2].starred and undoLog.len == 1
    check restoreEntry(undoLog[^1]) == ""
    rebuildView()
    check view.countIt(it.starred) == 0
    keys "Vjx"
    check view.countIt(it.later > 0) == 2
    check restoreEntry(undoLog[^1]) == ""
    rebuildView()
    check view.countIt(it.later > 0) == 0
    keys "V"
    check appKey(kEsc, '\0') and storyMarkId == 0

  test "V ends when the pane or the source changes":
    keys "Vh"
    check storyMarkId == 0
    keys "lVJ"
    check storyMarkId == 0

  test "Ctrl-o / Ctrl-i go through the sources worked in":
    keys "j"                                          # ALL
    keys ":go Alpha\r"
    keys ":go Beta\r"
    let beta = selectedNavIndex
    check ctrlLetter('O') and nav[selectedNavIndex].label == "Alpha"
    check ctrlLetter('O') and nav[selectedNavIndex].kind == nkAll
    check ctrlLetter('O') and statusMessage == "no older source"
    check ctrlLetter('I') and ctrlLetter('I') and selectedNavIndex == beta

  test "H M L take the headlines on screen":
    let oldRh = rh
    defer: rh = oldRh
    rh = 20                                           # no font in the tests
    layoutListHeight = rh * 3
    layoutListRows = 3
    keys "L"; check selectedStoryIndex == 2
    keys "M"; check selectedStoryIndex == 1
    keys "H"; check selectedStoryIndex == 0

  test "Ctrl-e / Ctrl-y scroll READ, the list keeps the focus":
    readWrapped = newSeq[RLine](20); layoutReadRows = 5
    readFirstVisibleLine = 0
    check ctrlLetter('E', 3) and readFirstVisibleLine == 3
    check ctrlLetter('Y') and readFirstVisibleLine == 2 and focus == pStories

  test "Up recalls entered lines that start with the typed one; Ctrl-w / Ctrl-u":
    keys ":go Alpha\r:go Beta\r:"
    check appKey(kUp, '\0') and commandText == "go Beta"
    check appKey(kUp, '\0') and commandText == "go Alpha"
    check appKey(kDown, '\0') and commandText == "go Beta"
    check appKey(kDown, '\0') and commandText == ""
    keys "go A"
    check appKey(kUp, '\0') and commandText == "go Alpha"
    appChar(23); check commandText == "go "
    appChar(21); check commandText == "" and mode == mCmd

suite "app: :settings <name> [value]":
  setup: reset()

  proc saved(): JsonNode =
    ## settings.json as it is now.
    ## Input:  none (prefsPath)
    ## Output: the parsed file
    parseJson(readFile(prefsPath))

  test "switches and numbers are set and saved":
    for (name, key) in [("wrap", "wrapHeadlines"), ("bars", "feedBars"), ("rank", "rankFeeds"), ("markabove", "markAboveRead"),
                        ("errors", "showErrors"), ("images", "imagesAll"), ("mouse", "mouseMode")]:
      for value in [true, false]:
        runCmd("settings " & name & (if value: " on" else: " off"))
        check saved()[key].getBool == value
    runCmd("settings errors on")
    for (name, key, value) in [("navcols", "navCols", 40), ("readpct", "readPct", 60), ("workers", "fetchWorkers", 4),
                               ("featured", "featuredCount", 3)]:
      let old = saved()[key].getInt
      runCmd("settings " & name & " " & $value)
      check saved()[key].getInt == value and statusMessage == name & " " & $value
      runCmd("settings " & name & " " & $old)

  test "language: at once in messages and SOURCES, saved, :go takes both names":
    langDir = currentSourcePath.parentDir.parentDir / "lang"
    registerTextDomain("feedmatrix", langDir)
    runCmd("settings language DE")
    check saved()["language"].getStr == "de" and statusMessage == "language de"
    check nav[0].label == "ALLE" and nav[2].label == "» SPÄTER LESEN"
    runCmd("zzz"); check statusMessage == "unbekannter Befehl: zzz"
    runCmd("go später lesen"); check nav[selectedNavIndex].kind == nkLater
    runCmd("go starred"); check nav[selectedNavIndex].kind == nkStar
    runCmd("go ALLE"); check nav[selectedNavIndex].kind == nkAll
    deleteCmd("Beta")
    check statusMessage.startsWith("Feed Beta und seine 2 Artikel löschen?")
    confirmDelete(false)
    runCmd("settings language xx"); check "(:language auto|en|de)" in statusMessage and languageName == "de"
    runCmd("settings language en")
    check nav[0].label == "ALL" and saved()["language"].getStr == "en"

  test ":language: Tab lists the languages, Enter takes one, Enter again switches":
    runCmd("language"); check "(:language auto|en|de)" in statusMessage
    for typed in [":language", ":language "]:
      keys typed; appChar(9)
      check picker.mapIt(it.title) == @["auto", "en", "de"]
      discard appKey(kEsc, '\0'); appChar(27)
      check picker.len == 0 and mode == mCmd
      appChar(27)
    keys ":lang"; appChar(9); check commandText == "language"
    appChar(9); keys "jj"; appChar(13)
    check commandText == "language de " and languageName == "en"
    appChar(13)
    check languageName == "de" and saved()["language"].getStr == "de" and mode == mNormal
    runCmd("language en"); check nav[0].label == "ALL"

  test "words go to their setting":
    let (theme, view) = (themeName, defaultView)     # font and layout need Direct2D, not there in the tests
    runCmd("settings blindsearch FAST"); check saved()["blindSearch"].getStr == "fast"
    runCmd("settings theme teal-dark"); check themeName == "teal-dark"
    runCmd("settings view text"); check $defaultView == "text"
    runCmd("settings blindsearch standard")
    runCmd("settings theme " & theme); runCmd("settings view " & $view)

  test "no value only shows, a bad value or name changes nothing":
    let before = readFile(prefsPath)
    for line in ["wrap", "navcols", "blindsearch", "images", "wrap maybe", "navcols 7", "workers x", "blindsearch no", "nonsense 1"]:
      runCmd("settings " & line)
      check statusMessage.len > 0 and readFile(prefsPath) == before
    check "unknown setting" in statusMessage

suite "app: commands":
  setup: reset()

  test "unknown and empty commands":
    keys ":zzz"; appChar(13)
    check statusMessage == "unknown command: zzz" and mode == mNormal
    keys ":"; appChar(13)
    check mode == mNormal

  test ":ren renames the selected feed, or the named one":
    proc select(label: string) =
      ## Selects a feed's row in SOURCES.
      ## Input:  label: the feed's title
      ## Output: selectedNavIndex
      for i, row in nav:
        if row.kind == nkFeed and row.label == label: selectedNavIndex = i
    proc has(label: string): bool =
      ## SOURCES lists a feed.
      ## Input:  label: the feed's title
      ## Output: true: it does
      nav.anyIt(it.kind == nkFeed and it.label == label)
    select "Beta"
    keys ":ren Gamma Ray"; appChar(13)                        # no feed "Gamma": the whole text is the new name
    check has("Gamma Ray") and not has("Beta")
    keys ":ren gamma ray Beta"; appChar(13)                   # old name given, case ignored
    check has("Beta") and not has("Gamma Ray") and "renamed" in statusMessage
    keys ":ren Alpha Apfel"; appChar(13)
    check has("Apfel") and not has("Alpha")
    keys ":ren Apfel Alpha"; appChar(13)
    check has("Alpha")
    selectedNavIndex = 0                                      # ALL: nothing to rename
    keys ":ren Zeta"; appChar(13)
    check "select a feed" in statusMessage and not has("Zeta")
    keys ":ren"; appChar(13)
    check "usage" in statusMessage

  test "Tab completes a feed name in :ren":
    keys ":ren Alp"; appChar(9)
    check commandText == "ren Alpha"
    appChar(27)

  test "Tab on a name fitting several opens a choice; Enter fills it in, Esc goes back":
    let mike = testDb.addFeed("https://news1.example/rss", "Meldungen")
    let other = testDb.addFeed("https://news2.example/rss", "Aktuelle Meldungen")
    reloadCounts()
    keys ":ren Meldungen"; appChar(9)
    check picker.mapIt(it.title) == @["Meldungen", "Aktuelle Meldungen"] and pickerFill == "ren " and mode == mCmd
    discard appKey(kEsc, '\0'); appChar(27)                    # as Windows sends it: the key, then its character
    check picker.len == 0 and mode == mCmd and commandText == "ren Meldungen"
    appChar(9); keys "j"; keys "k"
    check appKey(kEnter, '\0') == false                       # Enter comes as its character
    appChar(13)
    check picker.len == 0 and mode == mCmd and commandText == "ren Meldungen "
    keys "Bundeskanzler"; appChar(13)
    check feedList.anyIt(it.id == mike and it.title == "Bundeskanzler") and feedList.anyIt(it.id == other and it.title == "Aktuelle Meldungen")
    testDb.exec("DELETE FROM feed WHERE id IN (" & $mike & ", " & $other & ")")
    reloadCounts()

  test ":del <name> asks about that feed":
    keys ":del beta"; appChar(13)
    check deleting.kind == nkFeed and deleting.label == "Beta"
    keys "n"
    keys ":del nope"; appChar(13)
    check statusMessage == "no feed named nope"

  test ":del with several feeds of that name lists them with folder and address, the chosen one is deleted":
    reset()
    hideEmpty = true
    const urls = ["https://twin.example/a.xml", "https://twin.example/b.xml"]   # nothing unread: hidden in SOURCES
    let folder = testDb.addFolder("TwinFolder")
    discard testDb.addFeed(urls[0], "Twin")
    discard testDb.addFeed(urls[1], "twin", folder)
    reloadCounts()
    let selected = nav[selectedNavIndex].id
    keys ":del twin"; appChar(13)
    check pickerDel and picker.len == 2 and deleting.kind == nkAll
    check picker.anyIt(it.url == urls[0] and it.kind == "-") and picker.anyIt(it.url == urls[1] and it.kind == "TwinFolder")
    discard appKey(kEsc, '\0')
    check picker.len == 0 and not pickerDel and deleting.kind == nkAll and feedList.countIt(it.url in urls) == 2
    keys ":del twin"; appChar(13)
    pickerSel = picker.findIt(it.url == urls[1])
    check appKey(kEnter, '\0')
    appChar(13)                                               # Windows sends the Enter's character too: no answer
    check pickerMenu.len == 2 and pickerNote == urls[1]
    check appKey(kEnter, '\0') and picker.len == 0 and pickerNote == ""
    check feedList.anyIt(it.url == urls[0]) and not feedList.anyIt(it.url == urls[1]) and nav[selectedNavIndex].id == selected
    keys ":del twin"; appChar(13)                             # only one left: no list
    check picker.len == 0
    if deleting.kind != nkAll: keys "n"
    discard testDb.addFeed(urls[1], "twin", folder)
    hideEmpty = false
    reloadCounts()
    selectedNavIndex = nav.findIt(it.kind == nkFeed and it.url == urls[1])
    keys ":del"; appChar(13)                                  # the selected feed is preselected
    check picker.len == 2 and picker[pickerSel].url == urls[1]
    discard appKey(kEsc, '\0')
    selectedNavIndex = 0
    testDb.exec("DELETE FROM feed WHERE url LIKE 'https://twin.example/%'")
    testDb.exec("DELETE FROM folder WHERE id = " & $folder)
    reloadCounts()

  test "marking read keeps the counts equal to a full reload":
    selectedNavIndex = 0
    rebuildView(0)
    let before = nav.mapIt(it.unread)
    markRead(0, true)
    let incremental = (nav.mapIt(it.unread), feedList.mapIt(it.unread), folderList.mapIt(it.unread))
    check incremental[0] != before
    reloadCounts()
    check incremental == (nav.mapIt(it.unread), feedList.mapIt(it.unread), folderList.mapIt(it.unread))
    markRead(0, false)
    check nav.mapIt(it.unread) == before

  test ":stats needs a feed":
    selectedNavIndex = 0
    keys ":stats"; appChar(13)
    check statusMessage == "select a feed first"
    keys ":stats nope"; appChar(13)
    check statusMessage == "no feed named nope"

  test ":view default reports and sets the default view, unknown names are refused":
    keys ":view default"; appChar(13)
    check "default view: feed" in statusMessage
    keys ":view default story"; appChar(13)
    check defaultView == rvStory and parseJson(readFile(prefsPath))["readView"].getStr == "story"
    keys ":view default nope"; appChar(13)
    check "unknown view" in statusMessage and defaultView == rvStory
    defaultView = rvFeed
    savePrefs()

  test "v and :view set the story's feed's view, kept in the store and feeds.json; v goes round":
    selectedStoryIndex = 0
    let feedId = view[0].feedId
    check viewOf(feedId) == rvFeed                       # its own is unset: the default
    keys ":view text"; appChar(13)
    check viewOf(feedId) == rvText and "view text" in statusMessage
    check database.feedInfos().filterIt(it.id == feedId)[0].view == rvText
    check "\"view\": \"text\"" in readFile(feedsPath)
    keys "v"; check viewOf(feedId) == rvStory
    keys "v"; check viewOf(feedId) == rvAuto
    keys "v"; check viewOf(feedId) == rvFeed
    pressButton('v'); check viewOf(feedId) == rvText      # the View button goes round like v
    keys ":view nope"; appChar(13)
    check "unknown view" in statusMessage and viewOf(feedId) == rvText
    database.setFeedView(feedId, rvDefault); reloadCounts(); writeFeedsFile()

  test "the views: Feed never loads the page, Text shows the page without pictures, Story with them":
    let longFeed = "x".repeat(FeedFullChars) & "\nmore"
    check not wantsPage("short", rvFeed) and wantsPage(longFeed, rvText) and wantsPage(longFeed, rvStory)
    check wantsPage("short", rvAuto) and not wantsPage(longFeed, rvAuto)
    selectedStoryIndex = 0
    syncRead()
    let feedId = readRow.feedId
    const picture = "https://p.example/a.jpg"
    decoded[picture] = Pixels(width: 100, height: 50)
    full = "page words here\n" & ImageMarker & picture & "\nmore page words"
    proc shown(readView: ReadView): tuple[page, picture: bool] =
      ## What READ shows in a view.
      ## Input:  readView: the view
      ## Output: page: it is the page's text; picture: the picture is in it
      database.setFeedView(feedId, readView); reloadCounts()
      buildReadLines(60)
      (readContent() == full, readWrapped.anyIt(it.picture == picture))
    check shown(rvFeed) == (false, false)                # picturesOn is off for the feed
    check shown(rvText) == (true, false)
    check shown(rvStory) == (true, true)
    full = ""
    check shown(rvText).page == false                    # no page (e.g. HTTP 403): the feed text
    decoded.del picture
    database.setFeedView(feedId, rvDefault); reloadCounts()

  test ":reload (developer command) forgets the selected story's cached page; not in view Feed":
    selectedStoryIndex = 0
    check view.len > 0
    keys ":reload"; appChar(13)
    check "no page" in statusMessage
    defaultView = rvAuto
    let id = view[0].id
    database.storeText(id, "cached")
    keys ":reload"; appChar(13)
    check statusMessage == "reloading page" and not database.cachedText(id).found and readFor == 0
    defaultView = rvFeed

  test ":del asks first, any other key keeps the feed, y deletes it with its stories":
    var feedRow = -1
    for i, row in nav:
      if row.kind == nkFeed and row.label == "Beta": feedRow = i
    check feedRow > 0
    selectedNavIndex = feedRow
    keys ":del"; appChar(13)
    check deleting.kind == nkFeed and "delete feed Beta" in statusMessage
    keys "n"
    check deleting.kind == nkAll and statusMessage == "nothing deleted" and feedList.len == 2
    selectedNavIndex = feedRow
    keys ":del"; appChar(13)
    keys "y"
    check feedList.len == 1 and view.len == 3 and nav.allIt(it.label != "Beta")

  test "after deleting a feed the selection stays in its folder or in ERRORS":
    let box = testDb.addFolder("Gamma box")
    discard testDb.addFeed("https://g1.example/rss", "G1", box)
    discard testDb.addFeed("https://g2.example/rss", "G2", box)
    discard testDb.addFeed("https://g3.example/rss", "G3", box)
    let e1 = testDb.addFeed("https://e1.example/rss", "E1")
    let e2 = testDb.addFeed("https://e2.example/rss", "E2")
    testDb.exec("UPDATE feed SET error = 'HTTP 404' WHERE id IN (" & $e1 & ", " & $e2 & ")")
    collapsed.excl box; collapsed.excl ErrorsFoldId
    reloadCounts()
    proc deleteRow(label: string, inErrors = false) =
      ## Deletes a feed with :del and `y`.
      ## Input:  label: the feed's title; inErrors: take its row under ERRORS
      ## Output: the feed gone
      for i, row in nav:
        if row.kind == nkFeed and row.label == label and row.inErrors == inErrors: selectedNavIndex = i
      keys ":del"; appChar(13); keys "y"
    deleteRow "G2"
    check nav[selectedNavIndex].label == "G3"            # the next feed of the folder
    deleteRow "G3"
    check nav[selectedNavIndex].label == "G1"            # the last one: the one before
    deleteRow "G1"
    check nav[selectedNavIndex].kind == nkFolder and nav[selectedNavIndex].id == box   # the folder is empty: its row
    deleteRow("E1", inErrors = true)
    check nav[selectedNavIndex].label == "E2" and nav[selectedNavIndex].inErrors
    deleteRow("E2", inErrors = true)
    check nav[selectedNavIndex].kind != nkFeed
    testDb.exec("DELETE FROM folder WHERE id = " & $box)
    reloadCounts()

  test ":del on ALL asks to select a feed":
    keys ":del"; appChar(13)
    check deleting.kind == nkAll and "select a feed" in statusMessage

  test "list items wrap under their text, without blank lines between them":
    check listHang("1. x") == 3 and listHang("  " & Bullet & "x") == 4 and listHang(QuoteMark & "x") == 2
    check listHang("1999. no") == 0 and listHang("plain") == 0
    let saved = body
    body = StoryBody(title: "T", text: "intro\n\n1. one two three four five six\n\n2. seven")
    buildReadLines(12)
    let lines = readWrapped.mapIt(it.text)
    let at = lines.find("1. one two")
    check at > 0 and lines[at + 1 .. at + 3] == @["   three four", "   five six", "2. seven"]
    body = saved

  test "styled text wraps by its visible width and reopens open styles on the next line":
    let b = $BoldOn
    let i = $ItalicOn
    check wrapStyled("plain words only", 6) == @["plain", "words", "only"]
    check wrapStyled("aa " & b & "bbb cc" & $BoldOff & " dd", 6) == @["aa " & b & "bbb", b & "cc" & $BoldOff & " dd"]
    check wrapStyled(i & "x " & $ItalicOff & "y", 3) == @[i & "x " & $ItalicOff & "y"]   # marks take no column
    check wrapStyled(b & "abcdefg", 3) == @[b & "abc", b & "def", b & "g"]                # a long word is cut

  test "a heading is bright and bold, <pre> lines stay as they are and are cut, not wrapped":
    check wrapStyled("aa " & $CodeOn & "bbb cc" & $CodeOff, 6) == @["aa " & $CodeOn & "bbb", $CodeOn & "cc" & $CodeOff]
    let saved = body
    body = StoryBody(title: "T", text: $HeadingMark & "Head" & "\n\n" & PreMark & "if x:" & PreMark & "    a very long line\n\nend")
    buildReadLines(12)
    let rows = readWrapped
    let at = rows.mapIt(it.text).find("Head")
    check at > 0 and rows[at].bold and rows[at].color == colorBright
    check rows[at + 2].text == "  if x:" and rows[at + 3].text.startsWith("      a ver") and rows[at + 3].color == colorWarn
    check rows[at + 3].text.len <= 14             # cut to 12 columns (an ellipsis is 3 bytes)
    check rows[at + 4].text == "" and rows[at + 5].text == "end"
    body = saved

  test "Ctrl-V pastes the clipboard into the command line, on one line":
    toClipboard("https://x.example/feed\r\n")
    keys ":add "; appChar(22)
    check commandText == "add https://x.example/feed"
    appChar(27)
    check mode == mNormal

  test ":add checks the address before it searches":
    keys ":add"; appChar(13)
    check "usage" in statusMessage
    keys ":add mailto:x@y.z"; appChar(13)
    check statusMessage == "not a valid http(s) address"
    keys ":add https://a.example/rss/"; appChar(13)
    check statusMessage == "already subscribed: Alpha" and not seekBusy()
    keys ":add www.A.example/rss"; appChar(13)           # https:// put in front, www. and case do not count
    check statusMessage == "already subscribed: Alpha" and not seekBusy()

  test "the picker: j/k and arrows choose, Esc cancels, Enter adds the chosen feed into :add's folder":
    let before = feedList.len
    picker = @[FoundFeed(url: "https://c.example/rss", title: "Gamma", kind: "rss"),
               FoundFeed(url: "https://d.example/atom", linkTitle: "Delta link", kind: "atom")]
    pickerSite = "https://c.example"
    seekFolder = "Found"; seekInto = 0
    keys "j"; check pickerSel == 1
    keys "j"; check pickerSel == 1                       # clamped at the end
    discard appKey(kUp, '\0'); check pickerSel == 0
    discard appKey(kEsc, '\0')
    check picker.len == 0 and feedList.len == before
    picker = @[FoundFeed(url: "https://c.example/rss", title: "Gamma", kind: "rss"),
               FoundFeed(url: "https://d.example/atom", linkTitle: "Delta link", kind: "atom")]
    keys "j"
    check appKey(kEnter, '\0')
    check picker.len == 0 and feedList.len == before + 1 and statusMessage == "feed added: d.example"   # no feed title: the host
    check feedList.anyIt(it.url == "https://d.example/atom") and folderList.anyIt(it.name == "Found")
    seekFolder = ""

suite "app: settings.json and feeds.json":
  # The file events themselves (ReadDirectoryChangesW) are covered by the smoke test; here the reaction to the text.
  let original = readFile(feedsPath)
  let baseFeeds = parseJson(original)["feeds"].len        # what earlier suites left: they delete a feed
  let baseStories = testDb.stories().len

  proc restoreFeeds() =
    ## Puts the original feeds.json back and applies it.
    ## Input:  none (original)
    ## Output: the file, store and lists
    writeFile(feedsPath, original)
    reloadFeedsFile()

  test "both files exist after start: feeds from the store, settings with their defaults":
    check fileExists(feedsPath) and fileExists(prefsPath)
    check parseJson(readFile(feedsPath))["feeds"].len == baseFeeds
    check parseJson(readFile(prefsPath))["readView"].kind == JString

  test "an edited feeds.json adds a feed in a new folder, and the lists follow":
    reset()
    var root = parseJson(readFile(feedsPath))
    root["feeds"].add %*{"url": "https://new.example/rss", "title": "Newcomer", "folder": ["Fresh"]}
    writeFile(feedsPath, root.pretty())
    reloadFeedsFile()
    check "1 added" in statusMessage
    check feedList.len == baseFeeds + 1 and nav.anyIt(it.kind == nkFolder and it.label == "Fresh") and nav.anyIt(it.kind == nkFeed and it.label == "Newcomer")
    restoreFeeds()
    check "1 removed" in statusMessage and feedList.len == baseFeeds and nav.allIt(it.label != "Fresh")
    check view.len == baseStories                                  # the other feeds kept their stories

  test "our own write, or an unchanged file, is not applied again":
    reset()
    writeFeedsFile()
    statusMessage = ""
    reloadFeedsFile()
    check statusMessage == ""

  test "a broken or emptied file changes nothing and says so":
    reset()
    for text in ["{", "", """{"feeds": []}"""]:
      writeFile(feedsPath, text)
      reloadFeedsFile()
      check "not applied" in statusMessage and feedList.len == baseFeeds and view.len == baseStories
      statusMessage = ""
    restoreFeeds()

  test "feeds.json edited while closed wins once over the daemon's stale list":
    reset()
    const gone = "https://gone.example/rss"
    var root = parseJson(original)
    root["feeds"].add %*{"url": gone, "title": "Gone"}
    writeFile(feedsPath, root.pretty())
    reloadFeedsFile()                             # the feed was known, then the file lost it while FeedMatrix was closed
    writeFile(feedsPath, original)
    reloadFeedsFile(startup = true)
    check feedsFileWins and database.feedInfos().allIt(it.url != gone)
    daemonFeedsArrived(@[feedbackend.FeedEntry(url: gone, name: "Gone", enabled: true)])   # the daemon still holds it
    check not feedsFileWins and database.feedInfos().allIt(it.url != gone) and database.feedInfos().len == baseFeeds
    feedsSeen = ""
    reloadFeedsFile(startup = true)               # an unchanged file at start: the daemon's list is adopted as before
    check not feedsFileWins

  test "a change made in the app is written to feeds.json":
    reset()
    keys ":folder Zed"; appChar(13)
    check "Zed" in readFile(feedsPath) and readFile(feedsPath) == feedsSeen
    restoreFeeds()                                       # the file says no Zed: it goes again
    check nav.allIt(it.label != "Zed")

  test "settings.json: the default view follows the file, a broken file is ignored":
    reset()
    check defaultView == rvFeed                          # set at the top of this file
    var root = parseJson(readFile(prefsPath))
    root["readView"] = %"text"
    writeFile(prefsPath, root.pretty())
    readFor = 5
    reloadPrefsFile()
    check defaultView == rvText and readFor == 0
    writeFile(prefsPath, "{ nope")
    reloadPrefsFile()
    check defaultView == rvText and "not valid JSON" in statusMessage
    defaultView = rvFeed
    savePrefs()                                          # the app writes the file again, the typo copy stays
    check parseJson(readFile(prefsPath))["readView"].getStr == "feed" and fileExists(prefsPath & ".bad")

  test "settings.json: our own save is not read back as a change":
    reset()
    savePrefs()
    readFor = 5
    reloadPrefsFile()
    check readFor == 5

suite "app: helpers":
  test "daemonTime reads the daemon's UTC time, anything else is 0":
    check daemonTime("1970-01-01T00:01:40Z") == 100
    check daemonTime("2026-11-21T17:09:58Z") == 1795280998   # 18:09:58 in Berlin
    check daemonTime("") == 0 and daemonTime("yesterday") == 0

  test "countFetchedSince counts the feeds fetched after the mark and finds the newest time":
    let infos = @[feedbackend.FeedInfo(hasState: true, lastFetch: "2026-11-21T17:09:58Z"),
                  feedbackend.FeedInfo(hasState: true, lastFetch: "2026-11-21T17:10:30Z"),
                  feedbackend.FeedInfo(hasState: true, lastFetch: "2026-11-21T16:00:00Z"),
                  feedbackend.FeedInfo(hasState: true, lastFetch: ""),
                  feedbackend.FeedInfo(hasState: false, lastFetch: "2026-11-21T18:00:00Z")]
    check countFetchedSince(infos, "2026-11-21T17:09:58Z") == (1, "2026-11-21T17:10:30Z")
    check countFetchedSince(@[], "2026-11-21T17:09:58Z") == (0, "2026-11-21T17:09:58Z")

  test "wrapped headlines: two lines only where the title is too long":
    reset()
    let oldRh = rh
    rh = 20                                                # no font in the tests: rh is 0
    wrapHeadlines = true; layoutTitleChars = 11; layoutListHeight = rh * 3; layoutListRows = 3
    check view.len >= 3 and view.anyIt(it.title.len > 11) and view.anyIt(it.title.len <= 11)
    var top = 0'f32
    for p in 0 ..< view.len:
      check storyH(p) == (if view[p].title.len > 11: rh * 2 else: rh)
      check rowAt(top) == p and rowAt(top + storyH(p) - 1) == p   # first and last pixel of the row
      top += storyH(p)
    selectedStoryIndex = view.high
    ensureVisible()
    var shown = 0'f32
    for p in firstVisibleStoryIndex .. selectedStoryIndex: shown += storyH(p)
    check shown <= layoutListHeight and shown + storyH(firstVisibleStoryIndex - 1) > layoutListHeight   # the selection fits, one more row would not
    selectedStoryIndex = 0
    ensureVisible()
    check firstVisibleStoryIndex == 0
    wrapHeadlines = false; layoutTitleChars = 0; layoutListHeight = 0; layoutListRows = 0
    rh = oldRh

  test "the selected source is restored at the next start":
    reset()
    keys("J"); keys("J")                                   # ALL -> STARRED -> first feed
    let row = nav[selectedNavIndex]
    check row.kind != nkAll
    appShutdown()
    check lastSource == sourceKey(row) and readFile(prefsPath).contains("\"lastSource\": \"" & sourceKey(row))
    nav = @[]                                              # as at start
    reloadCounts()
    check nav[selectedNavIndex].kind == row.kind and nav[selectedNavIndex].id == row.id
    check parseSourceKey("feed:x") == (nkAll, 0'i64) and parseSourceKey("starred") == (nkStar, 0'i64) and
          parseSourceKey("later") == (nkLater, 0'i64)
    lastSource = "all"

  test "the headline order is restored at the next start":
    reset()
    sortBy(scSource); sortBy(scSource)                     # source, reversed
    check readFile(prefsPath).contains("\"sort\": \"-source\"")
    sortCol = scNone; sortRev = false
    loadPrefs()
    check sortCol == scSource and sortRev
    sortByTime()
    loadPrefs()
    check sortCol == scNone and not sortRev

  test "ageStr":
    check ageStr(0) == "now" and ageStr(59) == "now" and ageStr(60) == "1m" and ageStr(3600) == "1h"
    check ageStr(86400) == "1d" and ageStr(86400 * 14) == "2w"
    check ageStr(86400 * 364) == "52w" and ageStr(86400 * 371) == "1y" and ageStr(86400 * 548) == "1.5y" and ageStr(86400 * 750) == "2y"
  test "ageHeat is the first stop for new, the last one for old stories":
    check ageHeat(0) == col(activePalette.heat[0]) and ageHeat(10_000_000) == col(activePalette.heat[^1])
  test "feedColor is stable per name and differs between names":
    check feedColor("Alpha") == feedColor("Alpha") and feedColor("Alpha") != feedColor("Beta")
  test "the SOURCE column only where stories of several feeds are listed":
    reset()
    check showSource() and titleCol() == 20                     # ALL
    var feedRow = 0
    for i, row in nav:
      if row.kind == nkFeed: feedRow = i
    selectedNavIndex = feedRow
    check not showSource() and titleCol() == 8                  # one feed
    query = "ap"
    check showSource()                                           # a search spans all feeds
    query = ""
    cw = 10
    check headerCol(cw * 12) == scTitle and headerCol(cw * 5) == scAge and headerCol(cw) == scNone
    selectedNavIndex = 1
    check showSource() and headerCol(cw * 12) == scSource        # STARRED
    reset()

  test "the READ pane has no LINK line":
    reset()
    syncRead()
    buildReadLines(40)
    check readWrapped.allIt(it.key != "LINK")

proc addTestFeed(url, title: string, count: int): int64 =
  ## Adds a feed with stories to the store.
  ## Input:  url, title: the feed; count: how many stories
  ## Output: the feed's id
  result = testDb.addFeed(url, title)
  for i in 1 .. count:
    testDb.exec("INSERT INTO story (feed_id, guid_key, title, published, text) VALUES (" & $result & ", '" & title & $i & "', '" & title &
                " story " & $i & "', " & $(5000 + i) & ", 'text')")
  reloadCounts()

proc deleteFeedByName(name: string) =
  ## Deletes a feed as the answer `y` does.
  ## Input:  name: the feed's title
  ## Output: the feed gone
  for row in nav:
    if row.kind == nkFeed and row.label == name: deleting = row
  confirmDelete(true)

proc undoNewest(): string =
  ## Ctrl-z, Enter on the newest entry; the status line afterwards.
  ## Input:  none (undoLog)
  ## Output: the text of the status line
  check ctrlLetter('Z')
  check undoOpen
  check appKey(kEnter, '\0')
  statusMessage

suite "app: undo":
  test "read later: leaving a story in ALL keeps it, reading it in READ LATER takes it off, undo puts it back":
    reset()
    keys "x"; keys "j"                            # marked, then left in ALL: not read yet as far as the list goes
    check later == 1 and view[0].read
    keys "X"; check view.len == 1
    keys "h"                                      # left in its own view: read (it was read already)
    check later == 0 and view.len == 1 and view[0].later == 0   # the row stays until the view is built again
    keys "X"; keys "X"; check view.len == 0       # off the list
    check undoNewest().startsWith("undone")
    reloadCounts(); check later == 1

  test "m is taken back from the Ctrl-z list, the counts equal a full reload":
    reset()
    let before = nav.mapIt(it.unread)
    keys "r"
    check view[0].read and undoLog.len == 1 and "marked read" in undoLog[0].label
    check undoNewest().startsWith("undone")
    check not undoOpen and undoLog.len == 0 and view.allIt(not it.read)
    check nav.mapIt(it.unread) == before

  test ":read and r are one entry each and come back whole":
    reset()
    keys ":read"; appChar(13)
    check view.allIt(it.read) and undoLog.len == 1
    discard undoNewest()
    check view.allIt(not it.read)
    for i, row in nav:
      if row.kind == nkFeed and row.label == "Alpha": selectedNavIndex = i
    rebuildView(0)
    keys "R"
    check undoLog.len == 1 and undoLog[0].ids.len == 3
    discard undoNewest()
    check testDb.stories().allIt(not it.read)
    reset()
    keys "R"                                     # ALL: every feed
    check undoLog.len == 1 and undoLog[0].ids.len == testDb.stories().len
    discard undoNewest()
    check testDb.stories().allIt(not it.read)

  test "markAboveRead: a click marks the headlines above read in one undo step, keys and the option off do not":
    reset()
    check view.len >= 3 and selectedStoryIndex == 0
    selectStory(2, mouse = true)                  # option off: only the left headline 0
    check view[0].read and not view[1].read
    reset()
    markAboveRead = true
    selectStory(2)                                # keys: no marking above (0 is read as the left one)
    check not view[1].read and undoLog.len == 0
    reset()
    selectStory(2, mouse = true)                  # 0 left (read), 1 passed over
    check view[1].read and not view[2].read and undoLog.len == 1 and undoLog[0].ids == @[view[1].id]
    check "above read" in statusMessage
    let counts = nav.mapIt(it.unread)
    reloadCounts(); check nav.mapIt(it.unread) == counts
    check undoNewest().startsWith("undone")
    check not view[1].read
    markAboveRead = false

  test "only the chosen change is undone, the newer ones stay":
    reset()
    keys "r"
    selectedStoryIndex = 1
    keys "s"
    check undoLog.len == 2
    check ctrlLetter('Z')
    check appKey(kDown, '\0')            # the older one: the read mark
    check appKey(kEnter, '\0')
    check undoLog.len == 1 and undoLog[0].kind == ukStar
    check testDb.stories().filterIt(it.read).len == 0 and testDb.stories().filterIt(it.starred).len == 1

  test "the list moves with j k and arrows and closes with Esc and q":
    reset()
    keys "r"
    selectedStoryIndex = 1
    keys "r"
    check ctrlLetter('Z') and undoSel == 0
    keys "j"
    check undoSel == 1
    keys "j"
    check undoSel == 1
    check appKey(kUp, '\0') and undoSel == 0
    check appKey(kEsc, '\0') and not undoOpen
    check ctrlLetter('Z')
    keys "q"
    check not undoOpen and undoLog.len == 2

  test "Ctrl-z with nothing to undo says so":
    reset()
    check ctrlLetter('Z') and not undoOpen and statusMessage == "nothing to undo"

  test "rename, add and delete of a feed come back with their stories, read marks and stars":
    reset()
    let gamma = addTestFeed("https://g.example/rss", "Gamma", 3)
    var gammaStories = testDb.stories(feedId = gamma)
    testDb.setRead(gammaStories[0].id)
    testDb.toggleStar(gammaStories[1].id)
    gammaStories = testDb.stories(feedId = gamma)
    renameFeed(gamma, "Gamma2")
    check feedList.anyIt(it.title == "Gamma2")
    check undoNewest().startsWith("undone")
    check feedList.anyIt(it.title == "Gamma") and not feedList.anyIt(it.title == "Gamma2")
    deleteFeedByName("Gamma")
    check not feedList.anyIt(it.id == gamma) and storyCount(gamma) == 0
    check undoLog[^1].kind == ukDelFeed and not undoLog[^1].lost
    check undoNewest().startsWith("undone")
    check feedList.anyIt(it.id == gamma and it.title == "Gamma") and storyCount(gamma) == 3
    let back = testDb.stories(feedId = gamma)
    check back.mapIt((it.id, it.read, it.starred)).sorted == gammaStories.mapIt((it.id, it.read, it.starred)).sorted
    check testDb.searchStories("Gamma story").len == 3       # the full-text index follows
    check readFile(feedsPath) == feedsSeen
    testDb.exec("DELETE FROM feed WHERE id = " & $gamma)
    reloadCounts()

  test "a feed added by :add and a folder added by :folder are removed again":
    reset()
    addCheckedFeed("https://h.example/rss", "Hotel")
    check feedList.anyIt(it.title == "Hotel")
    check undoLog[^1].kind == ukAddFeed
    discard undoNewest()
    check not feedList.anyIt(it.title == "Hotel")
    reset()
    runCmd("folder Fresh")
    check folderList.anyIt(it.name == "Fresh")
    discard undoNewest()
    check not folderList.anyIt(it.name == "Fresh")

  test "a failed feed takes a found address and leaves ERRORS at once":
    reset()
    let feed = testDb.addFeed("https://old.example/rss", "Oscar")
    check testDb.setFeedErrors([("https://old.example/rss", "HTTP 404", 0'i64)])
    reloadCounts()
    check feedList.anyIt(it.id == feed and it.error.len > 0)
    check replaceFeedUrl("https://old.example/rss", "https://old.example/feed.xml")
    check feedList.anyIt(it.id == feed and it.url == "https://old.example/feed.xml" and it.error.len == 0 and it.title == "Oscar")
    check not replaceFeedUrl("https://gone.example/rss", "https://x.example/rss")
    testDb.exec("DELETE FROM feed WHERE id = " & $feed)
    reloadCounts()

  test "a feed chosen in the picker after Find feed replaces the failed one, no new feed":
    reset()
    let feed = testDb.addFeed("https://old.example/rss", "Oscar")
    check testDb.setFeedErrors([("https://old.example/rss", "HTTP 404", 0'i64)])
    reloadCounts()
    let before = feedList.len
    picker = @[FoundFeed(url: "https://old.example/a.xml", title: "A"), FoundFeed(url: "https://old.example/b.xml", title: "B")]
    pickerSel = 1
    seekReplace = "https://old.example/rss"
    pickerChoose()
    check picker.len == 0 and seekReplace == "" and feedList.len == before
    check feedList.anyIt(it.id == feed and it.url == "https://old.example/b.xml" and it.error.len == 0)
    check not nav.anyIt(it.kind == nkErrors or it.inErrors)
    testDb.exec("DELETE FROM feed WHERE id = " & $feed)
    reloadCounts()

  test "Esc in the picker after Find feed replaces nothing and forgets the failed feed":
    reset()
    let feed = testDb.addFeed("https://old.example/rss", "Oscar")
    check testDb.setFeedErrors([("https://old.example/rss", "HTTP 404", 0'i64)])
    reloadCounts()
    let before = feedList.len
    picker = @[FoundFeed(url: "https://old.example/a.xml", title: "A"), FoundFeed(url: "https://old.example/b.xml", title: "B")]
    seekReplace = "https://old.example/rss"
    pickerClose()
    check picker.len == 0 and seekReplace == "" and feedList.len == before
    check feedList.anyIt(it.id == feed and it.url == "https://old.example/rss" and it.error.len > 0)
    testDb.exec("DELETE FROM feed WHERE id = " & $feed)
    reloadCounts()

  test "a failed feed deleted while the search ran: the found feed is added instead":
    reset()
    let before = feedList.len
    picker = @[FoundFeed(url: "https://new.example/a.xml", title: "Alpha New"), FoundFeed(url: "https://new.example/b.xml", title: "B")]
    pickerSel = 0
    seekReplace = "https://gone.example/rss"
    pickerChoose()
    check seekReplace == "" and feedList.len == before + 1 and statusMessage == "feed added: Alpha New"
    discard undoNewest()
    check feedList.len == before

  test "Delete feed in Details: asks, no keeps the feed, yes deletes it, undo brings it back":
    reset()
    let feed = testDb.addFeed("https://dead.example/rss", "Delta Dead")
    reloadCounts()
    deleteFeedUrl("https://dead.example/rss")
    check pickerSite == "delete feed Delta Dead and its 0 stories?" and pickerNote == "https://dead.example/rss"
    let box = menuBox(2000, 2000)
    check abs(box.x + box.w / 2 - 1000) < 1 and box.h == rh * 5   # in the middle: title, address, two entries, margin
    keys "j"
    check appKey(kEnter, '\0') and statusMessage == "nothing deleted"
    check feedList.anyIt(it.id == feed) and deleting.kind == nkAll and picker.len == 0
    deleteFeedUrl("https://dead.example/rss")
    discard appKey(kEsc, '\0')
    check feedList.anyIt(it.id == feed) and deleting.kind == nkAll and picker.len == 0
    deleteFeedUrl("https://dead.example/rss")
    discard appKey(kEnter, '\0')
    check not feedList.anyIt(it.url == "https://dead.example/rss") and statusMessage == "deleted feed Delta Dead"
    discard undoNewest()
    check feedList.anyIt(it.url == "https://dead.example/rss")
    testDb.exec("DELETE FROM feed WHERE url = 'https://dead.example/rss'")
    reloadCounts()

  test "a click on a picker entry takes it, a click beside the picker does nothing":
    reset()
    let oldRh = rh
    rh = 20
    let before = feedList.len
    picker = @[FoundFeed(url: "https://p.example/a.xml", title: "Papa A"), FoundFeed(url: "https://p.example/b.xml", title: "Papa B")]
    (pickerX, pickerY, pickerWidth, pickerTop, pickerRows) = (100'f32, 200'f32, 300'f32, 0, 2)
    appClick(50, 200 + rh + 1, false)                     # left of the box
    check picker.len == 2 and feedList.len == before
    appClick(150, 200 + rh * 2 + 1, false)                # below the last row
    check picker.len == 2 and feedList.len == before
    appClick(150, 200 + rh + 1, false)                    # the second row
    check picker.len == 0 and feedList.anyIt(it.title == "Papa B") and feedList.len == before + 1
    discard undoNewest()
    rh = oldRh

  test ":mv moves a feed into a folder, a new name makes the folder, undo puts it back":
    reset()
    let box = testDb.addFolder("Box One")
    let feed = testDb.addFeed("https://m.example/rss", "Mike Feed", box)
    reloadCounts()
    runCmd("mv mike feed new box")
    let fresh = folderList.filterIt(it.name == "new box")
    check fresh.len == 1 and feedList.anyIt(it.id == feed and it.folderId == fresh[0].id)
    check statusMessage == "moved Mike Feed to new box" and undoLog[^1].kind == ukMove
    runCmd("mv Mike Feed box one")
    check feedList.anyIt(it.id == feed and it.folderId == box) and folderList.filterIt(it.name == "new box").len == 1
    discard undoNewest()
    check feedList.anyIt(it.id == feed and it.folderId == fresh[0].id)
    runCmd("mv Nobody There")
    check statusMessage == "no feed named Nobody"
    runCmd("mv Mike")
    check statusMessage == "usage: :mv <feed> <folder>"
    testDb.exec("DELETE FROM feed WHERE id = " & $feed)
    testDb.deleteFolder(box)
    testDb.deleteFolder(fresh[0].id)
    reloadCounts()

  test ":go selects a feed or folder by name, :export writes the nested folders as OPML":
    reset()
    let wasHidden = hideEmpty
    hideEmpty = false
    let outer = testDb.addFolder("Box Go")
    let inner = testDb.addFolder("Inner Go", outer)
    let feed = testDb.addFeed("https://go.example/rss", "Go & Feed", inner)
    reloadCounts()
    setFocus(pSources)
    runCmd("go go & feed")
    check nav[selectedNavIndex].kind == nkFeed and nav[selectedNavIndex].id == feed and focus == pStories
    runCmd("go box go")
    check nav[selectedNavIndex].kind == nkFolder and nav[selectedNavIndex].id == outer
    runCmd("go Nobody")
    check statusMessage == "no feed, folder or category named Nobody"
    check choices("go inner", feedTitles, folderNames).names == @["Inner Go"]
    runCmd("go starred")
    check nav[selectedNavIndex].kind == nkStar and focus == pStories
    runCmd("go Read Later")
    check nav[selectedNavIndex].kind == nkLater
    runCmd("go all")
    check nav[selectedNavIndex].kind == nkAll
    check "READ LATER" in choices("go late", feedTitles, folderNames).names
    block:   # a subfolder whose name is part of feed titles
      let medien = testDb.addFolder("Medien")
      let tv = testDb.addFolder("Fernsehen", medien)
      let digital = testDb.addFeed("https://tv.example/rss", "DIGITAL FERNSEHEN", tv)
      let ersatz = testDb.addFeed("https://tv2.example/rss", "FernSehErsatz", tv)
      reloadCounts()
      let wasRows = layoutNavRows
      layoutNavRows = 3
      firstVisibleNavIndex = 0
      runCmd("go Fernsehen")
      check nav[selectedNavIndex].kind == nkFolder and nav[selectedNavIndex].id == tv
      check firstVisibleNavIndex == selectedNavIndex - 1   # in the middle of the 3 rows
      layoutNavRows = wasRows
      testDb.exec("DELETE FROM feed WHERE id IN (" & $digital & "," & $ersatz & ")")
      testDb.deleteFolder(tv)
      testDb.deleteFolder(medien)
      reloadCounts()
    let file = dir / "export.opml"
    runCmd("export " & file)
    let entries = parseOpml(readFile(file))
    check entries.countIt(it.url.len > 0) == feedList.len and statusMessage.startsWith("exported " & $feedList.len & " feeds")
    check entries.anyIt(it.url == "https://go.example/rss" and it.title == "Go & Feed" and it.folders == @["Box Go", "Inner Go"])
    hideEmpty = wasHidden
    testDb.exec("DELETE FROM feed WHERE id = " & $feed)
    testDb.deleteFolder(inner)
    testDb.deleteFolder(outer)
    reloadCounts()

  test ":mute hides headlines and marks them read (not starred ones), :unmute shows them again":
    reset()
    runCmd("mute APPLE")
    check "apple pie" notin titles() and "cherry tart" in titles() and statusMessage.startsWith("muted APPLE: 1 ")
    check feedList.filterIt(it.id == feedA)[0].unread == 2
    runCmd("mute")
    check statusMessage.startsWith("muted: APPLE")
    runCmd("unmute apple")
    check "apple pie" in titles() and muted.len == 0
    reset()
    testDb.exec("UPDATE story SET starred = 1 WHERE title = 'apple pie'")
    runCmd("mute apple")
    check "apple pie" in titles() and statusMessage.startsWith("muted apple: 0 ")
    runCmd("unmute apple")
    check testDb.markMutedRead(["%"]) == 0 and testDb.markMutedRead(["_"]) == 0   # LIKE's wildcards are plain letters here
    check isMuted("50% off", ["50%"]) and not isMuted("Apple", [""])
    reset()

  test ":stale lists the feeds without new stories, Enter goes there; :site finds the website":
    reset()
    runCmd("stale 30")                        # the test stories are from 1970
    check pickerGo and picker.anyIt(it.title == "Alpha")   # (Beta is gone: an earlier test deletes it)
    pickerSel = picker.mapIt(it.title).find("Alpha")
    pickerChoose()
    check nav[selectedNavIndex].kind == nkFeed and nav[selectedNavIndex].id == feedA and focus == pStories
    check picker.len == 0 and not pickerGo
    runCmd("stale 100000")
    check picker.len == 0 and statusMessage.startsWith("every feed has a story")
    runCmd("stale x")
    check statusMessage == "usage: :stale [days]"
    check siteOf(@["alpha"]) == originOf("https://a.example/rss") and siteOf(@["Nobody"]) == ""
    check siteOf(@[]) == originOf("https://a.example/rss")   # the selected feed (Alpha)

  test "a deleted folder comes back with its subfolders and the folder of its feeds":
    reset()
    let top = testDb.addFolder("TopF")
    let sub = testDb.addFolder("SubF", top)
    let inTop = testDb.addFeed("https://i.example/rss", "InTop", top)
    let inSub = testDb.addFeed("https://j.example/rss", "InSub", sub)
    reloadCounts()
    deleting = NavRow(kind: nkFolder, id: top, label: "TopF")
    confirmDelete(true)
    check not folderList.anyIt(it.id in [top, sub]) and feedList.filterIt(it.id in [inTop, inSub]).allIt(it.folderId == 0)
    check undoNewest().startsWith("undone")
    check folderList.anyIt(it.id == top) and folderList.anyIt(it.id == sub and it.parent == top)
    check feedList.anyIt(it.id == inTop and it.folderId == top) and feedList.anyIt(it.id == inSub and it.folderId == sub)
    testDb.exec("DELETE FROM feed WHERE id IN (" & $inTop & "," & $inSub & ")")
    testDb.deleteFolder(top)
    reloadCounts()

  test "an impossible undo says why and is dropped":
    reset()
    let delta = addTestFeed("https://k.example/rss", "Delta", 1)
    renameFeed(delta, "Delta2")
    testDb.exec("DELETE FROM feed WHERE id = " & $delta)
    reloadCounts()
    check "cannot undo" in undoNewest() and "feed is gone" in statusMessage and undoLog.len == 0
    reset()
    let echoId = addTestFeed("https://l.example/rss", "Echo", 2)
    deleteFeedByName("Echo")
    discard testDb.addFeed("https://l.example/rss", "Echo again")      # the address was taken meanwhile
    reloadCounts()
    check "cannot undo" in undoNewest() and storyCount(echoId) == 0
    testDb.exec("DELETE FROM feed WHERE url = 'https://l.example/rss'")
    reloadCounts()

  test "100 entries at most; beyond the byte limit the oldest deletions lose their snapshot":
    reset()
    keys "r"
    for i in 1 .. 105: pushUndo(UndoEntry(kind: ukStar, id: 999_999, label: "x" & $i))
    check undoLog.len == UndoMax and undoLog[0].label == "x6" and undoLog[^1].label == "x105"
    reset()
    undoByteLimit = 3000
    let big = addTestFeed("https://m.example/rss", "Big", 20)       # 20 x (4 + 7 + 80 ...) = ~2 kB
    let small = addTestFeed("https://n.example/rss", "Small", 20)
    deleteFeedByName("Big")
    check not undoLog[0].lost
    deleteFeedByName("Small")
    check undoLog[0].lost and not undoLog[1].lost and undoLog[0].bytes + undoLog[1].bytes > 3000
    check ctrlLetter('Z')
    undoSel = 1                                  # the older one: Big, snapshot gone
    check appKey(kEnter, '\0')
    check "cannot undo" in statusMessage and storyCount(big) == 0
    discard undoNewest()
    check storyCount(small) == 20
    testDb.exec("DELETE FROM feed WHERE id = " & $small)
    reloadCounts()
    undoByteLimit = UndoByteLimit

suite "app: undo, edge cases":
  test "toggling read twice gives two entries, undone newest first the state is as it began":
    reset()
    keys "r"
    keys "r"
    check undoLog.len == 2 and not view[0].read
    discard undoNewest()
    check view[0].read
    discard undoNewest()
    check not view[0].read and undoLog.len == 0

  test "an undone star shows in the list at once":
    reset()
    keys "s"
    check view[0].starred
    discard undoNewest()
    check view.allIt(not it.starred) and starred == 0

  test ":7r and :r are undone with the counts of a full reload":
    reset()
    let before = nav.mapIt(it.unread)
    runCmd("7r")                                  # everything in the test data is old
    check undoLog.len == 1 and "older than 7 d" in undoLog[0].label and nav[0].unread == 0
    discard undoNewest()
    check nav.mapIt(it.unread) == before
    reloadCounts()
    check nav.mapIt(it.unread) == before

  test ":7r takes the read headlines out of the list at once":
    reset()
    unreadOnly = true
    rebuildView()
    check view.len > 0
    runCmd("7r")
    check view.len == 0

  test "renaming to the same name leaves no entry, a missing feed none either":
    reset()
    renameFeed(feedA, "Alpha")
    renameFeed(987_654, "Nobody")
    renameFeed(feedA, "")
    check undoLog.len == 0

  test "the list shows the newest change first and the selection stays inside it":
    reset()
    renameFeed(feedA, "Alpha1")
    renameFeed(feedA, "Alpha2")
    check ctrlLetter('Z') and undoSel == 0
    check undoLog[undoLog.high - undoSel].label.endsWith("to Alpha2")
    undoMove(5)
    check undoSel == 1 and undoLog[undoLog.high - undoSel].label.endsWith("to Alpha1")
    undoMove(-5)
    check undoSel == 0
    undoClose()
    renameFeed(feedA, "Alpha")                    # back to the test data's name
    reset()

  test "a folder with a feed in it cannot be undone away; an emptied one can":
    reset()
    runCmd("folder Box")
    let box = folderList.filterIt(it.name == "Box")[0].id
    testDb.exec("UPDATE feed SET folder_id = " & $box & " WHERE id = " & $feedB)
    reloadCounts()
    check "not empty" in undoNewest() and folderList.anyIt(it.id == box) and undoLog.len == 0
    testDb.exec("UPDATE feed SET folder_id = NULL")
    testDb.deleteFolder(box)
    reloadCounts()

  test "a deleted subfolder whose parent was deleted later comes back at the top level":
    reset()
    let parent = testDb.addFolder("ParentF")
    let child = testDb.addFolder("ChildF", parent)
    reloadCounts()
    deleting = NavRow(kind: nkFolder, id: child, label: "ChildF")
    confirmDelete(true)
    deleting = NavRow(kind: nkFolder, id: parent, label: "ParentF")
    confirmDelete(true)
    check undoLog.len == 2
    check undoNewest().startsWith("undone") and folderList.anyIt(it.id == parent)   # newest = the parent
    check ctrlLetter('Z')
    check appKey(kEnter, '\0')
    check folderList.anyIt(it.id == child and it.parent == parent)
    testDb.deleteFolder(parent)
    reloadCounts()
    reset()
    let lone = testDb.addFolder("LoneParent")
    let kid = testDb.addFolder("Kid", lone)
    reloadCounts()
    deleting = NavRow(kind: nkFolder, id: kid, label: "Kid")
    confirmDelete(true)
    testDb.deleteFolder(lone)                    # the parent goes without an undo entry
    reloadCounts()
    check undoNewest().startsWith("undone") and folderList.anyIt(it.id == kid and it.parent == 0)
    testDb.deleteFolder(kid)
    reloadCounts()

  test "a folder name taken again blocks the undo with a reason":
    reset()
    let taken = testDb.addFolder("TakenF")
    reloadCounts()
    deleting = NavRow(kind: nkFolder, id: taken, label: "TakenF")
    confirmDelete(true)
    let second = testDb.addFolder("TakenF")
    reloadCounts()
    check "cannot undo" in undoNewest() and folderList.filterIt(it.name == "TakenF").len == 1 and undoLog.len == 0   # SQLite may reuse the id
    testDb.deleteFolder(second)
    reloadCounts()

  test "a feed comes back at the top level when its folder is gone":
    reset()
    let drawer = testDb.addFolder("Drawer")
    let inDrawer = testDb.addFeed("https://o.example/rss", "Oscar", drawer)
    reloadCounts()
    deleteFeedByName("Oscar")
    testDb.deleteFolder(drawer)
    reloadCounts()
    check undoNewest().startsWith("undone")
    check feedList.anyIt(it.id == inDrawer and it.folderId == 0)
    testDb.exec("DELETE FROM feed WHERE id = " & $inDrawer)
    reloadCounts()

  test "marking read an already deleted feed's stories back does not fail":
    reset()
    let papa = addTestFeed("https://p.example/rss", "Papa", 2)
    selectedNavIndex = nav.mapIt(it.label).find("Papa")
    rebuildView(0)
    keys ":read"; appChar(13)
    check undoLog.len == 1
    testDb.exec("DELETE FROM feed WHERE id = " & $papa)
    reloadCounts()
    check undoNewest().startsWith("undone")

  test "a feed bigger than the limit is not kept and says so":
    reset()
    undoByteLimit = 100
    let quebec = addTestFeed("https://q.example/rss", "Quebec", 5)
    deleteFeedByName("Quebec")
    check undoLog.len == 1 and undoLog[0].lost and "too large" in undoLog[0].label
    check "cannot undo" in undoNewest() and storyCount(quebec) == 0
    undoByteLimit = UndoByteLimit

  test "snapshots are freed when the entry goes, so TEMP holds nothing afterwards":
    reset()
    let romeo = addTestFeed("https://r.example/rss", "Romeo", 4)
    let rows = proc (): int =
      let st = testDb.prepare("SELECT (SELECT count(*) FROM temp.undo_story) + (SELECT count(*) FROM temp.undo_feed)")
      defer: finalize(st)
      if st.step(): int(st.colInt(0)) else: -1
    let baseline = rows()                        # reset() drops the log without the rows of earlier tests
    deleteFeedByName("Romeo")
    check rows() == baseline + 5                 # the feed row and its 4 stories
    discard undoNewest()
    check rows() == baseline and storyCount(romeo) == 4
    testDb.exec("DELETE FROM feed WHERE id = " & $romeo)
    reloadCounts()

suite "app: feed ranking":
  proc rankOf(feedId: int64): float =
    ## The stored rank of a feed.
    ## Input:  feedId: the feed's id
    ## Output: the rank, -1 = no such feed
    let st = testDb.prepare("SELECT rank FROM feed WHERE id = ?1")
    defer: finalize(st)
    st.bindInt(1, feedId)
    if st.step(): st.colText(0).parseFloat else: -1

  proc openFeed(name: string) =
    ## Selects a feed and lists its stories.
    ## Input:  name: the feed's title
    ## Output: selectedNavIndex, view
    for i, row in nav:
      if row.kind == nkFeed and row.label == name: selectedNavIndex = i
    rebuildView(0)

  let one = addTestFeed("https://rank1.example/rss", "Rankone", 3)
  let two = addTestFeed("https://rank2.example/rss", "Ranktwo", 3)

  test "reading time carries over to the old feed, not to the headline that opens the new one":
    reset()
    openFeed("Rankone")
    selectStory(1)
    selSince = epochTime() - 10                  # read for 10 s
    openFeed("Ranktwo")
    check selSince == 0 and rankOf(one) == 1 and rankOf(two) == 0
    selectStory(1)                               # the automatic first headline is left
    check rankOf(two) == 0

  test "a stale reading time is not credited to the first headline of the feed just opened":
    reset()
    openFeed("Rankone")
    selectStory(1)
    openFeed("Ranktwo")
    selSince = 0
    setFocus(pSources)
    check rankOf(two) == 0

  test "a headline the user chose himself counts, also the first one":
    reset()
    openFeed("Ranktwo")
    selectStory(1)
    selectStory(0)                               # back to the first one, chosen
    selSince = epochTime() - 10
    setFocus(pSources)
    check rankOf(two) == 1

  test "a reload of the same list leaves the reading time running":
    reset()
    openFeed("Rankone")
    selectStory(1)
    let since = selSince
    rebuildView()
    check selSince == since and rankOf(one) == 0

  test "★ FEATURED: the feeds used most, most used first, foldable, with their stories; a delete stays in it":
    reset()
    let oldRank = rankFeeds
    rankFeeds = true
    rankSnap.clear()
    rankSnap[two] = 6.0
    rankSnap[one] = 9.0
    rankSnap[feedA] = 3.0
    featuredSnap.clear()
    featuredSnap[two] = 0.6; featuredSnap[one] = 0.9                   # feedA is not among the best by use per story
    collapsed.excl FeaturedFoldId
    reloadCounts()
    let at = nav.mapIt(it.kind).find(nkFeatured)
    check at == 3                                                      # after READ LATER
    check nav[at + 1].label == "Rankone" and nav[at + 1].inFeatured and nav[at + 2].label == "Ranktwo" and nav[at + 2].inFeatured
    check not nav.anyIt(it.inFeatured and it.id == feedA)
    check nav.anyIt(it.id == one and not it.inFeatured)               # also in its place in the tree
    check nav[at].unread == 6
    selectedNavIndex = at; rebuildView(0)
    check view.len == 6 and view.allIt(it.feedId in [one, two])
    check sourceKey(nav[at]) == "featured" and parseSourceKey("featured") == (nkFeatured, 0'i64)
    selectedNavIndex = at + 2; rebuildView(0)                          # Ranktwo in FEATURED: it stays the selected row on reload
    reloadCounts()
    check nav[selectedNavIndex].id == two and nav[selectedNavIndex].inFeatured
    keys "z"                                                           # folds FEATURED, the group row is selected
    check FeaturedFoldId in collapsed and nav[selectedNavIndex].kind == nkFeatured and not nav.anyIt(it.inFeatured)
    keys "z"
    check FeaturedFoldId notin collapsed
    selectedNavIndex = 0
    rankFeeds = false
    reloadCounts()
    check not nav.anyIt(it.kind == nkFeatured or it.inFeatured)
    rankFeeds = true
    let extra = testDb.addFeed("https://x.example/rss", "Xray")
    rankSnap[extra] = 7.0; featuredSnap[extra] = 0.7
    reloadCounts()
    for i, row in nav:
      if row.id == extra and row.inFeatured: selectedNavIndex = i
    keys ":del"; appChar(13); keys "y"
    check nav[selectedNavIndex].inFeatured or nav[selectedNavIndex].kind == nkFeatured
    rankFeeds = oldRank
    rankSnap.clear()
    reloadCounts()

  test "★ FEATURED goes by plain use: a big busy feed beats a small one, too little use never qualifies, at most FeaturedCount":
    reset()
    feedList = @[FeedInfo(id: 1, rank: 20.0, recent: 100), FeedInfo(id: 2, rank: 8.0, recent: 6), FeedInfo(id: 3, rank: 0.4, recent: 1)]
    snapRanks()
    check 1'i64 in featuredSnap and 2'i64 in featuredSnap and 3'i64 notin featuredSnap   # 3: below FeaturedMinRank
    check featuredSnap[1] > featuredSnap[2]
    feedList = (1 .. 15).toSeq.mapIt(FeedInfo(id: it.int64, rank: 2.0 + it.float, recent: 10))
    snapRanks()
    check featuredSnap.len == FeaturedCount and 15'i64 in featuredSnap and 1'i64 notin featuredSnap
    featuredCount = 3                                                                    # :settings featured 3
    snapRanks()
    check featuredSnap.len == 3 and 15'i64 in featuredSnap and 12'i64 notin featuredSnap
    featuredCount = FeaturedCount
    rankSnap.clear()
    reloadCounts()

  test "only the feeds moved up are marked (other colour)":
    reset()
    let oldRank = rankFeeds
    rankFeeds = true
    rankSnap.clear()
    rankSnap[one] = 2.0
    reloadCounts()
    let marked = nav.filterIt(it.ranked).mapIt(it.id)
    rankFeeds = oldRank
    rankSnap.clear()
    reloadCounts()
    check marked == @[one]

  test "cleanup":
    testDb.exec("DELETE FROM feed WHERE id IN (" & $one & "," & $two & ")")
    reloadCounts()

suite "app: SOURCES keys":
  test "Home / End in SOURCES do what gg / G do":
    reset()
    focus = pSources
    check appKey(kEnd, '\0') and selectedNavIndex == nav.high
    check appKey(kHome, '\0') and selectedNavIndex == 0

  test "Backspace goes back like Ctrl-o":
    reset()
    keys "j"                                          # ALL worked in
    keys ":go Alpha\r"
    appChar(8)
    check nav[selectedNavIndex].kind == nkAll
    appChar(8)
    check statusMessage == "no older source"
    check ctrlLetter('I') and nav[selectedNavIndex].label == "Alpha"

  test "Del asks about the feed in SOURCES only, F2 opens :ren":
    reset()
    check appKey(kDelete, '\0') and deleting.kind == nkAll           # STORIES: nothing
    focus = pSources
    selectedNavIndex = nav.mapIt(it.kind).find(nkFeed)
    check appKey(kDelete, '\0') and deleting.kind == nkFeed
    discard appKey(kEsc, '\0')                                        # any other key keeps it
    check deleting.kind == nkAll and nav[selectedNavIndex].kind == nkFeed
    check appKey(kF2, '\0') and mode == mCmd and commandText == "ren "

  test "Space at the end of the READ text goes on to the next unread story":
    reset()
    focus = pRead
    readWrapped = @[]; readFirstVisibleLine = 0                       # everything shown: at the end
    check appKey(kSpace, '\0') and selectedStoryIndex == 1

  test "Space / Shift-Space page in STORIES too":
    reset()
    let rows = pageRows()
    check appKey(kSpace, '\0') and selectedStoryIndex == min(rows, view.high)
    check appKey(kShiftSpace, '\0') and selectedStoryIndex == 0

  test "Space in READ pages down until the end of the text":
    reset()
    focus = pRead
    layoutReadRows = 5
    readWrapped = newSeq[RLine](30)
    readFirstVisibleLine = 0
    check appKey(kSpace, '\0') and readFirstVisibleLine == 3 and selectedStoryIndex == 0   # a page = rows - 2
    readFirstVisibleLine = readMax()
    check appKey(kSpace, '\0') and selectedStoryIndex == 1
    readWrapped = @[]; layoutReadRows = 0

  test "Del on ALL asks for a feed or folder and deletes nothing":
    reset()
    focus = pSources
    check appKey(kDelete, '\0') and deleting.kind == nkAll and "select a feed or a folder" in statusMessage

  test "Alt-1 2 3 do nothing while a line is typed or a box is open":
    reset()
    mode = mCmd
    appFocusPane(1)
    check focus == pStories
    mode = mNormal
    showHelp = true
    appFocusPane(1)
    check focus == pStories
    showHelp = false

  test "Alt-1 2 3 focus a pane, READ only while it is shown":
    reset()
    appFocusPane(1)
    check focus == pSources
    appFocusPane(3)                                                   # layoutReadRows = 0: no READ pane
    check focus == pStories
    layoutReadRows = 10
    appFocusPane(3)
    check focus == pRead

suite "app: pictures":
  test "i switches the pictures of the selected story's feed and writes feeds.json; :images needs a feed":
    reset()
    let feed = view[0].feedId
    check not picturesOn(feed)
    appChar(ord('i'))
    check picturesOn(feed) and "\"images\": true" in readFile(dir / "feeds.json")
    runCmd("images off")
    check not picturesOn(feed) and "\"images\"" notin readFile(dir / "feeds.json")
    focus = pSources                                                  # ALL selected
    runCmd("images on")
    check statusMessage == "select a feed or a story first"

  test ":images all overlays the setting per feed, which comes back when it goes off":
    reset()
    let (a, b) = (feedA, feedB)
    setPictures(a, true)
    let fileBefore = readFile(dir / "feeds.json")
    runCmd("images all on")
    check imagesAll and picturesOn(a) and picturesOn(b) and feedPictures(a) and not feedPictures(b)
    check readFile(dir / "feeds.json") == fileBefore                  # the feeds' own settings are untouched
    focus = pStories
    selectedStoryIndex = view.mapIt(it.feedId).find(a)
    appChar(ord('i'))                                                 # the feed's own switch: off, still shown while all on
    check not feedPictures(a) and picturesOn(a) and "all feeds show pictures now" in statusMessage
    appChar(ord('i'))
    runCmd("images all off")
    check not imagesAll and picturesOn(a) and not picturesOn(b)
    setPictures(a, false)

  test "READ: a picture paragraph becomes a picture line when the feed shows pictures, else it is left out":
    reset()
    syncRead()
    let (oldCw, oldRh) = (cw, rh)
    cw = 8; rh = 18; layoutReadRows = 40                              # no Direct2D in the test: cell size by hand
    const url = "https://img.invalid/a.png"
    body.text = "intro\n" & ImageMarker & url & "\nafter"
    leadPicture = ""
    buildReadLines(60)
    check readWrapped.allIt(it.picture.len == 0 and "loading picture" notin it.text)
    let feed = readRow.feedId
    setPictures(feed, true)
    buildReadLines(60)
    check readWrapped.anyIt("loading picture" in it.text)
    decoded[url] = Pixels(width: 1000, height: 500, data: newString(1000 * 500 * 4))
    buildReadLines(60)
    let at = readWrapped.mapIt(it.picture).find(url)
    check at > 0 and readWrapped[at].pictureW == 480 and readWrapped[at].pictureH == 240   # scaled to 60 columns
    check readWrapped[at + 1 .. at + 13].allIt(it.text.len == 0 and it.picture.len == 0)  # its room: 240 / 18 = 14 lines
    setPictures(feed, false)
    decoded.clear()
    (cw, rh) = (oldCw, oldRh)

  test "READ: the lead picture comes on top, once even when the page text holds it too":
    reset()
    syncRead()
    let (oldCw, oldRh) = (cw, rh)
    cw = 8; rh = 18; layoutReadRows = 40
    const lead = "https://img.invalid/lead.png"
    decoded[lead] = Pixels(width: 100, height: 50, data: newString(100 * 50 * 4))
    leadPicture = lead
    body.text = "intro"
    setPictures(readRow.feedId, true)
    buildReadLines(60)
    let pictureAt = readWrapped.mapIt(it.picture).find(lead)
    let introAt = readWrapped.mapIt(it.text).find("intro")
    check pictureAt > 0 and pictureAt < introAt and readWrapped[pictureAt].pictureW == 100   # small: not enlarged
    body.text = "intro\n" & ImageMarker & lead
    buildReadLines(60)
    let count = readWrapped.countIt(it.picture == lead)
    check count == 1 and readWrapped.mapIt(it.text).find("intro") < readWrapped.mapIt(it.picture).find(lead)
    # the text holds another size of the same picture (hna.de: "…-4ef.jpg" in the feed, "…-47a.jpg" on the page)
    const variant = "https://img.invalid/44724820-plantera-protex-47a.jpg"
    decoded[variant] = Pixels(width: 100, height: 50, data: newString(100 * 50 * 4))
    leadPicture = "https://img.invalid/44724820-plantera-protex-4ef.jpg?w=600"
    body.text = "intro\n" & ImageMarker & variant
    buildReadLines(60)
    check readWrapped.countIt(it.picture.len > 0) == 1 and readWrapped.anyIt(it.picture == variant)
    # same picture under another path and with an id in front (hna.de feed vs. page); a short stem elsewhere is another picture
    const moved = "https://img.invalid/asset/archiv-streifenwagen-blaulicht-polizei-o18jhczx.webp"
    decoded[moved] = Pixels(width: 100, height: 50, data: newString(100 * 50 * 4))
    leadPicture = "https://img.invalid/assets/images/45/25/45025824-archiv-streifenwagen-blaulicht-polizei-3X89.jpg"
    body.text = "intro\n" & ImageMarker & moved
    buildReadLines(60)
    check readWrapped.countIt(it.picture.len > 0) == 1 and readWrapped.anyIt(it.picture == moved)
    const short = "https://img.invalid/b/photo-1.jpg"
    decoded[short] = Pixels(width: 100, height: 50, data: newString(100 * 50 * 4))
    decoded["https://img.invalid/a/photo-2.jpg"] = Pixels(width: 100, height: 50, data: newString(100 * 50 * 4))
    leadPicture = "https://img.invalid/a/photo-2.jpg"
    body.text = "intro\n" & ImageMarker & short
    buildReadLines(60)
    check readWrapped.countIt(it.picture.len > 0) == 2
    check pictureKey("https://x.invalid/a/photo-1024x683.jpg") == pictureKey("https://x.invalid/a/photo.jpg?x=1") and
          pictureKey("https://x.invalid/a/photo.jpg") != pictureKey("https://x.invalid/b/photo.jpg")
    let wix = "https://static.wixstatic.com/media/1815be_aa~mv2.jpg"
    check pictureKey(wix & "/v1/fit/w_1000,h_1000,al_c,q_80/file.png") == pictureKey(wix & "/v1/fill/w_980,h_641,al_c/1815be_aa~mv2.jpg") and
          pictureKey(wix & "/v1/fit/w_1000/file.png") != pictureKey(wix.replace("_aa", "_bb") & "/v1/fit/w_1000/file.png")
    setPictures(readRow.feedId, false)
    decoded.clear(); leadPicture = ""
    (cw, rh) = (oldCw, oldRh)

  test "READ: a picture that failed leaves nothing, a tall one is held to 2/3 of the pane":
    reset()
    syncRead()
    let (oldCw, oldRh) = (cw, rh)
    cw = 8; rh = 18; layoutReadRows = 30                              # 2/3 of 30 rows = 360 px
    const broken = "https://img.invalid/broken.png"
    const tall = "https://img.invalid/tall.png"
    failedPictures.incl broken
    decoded[tall] = Pixels(width: 200, height: 2000, data: newString(200 * 2000 * 4))
    leadPicture = ""
    body.text = ImageMarker & broken & "\n" & ImageMarker & tall
    setPictures(readRow.feedId, true)
    buildReadLines(60)
    let brokenLines = readWrapped.countIt(it.picture == broken or "loading picture" in it.text)
    let at = readWrapped.mapIt(it.picture).find(tall)
    check brokenLines == 0 and at >= 0
    check abs(readWrapped[at].pictureH - 360) < 0.01 and abs(readWrapped[at].pictureW - 36) < 0.01   # aspect kept
    setPictures(readRow.feedId, false)
    decoded.clear(); failedPictures.excl broken
    (cw, rh) = (oldCw, oldRh)

  test "a new selection keeps the pictures the last one asked for and drops the rest":
    const kept = "https://img.invalid/kept.png"
    const dropped = "https://img.invalid/dropped.png"
    decoded[kept] = Pixels(width: 100, height: 100, data: newString(4))
    decoded[dropped] = Pixels(width: 100, height: 100, data: newString(4))
    beginPictures()                                                   # start of a selection: nothing asked for yet
    check decoded.len == 0                                            # neither was asked for by the last selection
    decoded[kept] = Pixels(width: 100, height: 100, data: newString(4))
    decoded[dropped] = Pixels(width: 100, height: 100, data: newString(4))
    requestPicture(kept, 0)                                           # decoded already: only marked as wanted
    beginPictures()
    check kept in decoded and dropped notin decoded
    beginPictures()                                                   # not asked for again: goes too
    check decoded.len == 0

  test "a picture's pixels go once its bitmap is made; a new render target loads it again":
    check d2dPreload() and gfxInit(hwnd, "Consolas", 15) and gfxEnsureTarget()
    const url = "https://img.invalid/up.png"
    decoded[url] = Pixels(width: 20, height: 10, data: newString(20 * 10 * 4))
    check bitmapFor(url) != nil
    check decoded[url].data.len == 0 and decoded[url].width == 20 and decoded[url].height == 10   # the size stays for the layout
    check bitmapFor(url) != nil                                       # drawn again from the bitmap
    gfxDropTarget()
    check gfxEnsureTarget()
    check bitmapFor(url) == nil and url notin decoded                 # gone with the old target: asked for anew
    gfxDropTarget()

  test "in SOURCES, i switches the selected feed; a folder or ALL switches nothing":
    reset()
    focus = pSources
    selectedNavIndex = nav.mapIt(it.kind).find(nkFeed)
    let feed = nav[selectedNavIndex].id
    appChar(ord('i'))
    check feedPictures(feed)
    appChar(ord('i'))
    check not feedPictures(feed)
    selectedNavIndex = 0
    appChar(ord('i'))
    check statusMessage == "select a feed or a story first"

suite "app: mouse mode":
  test "a click on the mode chip switches the mode; hover lights the button under the mouse":
    reset()
    let was = mouseMode
    buttons = @[Button(x: 0, y: 100, w: 60, h: 18, key: ModeKey), Button(x: 100, y: 100, w: 60, h: 18, key: 'u')]
    appMouseMove(110, 105)
    check hoverButton == 1
    appMouseMove(80, 105)
    check hoverButton == -1
    appMouseMove(10, 105)
    appMouseLeave()
    check hoverButton == -1
    appClick(10, 105, false)
    check mouseMode != was
    setMouseMode(was)
    buttons = @[]

  test "the status line tells what is under the mouse: button, feed, cut headline, picture":
    reset()
    buttons = @[Button(x: 100, y: 100, w: 60, h: 18, key: 'u', label: "Unread only"), Button(x: 0, y: 100, w: 60, h: 18, key: ModeKey, label: "mode")]
    appMouseMove(110, 105)
    check hoverText == "Unread only   key u"
    appMouseMove(10, 105)
    check hoverText == "mode   key F11"
    buttons = @[]
    layoutNavWidth = 100; layoutTopY = 0; layoutStoriesX = 100; layoutStoriesWidth = 400; layoutListY = rh * 2
    let feedRow = nav.mapIt(it.kind).find(nkFeed)
    let feedIndex = feedList.mapIt(it.id).find(nav[feedRow].id)
    feedList[feedIndex].error = "timeout"
    appMouseMove(10, rh * float32(feedRow + 1) + 1)
    check hoverText == nav[feedRow].url & "   ⚠ timeout"
    feedList[feedIndex].error = ""
    appMouseMove(10, 1)                                       # the panel title
    check hoverText == ""
    layoutTitleChars = 5                                      # the first headline is cut
    appMouseMove(300, layoutListY + 1)
    check hoverText.startsWith(view[0].title & "   · " & view[0].feedTitle & " · ")
    layoutTitleChars = 50                                     # fits: nothing to add
    appMouseMove(300, layoutListY + 2)
    check hoverText == ""
    layoutReadX = 500; layoutReadRows = 10; readFirstVisibleLine = 0
    readWrapped = @[RLine(text: "a"), RLine(picture: "https://c.example/p.jpg", pictureW: 100, pictureH: rh * 3)]
    appMouseMove(500 + 1 + readMargin() + 10, rh * 2.5 + 2)  # row 1 of READ
    check hoverText == "https://c.example/p.jpg"
    appMouseMove(500 + 1 + readMargin() + 150, rh * 2.5 + 2) # right of it
    check hoverText == ""
    appMouseLeave()
    check hoverText == ""
    readWrapped = @[]; readKey = ""

  test "V marks whole lines with the keyboard; y copies them, Esc ends":
    reset()
    focus = pRead; layoutReadRows = 2; readFirstVisibleLine = 0
    readWrapped = @[RLine(text: "one"), RLine(text: "two"), RLine(text: "three"), RLine(text: "four")]
    keys "V"
    check lineMark and markedText() == "one"
    keys "jj"
    check markedText() == "one\ntwo\nthree"
    check readFirstVisibleLine == 1                           # the mark's end stays in view
    keys "y"
    check not lineMark and statusMessage == "text copied"
    check fromClipboard().replace("\r\n", "\n") == "one\ntwo\nthree"
    keys "G"                                                  # without V: G scrolls, nothing marked
    check not lineMark
    readFirstVisibleLine = 2
    keys "V"
    keys "G"
    check markCursor == 3 and markedText() == "three\nfour"
    keys "gg"
    check markedText() == "one\ntwo\nthree"                   # upwards from the anchor
    discard appKey(kEsc, '\0')
    check not lineMark and markedText() == ""
    focus = pStories
    keys "V"
    check not lineMark                                        # only in READ
    readWrapped = @[]; readKey = ""

  test "the menu key opens the selected feed's menu at its row":
    reset()
    focus = pSources; layoutNavWidth = 100; layoutNavRows = 20; layoutTopY = 0
    check not appMenuPoint().ok                               # ALL has no menu
    selectedNavIndex = nav.mapIt(it.kind).find(nkFeed)
    let point = appMenuPoint()
    check point.ok and firstVisibleNavIndex + int((point.y - layoutTopY - rh) / rh) == selectedNavIndex   # appRightClick's row
    let feedId = nav[selectedNavIndex].id
    let before = feedPictures(feedId)
    seekReplace = "https://failed.example/rss"
    appRightClick(point.x, point.y)
    check picker.len == 5 and pickerMenu.len == 5 and pickerSite == nav[selectedNavIndex].label
    discard appKey(kEsc, '\0')
    check picker.len == 0 and pickerMenu.len == 0 and seekReplace == "https://failed.example/rss"   # a running search keeps its target
    seekReplace = ""
    for expected in [not before, before]:                     # the third entry switches the pictures, and back
      appRightClick(point.x, point.y)
      keys "jj"
      check appKey(kEnter, '\0') and picker.len == 0 and feedPictures(feedId) == expected
    focus = pStories
    check not appMenuPoint().ok

  test "Alert: the menu and :alert switch it; only new, unmuted stories of such feeds are announced":
    reset()
    alerts.clear()
    focus = pSources; layoutNavWidth = 100; layoutNavRows = 20; layoutTopY = 0
    selectedNavIndex = nav.findIt(it.kind == nkFeed and it.id == feedA)
    let point = appMenuPoint()
    for expected in [true, false]:
      appRightClick(point.x, point.y)
      check picker[3].title == (if expected: "Alert: off" else: "Alert: on")
      keys "jjj"
      check appKey(kEnter, '\0') and feedAlert(feedA) == expected
      check ("https://a.example/rss" in readFile(dir / "settings.json")) == expected
    runCmd("alert"); check feedAlert(feedA) and statusMessage == "alert on for Alpha"
    let other = feedList.filterIt(it.id == feedB)[0].title   # an earlier test replaced it
    runCmd("alert " & other & " on"); runCmd("alert " & other & " on"); check feedAlert(feedB)
    runCmd("alert " & other); check not feedAlert(feedB)
    runCmd("alert off"); check not feedAlert(feedA)
    runCmd("alert nope off"); check statusMessage == "no feed named nope"
    let before = testDb.newestStoryId()
    muted = @["spam"]
    for (feed, title) in [(feedA, "new one"), (feedB, "other feed"), (feedA, "Spam offer"), (feedA, "new two")]:
      testDb.exec("INSERT INTO story (feed_id, guid_key, title) VALUES (" & $feed & ", 'alert " & title & "', '" & title & "')")
    check alertStories(before).len == 0
    setAlert(feedA, true)
    check alertStories(before).mapIt((it.feedTitle, it.title)) == @[("Alpha", "new one"), ("Alpha", "new two")]
    check alertStories(testDb.newestStoryId()).len == 0
    proc story(feed: int64, feedTitle, title: string): StoryRow =
      ## A new story.
      ## Input:  feed: its feed's id; feedTitle, title: the texts
      ## Output: the row
      StoryRow(feedId: feed, feedTitle: feedTitle, title: title)
    let (a, b) = (story(1, "Alpha", "one"), story(2, "Beta", "two"))
    check alertMessage(@[a]) == ("Alpha", "one")
    check alertMessage(@[a, a]) == ("Alpha - 2 new stories", "one\none")
    check alertMessage(@[a, b, b, a]) == ("4 new stories", "Alpha: one\nBeta: two\nBeta: two\nAlpha: one")
    check alertMessage(@[a, b, b, a, a]) == ("5 new stories", "Alpha: one\nBeta: two\nBeta: two\n... and 2 more")
    check alertMessage(newSeqWith(9, story(1, repeat("x", 90), repeat("y", 90)))).text.runeLen < 255
    alerts.clear(); muted = @[]
    testDb.exec("DELETE FROM story WHERE guid_key LIKE 'alert %'")
    focus = pStories

  test "alert stories of the start open a window and the ALERTS row, which goes once they are read":
    reset()
    hideEmpty = true; unreadOnly = true
    setAlert(feedA, true)
    let before = testDb.newestStoryId()
    check not alertNew(before, atStart = true)
    for title in ["first", "second", "third"]:
      testDb.exec("INSERT INTO story (feed_id, guid_key, title, published, text) VALUES (" & $feedA & ", 'alert " & title & "', '" & title & "', " & $(5000 + testDb.newestStoryId()) & ", 'text')")
    check nav.allIt(it.kind != nkAlerts)
    check alertNew(before, atStart = true)
    reloadCounts(); rebuildView()
    let row = nav.findIt(it.kind == nkAlerts)
    check nav[row].unread == 3 and nav[row].label == "! ALERTS" and parseSourceKey(sourceKey(nav[row]))[0] == nkAlerts
    mode = mCmd; showStartAlerts(); check picker.len == 0              # not while a command is typed
    mode = mNormal; showStartAlerts()
    check picker.mapIt((it.title, it.url)) == @[("Alpha", "first"), ("Alpha", "second"), ("Alpha", "third")]
    keys "j"
    check appKey(kEnter, '\0') and picker.len == 0 and pickerStories.len == 0
    check nav[selectedNavIndex].kind == nkAlerts and titles() == @["third", "second", "first"] and view[selectedStoryIndex].title == "second"
    syncRead(); check view[selectedStoryIndex].read and nav[selectedNavIndex].unread == 2
    keys "R"; check nav[selectedNavIndex].kind == nkAlerts and nav[selectedNavIndex].unread == 0 and testDb.unreadAlerts().len == 0
    runCmd("go all"); check nav.allIt(it.kind != nkAlerts) and nav[selectedNavIndex].kind == nkAll
    alerts.clear()
    testDb.exec("DELETE FROM story WHERE guid_key LIKE 'alert %'")
    reset()

  test "Delete feed in the right-click menu lists two feeds with the same title, the clicked one preselected, and asks":
    reset()
    focus = pSources; layoutNavWidth = 100; layoutNavRows = 20; layoutTopY = 0
    const urls = ["https://twin.example/a.xml?x=1", "https://twin.example/b.xml?x=1"]
    for url in urls: discard testDb.addFeed(url, "Twin? News")
    reloadCounts()
    let row = nav.findIt(it.kind == nkFeed and it.url == urls[1])   # the second: by title the first would go
    for answer in [false, true]:
      firstVisibleNavIndex = row
      appRightClick(cw * 3, rh * 1.5)
      check picker[^1].title == "Delete feed"
      keys "jjjj"
      check appKey(kEnter, '\0') and pickerDel and picker.len == 2 and picker[pickerSel].url == urls[1]
      check appKey(kEnter, '\0') and pickerSite == "delete feed Twin? News and its 0 stories?" and pickerNote == urls[1]
      if not answer: keys "j"
      check appKey(kEnter, '\0') and picker.len == 0 and deleting.kind == nkAll
      check feedList.anyIt(it.url == urls[0]) and feedList.anyIt(it.url == urls[1]) == not answer
    discard undoNewest()
    check feedList.countIt(it.title == "Twin? News") == 2
    testDb.exec("DELETE FROM feed WHERE title = 'Twin? News'")
    firstVisibleNavIndex = 0
    focus = pStories
    reloadCounts()

  test "the right-click menu opens beside the mouse, as wide as its longest line, inside the window":
    reset()
    focus = pSources; layoutNavWidth = 100; layoutNavRows = 20; layoutTopY = 0
    selectedNavIndex = nav.mapIt(it.kind).find(nkFeed)
    let point = appMenuPoint()
    appRightClick(point.x, point.y)
    pickerSite = "Feed"
    let box = menuBox(2000, 2000)
    check box.x == point.x + cw and box.y == point.y
    check box.cols == max(picker.mapIt(it.title.runeLen)) + 2
    pickerSite = repeat("x", 60)
    check menuBox(2000, 2000).cols == 62                      # a long feed name widens it
    (pickerMenuX, pickerMenuY) = (1990'f32, 1990'f32)
    let corner = menuBox(2000, 2000)
    check corner.x + corner.w <= 2000 and corner.y + corner.h <= 2000
    check menuBox(cw * 20, 2000).w <= cw * 20                 # a narrow window: the name is cut
    (pickerX, pickerY, pickerWidth, pickerTop, pickerRows) = (100'f32, 200'f32, 300'f32, 0, 3)
    let selected = selectedNavIndex
    appMouseMove(150, 200 + rh * 2.5)                         # the highlight follows the mouse
    check pickerSel == 2
    appMouseMove(150, 200 + rh * 0.5)
    check pickerSel == 0
    appMouseMove(50, 200 + rh * 1.5)                          # beside the menu it stays
    check pickerSel == 0
    appClick(50, 100, false)                                  # beside it: closed, the click does nothing else
    check picker.len == 0 and pickerMenu.len == 0 and selectedNavIndex == selected
    focus = pStories

  test "hostEnd: the part of an address that is lit":
    check hostEnd("https://example.org/a/b") == "https://example.org".len
    check hostEnd("https://example.org") == "https://example.org".len
    check hostEnd("mailto:x@y") == 0

  test "Previous / Next work while READ has the focus":
    reset()
    focus = pRead
    selectedStoryIndex = 2
    buttons = @[Button(x: 0, y: 0, w: 40, h: 20, key: 'k')]
    appClick(5, 5, false)
    check focus == pStories and selectedStoryIndex == 1
    buttons = @[]

  test "a click on a button does what its key does":
    reset()
    buttons = @[Button(x: 0, y: 0, w: 40, h: 20, key: 'u'), Button(x: 50, y: 0, w: 40, h: 20, key: 'j'), Button(x: 100, y: 0, w: 40, h: 20, key: AddKey)]
    appClick(10, 10, false)
    check unreadOnly
    appClick(45, 10, false)                                  # between two buttons: nothing
    check unreadOnly and selectedStoryIndex == 0
    focus = pSources
    appClick(60, 10, false)                                  # Next works from any pane
    check focus == pStories and selectedStoryIndex == 1
    appClick(110, 10, false)
    check mode == mCmd and commandText == "add "
    buttons = @[]

  test "F11 and :mouse switch the mode, the bars move the panes":
    reset()
    let was = mouseMode
    check appKey(kF11, '\0') and mouseMode != was
    runCmd("mouse off")
    check not mouseMode and barHeight() == 0
    runCmd("mouse on")
    check mouseMode and barHeight() > 0
    layoutPanes(1600)
    check layoutTopY == rh + barHeight()
    runCmd("mouse " & (if was: "on" else: "off"))

  test "F9 and :layout switch the row spacing: light > normal > dense > insane":
    reset()
    let was = density
    check appKey(kF9, '\0') and density == (was + 1) mod 4
    runCmd("layout normal")
    check density == 1 and "normal" in statusMessage
    let normalRh = rh
    runCmd("layout light")
    let lightRh = rh
    runCmd("layout dense")
    let denseRh = rh
    layoutPanes(1600)
    check layoutTopY == barHeight() and chromeHeight() == 0     # dense and insane: no header, no status line
    runCmd("layout light")
    layoutPanes(1600)
    check layoutTopY == rh + barHeight() and chromeHeight() == rh
    runCmd("layout dense")
    runCmd("layout insane")
    check density == 3 and lightRh > normalRh and lightRh < normalRh * 1.3 and normalRh > denseRh and denseRh > rh   # DirectWrite is up since the picture test above
    for name in Densities:                                       # typed on the command line, from every layout
      for start in Densities:
        runCmd("layout " & start)
        keys(":layout " & name)
        appChar(13)
        check density == Densities.find(name)
    runCmd("layout insane")
    runCmd("layout nonsense")
    check density == 3 and "layout: insane" in statusMessage
    runCmd("layout " & Densities[was])

  test "a click below the panes selects nothing":
    reset()
    layoutStoriesWidth = 1000; layoutListY = rh * 2; layoutBottomY = rh * 3
    appClick(300, rh * 3.5, false)                           # would be the second headline
    check selectedStoryIndex == 0
    layoutBottomY = 0
    appClick(300, rh * 3.5, false)
    check selectedStoryIndex == 1

suite "app: SOURCES order":
  test "feeds without a folder come before all folders, inside a folder its subfolders come first":
    reset()
    let top = testDb.addFolder("AAA folder")
    let sub = testDb.addFolder("Sub", top)
    let inTop = testDb.addFeed("https://s1.example/rss", "Zulu in folder", top)
    let inSub = testDb.addFeed("https://s2.example/rss", "Yankee in sub", sub)
    reloadCounts()
    let labels = nav.mapIt(it.label)
    check labels[0 .. 1] == @["ALL", "★ STARRED"]
    check labels.find("Alpha") < labels.find("AAA folder") and labels.find("Beta") < labels.find("AAA folder")
    check labels.find("AAA folder") < labels.find("Sub") and labels.find("Sub") < labels.find("Zulu in folder")
    testDb.exec("DELETE FROM feed WHERE id IN (" & $inTop & "," & $inSub & ")")
    testDb.deleteFolder(top)
    reloadCounts()

  test "the file watcher finds its names in a batch of directory changes":
    proc entry(name: string, last: bool): seq[DWORD] =   # FILE_NOTIFY_INFORMATION as Windows lays it out
      ## One entry of a change batch.
      ## Input:  name: the file's name; last: no entry follows
      ## Output: the entry in DWORDs
      result = @[DWORD(0), DWORD(3), DWORD(name.len * 2)]
      for i in countup(0, name.high, 2):
        result.add DWORD(ord(name[i]) or (if i < name.high: ord(name[i + 1]) shl 16 else: 0))
      if not last: result[0] = DWORD(result.len * 4)
    let batch = entry("other.tmp", false) & entry("feeds.json", true)
    check namesAny(batch, batch.len * 4, @["feeds.json"]) and namesAny(batch, batch.len * 4, @["x", "other.tmp"])
    check not namesAny(batch, batch.len * 4, @["feeds.jso"])
    check namesAny(batch, 0, @["x"])   # overflow: anything may have changed

close(testDb)
removeDir(dir)
