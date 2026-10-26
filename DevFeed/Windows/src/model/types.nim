import std/tables

type
  FeedItemType* = enum
    fitArticle, fitReleaseNote, fitCVE, fitCommit

  Article* = object
    id*: string               ## hash-like ID (e.g. "a8f3b11")
    title*: string
    teaser*: string
    contentMarkdown*: string
    rawCodeBlocks*: seq[string]
    url*: string
    feedUrl*: string          ## owning feed (key into DevFeedState.feeds)
    publisher*: string
    author*: string
    publishedAt*: int64
    category*: string
    readStatus*: bool
    bookmarked*: bool
    itemType*: FeedItemType

  Feed* = object
    url*: string
    fileName*: string         ## shown in the explorer, e.g. "martin-fowler.rss"
    kind*: string             ## "rss" | "atom" | "xml"

  FeedFolder* = object
    name*: string
    feedUrls*: seq[string]
    subfolders*: seq[FeedFolder]

  WorkspaceConfig* = object
    themeName*: string
    editorFont*: string
    fontSize*: float32
    vimMode*: bool
    autoRefreshIntervalMinutes*: int
    rootFolder*: FeedFolder

  Pane* = enum
    paneSidebar, paneList, paneEditor

  DevFeedState* = object
    config*: WorkspaceConfig
    activeTabId*: string
    openTabs*: seq[string]    ## active Article IDs
    focusedPane*: Pane
    sidebarWidth*: float32
    bottomPanelHeight*: float32
    isBottomPanelOpen*: bool
    isCommandPaletteOpen*: bool
    articles*: Table[string, Article]
    feeds*: Table[string, Feed]

proc fnv7*(text: string): string =
  ## 7-hex-digit git-style short hash.
  var h = 0xcbf29ce484222325'u64
  for character in text:
    h = (h xor uint64(ord(character))) * 0x100000001b3'u64
  const hex = "0123456789abcdef"
  result = newString(7)
  for i in 0 ..< 7:
    result[i] = hex[int((h shr (i * 4)) and 15)]
