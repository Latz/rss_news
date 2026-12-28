## Tests of the window's logic: reading state, hiding what is read, vim keys, :settings.
## Included by test_app.nim, which sets up the database and the shared state.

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
