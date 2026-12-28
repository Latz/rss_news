## Tests of the window's logic: helpers.
## Included by test_app.nim, which sets up the database and the shared state.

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

  test "fit cuts by runes and marks the cut":
    check fit("abc", 0) == "" and fit("abc", 3) == "abc" and fit("äöü", 3) == "äöü"
    check fit("abcd", 1) == "…" and fit("abcd", 3) == "ab…"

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
