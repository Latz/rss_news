## Tests of the window's logic: SOURCES keys, pictures.
## Included by test_app.nim, which sets up the database and the shared state.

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
