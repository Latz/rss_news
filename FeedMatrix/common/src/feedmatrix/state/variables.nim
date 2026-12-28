## The variables every part of the program shares (module-level, SignalGrid style): database, lists, selection, READ, fetching,
## look, layout of the last frame, picker.
##
## Input:  none; the other modules set them, saving fills the settings among them.
## Output: the variables with their values at the start.
import std/[sets, tables]
import store/store, queries/queries, grid
import reader2/settings
import ../cmdline/cmdline, ../prefs/prefs, ../prefs/language
from feedseeker import FoundFeed
import types

var
  database*: PDb
  workDir*, stateFile*: string
  prefsPath*, feedsPath*: string  # settings.json and feeds.json in workDir
  prefsSeen*, feedsSeen* = ""        # their text as last written or read here: a file event with this text is our own
  feedsFileWins* = false             # feeds.json was edited while FeedMatrix was closed: the daemon gets its list, not the other way
  feedList*: seq[FeedInfo]
  feedTitles*: seq[string]       ## the titles of feedList, for the suggestions of the command line (no copy per frame)
  folderList*: seq[FolderInfo]
  folderNames*: seq[string]      ## the names of folderList, for the :add suggestion
  nav*: seq[NavRow]
  selectedNavIndex*, firstVisibleNavIndex*, selectedStoryIndex*, firstVisibleStoryIndex* = 0
  view*: seq[StoryRow]
  viewLimit* = ListStep           # how many stories `view` asks the database for (model/storylist: growView)
  moreStories* = false            # there are more than that
  viewKey* = ""                   # source, search and filter `view` was built for (rebuildView keeps read rows while it stays)
  starred*, later* = 0
  collapsed*: HashSet[int64]      # folder ids closed in SOURCES (`z`, `Z`), kept in settings.json
  muted*: seq[string]             # :mute words (kept in settings.json): their headlines are hidden and marked read
  alerts*: HashSet[string]        # addresses of the feeds whose new stories are announced (`:alert`, kept in settings.json)
  savedSearches*: seq[SavedSearch]   # `/words > name` (kept in settings.json): the rows under / SEARCH
  searchCounts*: Table[int64, int]   # unread stories each saved search finds, by its id; 0: all of them together
  searchesStale* = true           # searchCounts are to be made again (fetching/searchcounting)
  pickerMenu*: seq[proc ()]       # the picker is a feed's right-click menu: what each entry does (empty = no menu)
  pickerMenuX*, pickerMenuY*: float32   # where the right click was: the menu opens beside it; < 0: in the middle of the window
  pickerNote* = ""                # a second line under the menu's title (the address of the feed to delete)
  pickerGo* = false               # the picker lists feeds to go to (:stale), not feeds to add
  pickerStories*: seq[int64]      # the picker lists new alert stories to go to: the id of each entry (empty = something else)
  pickerDel* = false              # the picker lists feeds of the same name, one to delete (:del, right-click menu); `kind` is the folder
  focus* = pStories
  mode* = mNormal
  query*, commandText*, statusMessage* = ""
  showHelp* = false
  helpAbout* = false             # the help box shows :about instead of the keys
  unreadOnly* = true             # `u`: hide read headlines
  hideEmpty* = true              # `e`: hide feeds without unread headlines and folders without unread feeds
  showRead* = true
  sortCol* = scNone
  sortRev* = false
  pending*: Pending
  heatMap*: Heat
  storiesPerHour*: array[grid.Hours, int]
  lastMinute* = -1'i64
  # READ pane
  readFor* = 0'i64                # story shown, 0 = none
  readRow*: StoryRow
  body*: StoryBody
  leadPicture* = ""                # the feed's own picture of the story shown ("" = none)
  full* = ""                       # page text from the text loader / cache
  loadedPageLinks*: seq[string]          # the address of each link mark in `full` ("" = none)
  shownLinks*: seq[string]               # the address of each link shown in READ, [n] = shownLinks[n-1] ("" = none)
  loading* = false
  readWrapped*: seq[RLine]
  readKey* = ""                    # what readWrapped were built for
  readFirstVisibleLine* = 0
  markFrom*, markTo*: tuple[row, col: int]   # text marked with the mouse in READ: from gap to gap (row of readWrapped), either order
  lineMark* = false                # `V`: marking whole lines with the keyboard, from markAnchor to markCursor (rows of readWrapped)
  markAnchor*, markCursor* = 0
  storyMarkId* = 0'i64             # `V` in STORIES: the story the marked range starts at (to the selected one), 0 = no range
  cmdHistory*, searchHistory*: seq[string]   # entered `:` lines and searches, this session
  historyAt* = -1                  # the history entry shown in the line, -1 = not browsing
  historyDraft* = ""               # what was typed before browsing
  jumps*: Jumps                    # Ctrl-o / Ctrl-i
  requested*: HashSet[int64]      # story ids queued for the text loader
  picked* = false                 # the user moved to a story: shown in READ, it counts as read (not the automatic first one)
  # fetching
  refreshing* = false
  iconTurnUntil* = 0.0            # epochTime: the icon's colours turn until then (new stories from the daemon), or while refreshing
  seekSite* = ""                  # the site :add is looking for feeds on (status line)
  refreshInfo* = ""                # progress of the own fetching, in the top strip (the status line stays for messages)
  lastRefresh* = 0.0
  startedAt* = 0.0                # epochTime the window was first shown
  reloadPending* = false          # new stories arrived while fetching, the lists are reloaded at most every ReloadEverySec
  lastReload* = 0.0
  daemon*: DaemonSettings
  daemonRowid* = 0'i64
  feedStatus* = ""
  daemonMark* = ""                # feeds with a later last_fetch were fetched since the last look (daemon time "2026-11-21T17:09:58Z", UTC); starts at the program's start
  daemonFetched* = 0              # feeds the daemon fetched in the current burst
  daemonNew* = 0                  # stories it handed over in the current burst
  daemonShownUntil* = 0.0         # epochTime: the header counter shows until then; it grows while the daemon works
  # look
  defaultView* = rvAuto          # READ's view of the feeds without their own (Settings, :view default, settings.json)
  wrapHeadlines* = false         # a headline continues on a second line (list rows are two lines high)
  languageName* = AutoLanguage    # :settings language (settings.json "language"); changed with model.setLanguage
  density* = 1                   # row spacing in every pane: index into Densities (:layout, Settings, settings.json "layout")
  feedBars* = false              # 24-hour bars next to each feed in SOURCES
  rankFeeds* = false             # feeds used often move up in their folder (settings.json / Settings)
  showErrors* = true             # the ⚠ ERRORS group is listed (:settings errors on|off, settings.json)
  featuredCount* = FeaturedCount # feeds listed under ★ FEATURED (:settings featured N, settings.json)
  markAboveRead* = false         # a click on a headline marks the headlines above it read (settings.json / Settings)
  rankSnap*: Table[int64, float]  # feed rank as of start / last switch: the order stays put while clicking around
  featuredSnap*: Table[int64, float]  # ★ FEATURED members of that snapshot: feed -> rank / stories of the last 30 days
  selMouse* = false              # the selected headline was picked with the mouse (a click counts, not the reading time)
  selSince* = 0.0                # epoch time the selected headline was selected (reading time)
  navCols* = 32                  # feed list width in characters (drag the border or Settings)
  readPct* = 55                  # READ pane, percent of the room right of the feed list
  fetchWorkers* = 16             # parallel fetch threads of the own fetcher (settings.json only)
  blindSearch* = "standard"      # :add, blind search depth (settings.json only)
  themeName* = Themes[0]         # colour theme (:theme, Settings, settings.json)
  lastSource* = "all"            # SOURCES row to select at start, written at exit
  shownSource* = ""              # sourceKey of the source listed now
  dragging* = 0                  # 1: dragging the border of the feed list, 2: the border of READ, 3: the STORIES scrollbar, 6: marking text in READ
  fontName* = DefaultFont
  fontPt* = DefaultPt
  dpiScale* = 1'f32
  # layout of the last frame (mouse)
  layoutWidth*, layoutNavWidth*, layoutStoriesX*, layoutStoriesWidth*, layoutReadX*, layoutTopY*, layoutListY*: float32
  layoutListRows*, layoutNavRows*, layoutReadRows* = 0
  layoutListHeight*: float32               # height of the story rows area
  layoutBottomY*: float32                  # where the panes end (bottom button bar / status line; 0 = not drawn yet)
  listFree*, navFree*: bool       # scrolled with the wheel: the list stays where it is until the selection moves
  layoutTitleChars* = 0                # headline width in characters (decides one or two lines when wrapping)
  hoverRow* = -1
  hoverLink* = 0                 # the READ link under the mouse (its address shows in the status line), 0 = none
  hoverText* = ""                # what the status line says about the button, feed, cut headline or picture under the mouse
  hoverAt* = 0.0                 # epochTime the mouse came onto it: the newer of hover and message is shown
  statusSeen* = ""               # statusMessage as the status line last saw it ...
  statusAt* = 0.0                # ... and since when (it shows MessageSecs, then the line is free again)
  mouseMode* = false             # button bars above and below the panes (F11, :mouse, settings.json)
  imagesAll* = false             # every feed shows pictures; the setting per feed stays for when this goes off
  buttons*: seq[Button]           # the buttons of the last frame
  hoverButton* = -1
  deleting*: NavRow               # :del waits for `y`: the feed or folder to delete (kind nkAll = nothing asked)
  picker*: seq[FoundFeed]         # :add found several feeds on a site: the choice (empty = closed)
  pickerSel* = 0
  pickerX*, pickerY*, pickerWidth*: float32   # the picker's first row and width as last drawn (for clicks)
  pickerTop*, pickerRows* = 0                 # the first shown entry and how many are shown
  pickerSite* = ""
  pickerFill* = ""                # Tab found several names: the command line before the name ("" = the :add picker)
  seekFolder* = ""                # :add's folder name, applied once the search is done
  seekInto* = 0'i64               # the folder selected when :add was typed
