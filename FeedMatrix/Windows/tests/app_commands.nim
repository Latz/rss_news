## Tests of the window's logic: commands, settings.json and feeds.json.
## Included by test_app.nim, which sets up the database and the shared state.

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
