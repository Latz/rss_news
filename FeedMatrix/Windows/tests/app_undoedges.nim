## Tests of the window's logic: undo edge cases, feed ranking.
## Included by test_app.nim, which sets up the database and the shared state.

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
