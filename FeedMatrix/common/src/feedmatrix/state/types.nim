## The constants and types every part of the program shares: timers, limits, keys, rows of SOURCES and READ, modes, panes.
##
## Input:  none.
## Output: the declarations; nothing is stored here (see variables).
import gfx

const
  AppId* = "feedmatrix"                # feeddaemon app id
  ClockTimer* = 1
  RefreshTimer* = 2
  FileTimer* = 3                  # settles a burst of file events before settings.json / feeds.json are read
  SeekTimer* = 4                  # turns the spinner while :add looks for feeds
  SearchTimer* = 5                # the live search runs when typing pauses
  IconTimer* = 6                  # the next colour frame of the program icon while fetching
  DaemonTimer* = 8                # asks the daemon for its feed info every 2 s while it is fetching (header counter)
  MessageTimer* = 7               # a status line message has been shown MessageSecs: the line is free again
  MessageSecs* = 5.0
  SearchDelayMs* = 150
  ErrorsFoldId* = -1'i64          # `collapsed` entry of the ⚠ ERRORS group (folder ids are > 0)
  FeaturedFoldId* = -2'i64        # `collapsed` entry of the ★ FEATURED group
  SearchFoldId* = -3'i64          # `collapsed` entry of the / SEARCH group
  FeaturedMinRank* = 0.5         # rankFeeds: a feed needs this much use (rank) to be considered for ★ FEATURED
  FeaturedCounts* = 0 .. 50       # range of :settings featured N (0: no ★ FEATURED group)
  FeaturedCount* = 10            # ... and the best of them by rank per story of the last 30 days are listed
  ListStep* = 300           # headlines a list starts with; doubled whenever its end comes near
  FileSettleMs* = 300
  AutoRefreshSec* = 15 * 60
  ReloadEverySec* = 3.0
  StartSecs* = 60.0               # new alert stories of a fetch in the first minute open a window instead of a system message
  Prefetch* = 2                   # stories after the selected one whose page is loaded ahead
  ReadingPriority* = -10          # text loader: the selected story first, then the ones after it
  FeedFullChars* = 1200           # a feed text this long is the article itself; shorter ones are teasers
  MaxReadBytes* = 60_000
  DwellSecs* = 5.0                # a headline selected this long counts as read with attention (feed ranking)
  KeyCols* = 6                    # READ: width of the BY / TIME / ... labels
  AddKey* = '\1'                  # buttons without a normal-mode key: :add, :del, Ctrl-z, F11, F5
  DelKey* = '\2'
  UndoKey* = '\3'
  ModeKey* = '\4'
  RefreshKey* = '\5'

type
  NavKind* = enum nkAll, nkStar, nkLater, nkFeatured, nkErrors, nkSearches, nkAlerts, nkFolder, nkFeed, nkSearch   # up to nkAlerts in the order of Categories; nkSearch: a saved search
  NavRow* = object
    kind*: NavKind
    id*, folderId*: int64
    depth*: int
    label*, url*: string
    unread*: int
    failed*: bool
    inErrors*: bool               # nkFeed: listed under ⚠ ERRORS (the feed also stays in its folder)
    inFeatured*: bool             # nkFeed: listed under ★ FEATURED (the feed also stays in its folder)
    ranked*: bool                 # nkFeed: rankFeeds moved it up (its name in another colour)
    folded*: bool                 # nkFolder: its contents are hidden (`z`)
  Mode* = enum mNormal, mSearch, mCmd
  SortCol* = enum scNone, scAge, scSource, scTitle
  Pane* = enum pSources, pStories, pRead
  Button* = object                # a button of mouse mode as last drawn (hit test)
    x*, y*, w*, h*: float32
    key*: char                    # the normal-mode key it presses, or one of the *Key constants below
    label*: string                # what it does (status line while the mouse is on it)
  RLine* = object                 # one line of the READ pane
    key*, text*: string           # key: a dim label in front ("" = plain line)
    color*: Color
    bold*: bool
    isTitle*: bool                # a line of the story title: clicking it opens the story in the browser
    picture*: string              # a picture starts on this line (its address); blank lines below keep its room
    pictureW*, pictureH*: float32 # its size in the pane
    joins*: bool                  # wrapped on from the line above (copied with a space, not a line break)
