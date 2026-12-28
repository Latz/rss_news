## Tests of the window's logic: mouse mode, SOURCES order.
## Included by test_app.nim, which sets up the database and the shared state.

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
