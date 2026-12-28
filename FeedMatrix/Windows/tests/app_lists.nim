## Tests of the window's logic: navigation, layout, search, saved searches.
## Included by test_app.nim, which sets up the database and the shared state.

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
