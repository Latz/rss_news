## reader2's settings: `key=value` lines in settings.txt next to the database (unknown keys survive a save), and what
## the settings window's OK does with the feed list. The token is stored DPAPI-encrypted for the Windows user.
import std/[os, strutils, tables, sets]
import feedcore/feedrules
import feedbackend
import winsys
import store, queries

type DaemonSettings* = object
  setting*: DaemonSetting          ## dsAuto = local daemon when it runs, dsNever = own fetching, dsRemote = external
  url*, token*: string
  insecure*: bool

proc settingsPath(workDir: string): string = workDir / "settings.txt"

proc readSettings*(workDir: string): OrderedTable[string, string] =
  try:
    for line in readFile(settingsPath(workDir)).splitLines():
      let at = line.find('=')
      if at > 0: result[line[0 ..< at].strip()] = line[at + 1 .. ^1].strip()
  except CatchableError: discard   # no file yet: defaults

proc writeSettings*(workDir: string, values: OrderedTable[string, string]) =
  var text = ""
  for key, value in values: text.add key & "=" & value & "\n"
  writeFile(settingsPath(workDir), text)

proc normalizeDaemonUrl*(url: string): string =
  ## "host:8765" -> "http://host:8765"; trailing slashes (and a pasted "/rpc") are dropped. "" stays "".
  result = url.strip()
  if result.len == 0: return
  while result.endsWith("/"): result.setLen(result.len - 1)
  if result.endsWith("/rpc"): result.setLen(result.len - 4)
  if "://" notin result: result = "http://" & result

proc loadDaemonSettings*(workDir: string): DaemonSettings =
  let values = readSettings(workDir)
  result.setting = case values.getOrDefault("feedDaemon")
                   of "never": dsNever
                   of "remote": dsRemote
                   else: dsAuto
  result.url = values.getOrDefault("daemonUrl")
  result.token = unprotectSecret(values.getOrDefault("daemonToken"))
  result.insecure = values.getOrDefault("daemonInsecure") == "1"

proc saveDaemonSettings*(workDir: string, daemon: DaemonSettings) =
  var values = readSettings(workDir)
  values["feedDaemon"] = ["auto", "never", "remote"][ord(daemon.setting)]   # DaemonSetting order: dsAuto, dsNever, dsRemote
  values["daemonUrl"] = normalizeDaemonUrl(daemon.url)   # kept when switched off, so the address is not lost
  values["daemonToken"] = protectSecret(daemon.token)
  values["daemonInsecure"] = if daemon.insecure: "1" else: "0"
  writeSettings(workDir, values)

type
  Layout* = enum
    lyColumns = "columns"      ## SOURCES | STORIES | READ
    lyTitles = "titles"        ## SOURCES | a wide title list; a story opens in place of the list
    lyMagazine = "magazine"    ## SOURCES | cards with thumbnail, title and teaser | READ

  Column* = enum
    ## The parts of the main window with a font of their own (settings.txt key prefix).
    colSources = "sources"     ## SOURCES: folders and feeds
    colStories = "stories"     ## STORIES: the title list / the magazine cards / the grid
    colReading = "reading"     ## READ: headline and article text

  ColumnFont* = object
    font*: string              ## a name of ReadingFonts
    size*: int                 ## pixels

  LookSettings* = object
    ## Tab "Darstellung".
    showImages*: bool          ## pictures of the story in the reading pane (and the magazine's thumbnails)
    pageText*: bool            ## load the article page for the text when the feed carries only a teaser
    layout*: Layout
    fonts*: array[Column, ColumnFont]
    wrapHeadlines*: bool       ## reader only: a long headline continues on a second line
    denseDisplay*: bool        ## reader only: tighter rows in every pane (Displays[1])
    feedBars*: bool            ## reader only: 24-hour bars next to each feed in SOURCES
    rankFeeds*: bool           ## reader only: feeds used often move up in their folder
    markAboveRead*: bool       ## reader only: a click on a headline marks the headlines above it read
    lineSpacing*: int          ## article text, percent of the font size (100 = tight)
    navCols*: int              ## reader only: width of the feed list, in characters
    readPct*: int              ## reader only: width of the READ pane, percent of the room right of the feed list
    blindSearch*: string       ## reader only: one of BlindSearches
    theme*: string             ## reader only: one of Themes
    readView*: string          ## reader only: READ's default view, one of ReadViews

const
  NavCols* = 20 .. 60
  ReadPcts* = 30 .. 80
  BlindSearches* = ["off", "fast", "standard", "full"]   ## reader :add on a site without feed links: how many well-known paths are tried
  Themes* = ["blue-dark", "violet-dark", "teal-dark", "grass-dark", "amber-dark",
             "blue-light", "violet-light", "teal-light", "grass-light", "amber-light"]   ## reader colour themes (palettes in reader/theme.nim)
  Displays* = ["Normal display", "Dense display"]   ## reader: row spacing, index = ord(denseDisplay)
  ReadViews* = ["auto", "feed", "text", "story"]   ## reader: what READ shows (the program picks / feed text / page text / page with pictures)
  FontDir = r"C:\Windows\Fonts"
  ReadingFonts* = [("Segoe UI", "segoeui.ttf"), ("Georgia", "georgia.ttf"), ("Cambria", "cambria.ttc"),
                   ("Calibri", "calibri.ttf"), ("Verdana", "verdana.ttf"), ("Constantia", "constan.ttf"),
                   ("Times New Roman", "times.ttf"), ("Consolas", "consola.ttf")]
  FontSizes* = 12 .. 28
  LineSpacings* = 100 .. 220
  NormalFont* = ColumnFont(font: "Segoe UI", size: 17)   ## the rest of the window

proc defaultLook*(): LookSettings =
  LookSettings(showImages: true, pageText: true, layout: lyColumns, fonts: [NormalFont, NormalFont, NormalFont],
               lineSpacing: 145)

proc availableFonts*(): seq[string] =
  ## The reading fonts installed on this PC.
  for (name, file) in ReadingFonts:
    if fileExists(FontDir / file): result.add name

proc fontFile*(name: string): string =
  ## Path of a reading font; the first one (Segoe UI) for an unknown name.
  for (fontName, file) in ReadingFonts:
    if fontName == name: return FontDir / file
  FontDir / ReadingFonts[0][1]

proc loadLook*(workDir: string): LookSettings =
  ## Keys per column: <column>Font, <column>Size (sourcesFont, storiesSize, readingFont, ...).
  result = defaultLook()
  let values = readSettings(workDir)
  result.showImages = values.getOrDefault("showImages", "1") != "0"
  result.pageText = values.getOrDefault("pageText", "1") != "0"
  for layout in Layout:
    if values.getOrDefault("layout") == $layout: result.layout = layout
  for column in Column:
    for (name, _) in ReadingFonts:
      if values.getOrDefault($column & "Font") == name: result.fonts[column].font = name
    try:
      result.fonts[column].size = clamp(parseInt(values.getOrDefault($column & "Size", $NormalFont.size)), FontSizes.a, FontSizes.b)
    except ValueError: discard
  try: result.lineSpacing = clamp(parseInt(values.getOrDefault("lineSpacing", $result.lineSpacing)), LineSpacings.a, LineSpacings.b)
  except ValueError: discard

proc saveLook*(workDir: string, look: LookSettings) =
  var values = readSettings(workDir)
  values["showImages"] = if look.showImages: "1" else: "0"
  values["pageText"] = if look.pageText: "1" else: "0"
  values["layout"] = $look.layout
  for column in Column:
    values[$column & "Font"] = look.fonts[column].font
    values[$column & "Size"] = $look.fonts[column].size
  values["lineSpacing"] = $look.lineSpacing
  writeSettings(workDir, values)

proc feedRows*(db: PDb): seq[FeedRow] =
  for f in db.feedInfos(): result.add FeedRow(url: f.url, name: f.title, enabled: true)

proc applyFeedRows*(db: PDb, rows: seq[FeedRow]) =
  ## The edited list becomes reader2's: new feeds added, names taken over, feeds that were deleted or switched off
  ## removed together with their stories (reader2 has no "off" state for a feed).
  var keep = initHashSet[string]()
  let rename = db.prepare("UPDATE feed SET title = ?2 WHERE url = ?1 AND ?2 <> ''")
  defer: finalize(rename)
  for row in rows:
    if not row.enabled: continue
    keep.incl row.url
    discard db.addFeed(row.url, row.name)
    rename.reset(); rename.bindText(1, row.url); rename.bindText(2, row.name); discard rename.step()
  let drop = db.prepare("DELETE FROM feed WHERE id = ?1")
  defer: finalize(drop)
  for f in db.feedInfos():
    if f.url notin keep:
      drop.reset(); drop.bindInt(1, f.id); discard drop.step()
