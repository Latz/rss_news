## Tests of the window's logic: undo.
## Included by test_app.nim, which sets up the database and the shared state.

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
