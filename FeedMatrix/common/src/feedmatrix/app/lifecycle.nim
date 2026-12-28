## Start and end of the program's logic, and what the system tells it in between: scale, theme, changed files.
##
## Input:  the open database, the data folder and the path of the feed state file (appInit); the display scale; an OPML path.
## Output: the shared state filled from the database, settings.json and feeds.json, the first story list, the clock timer, file
##         watch and feed link started; appFont: name and pixel size of the font. appShutdown saves the settings.
from std/os import `/`, fileExists
from std/times import epochTime
import feedlink
import store/store
import win
import ../state/state, ../model/model, ../readtext/pictures, ../fetching/fetching
import ../commands/commands
from ../prefs/theme import AutoTheme

proc appInit*(openedDatabase: PDb, dir, feedState: string) =
  ## The program starts: takes the store, loads settings and feeds.json and builds the first lists.
  ## Input:  openedDatabase: the store; dir: the data folder; feedState: path of the fetcher's state file
  ## Output: the shared state ready for the first frame; feeds.json written if it was missing
  database = openedDatabase
  workDir = dir
  stateFile = feedState
  prefsPath = dir / "settings.json"
  feedsPath = dir / "feeds.json"
  setPictureCache(dir / "images")
  loadPrefs()
  if fileExists(feedsPath): reloadFeedsFile(startup = true)
  else: writeFeedsFile()
  reloadCounts()
  recomputeHeat()
  rebuildView(0)
  focus = pSources   # the arrows move the restored feed at once; j/k still go to the headlines

proc appFont*(dpi: float32): (string, float32) =
  ## The font the window has to create.
  ## Input:  dpi: the screen's scale factor, 1 = 96 dpi
  ## Output: font name and size in points times the scale; dpiScale set
  dpiScale = dpi
  (fontName, float32(fontPt) * dpiScale)

proc appSetDpi*(scale: float32) =
  ## The window moved to a screen with another scale.
  ## Input:  scale: the new scale factor, 1 = 96 dpi
  ## Output: dpiScale and the font set anew
  dpiScale = scale
  applyFont()

proc appShown*() =
  ## The window is visible: clock timer and the feed link. Its first event starts the own fetching when no daemon runs.
  ## Input:  none (data folder and daemon settings of the shared state)
  ## Output: timer, file watch and feed link started
  startedAt = epochTime()
  setTimer(ClockTimer, 30_000)
  watchFiles(workDir, @["settings.json", "feeds.json"])
  startLink(linkConfig())
  daemonWatch()

proc appFilesChanged*() =
  ## One of the watched files changed (WM_FILECHANGED); an editor writes in several steps, so wait a moment.
  ## Input:  none
  ## Output: FileTimer set; appTimer reads the files when it fires
  setTimer(FileTimer, FileSettleMs)

proc appSystemThemeChanged*() =
  ## The desktop switched light / dark or its accent colour: theme "auto" follows.
  ## Input:  none (themeName)
  ## Output: the colours set anew, only with theme "auto"
  if themeName == AutoTheme: setTheme(AutoTheme)

proc appImport*(path: string) =
  ## `--import-opml <file>` handed over by a second start (Linux: the running instance does the import).
  ## Input:  path: the OPML file
  ## Output: the feeds imported (importCmd), a repaint request
  importCmd(@[path])
  invalidate()

proc appShutdown*() =
  ## The window closes: credits the reading time, saves the last source and stops the link thread.
  ## Input:  none (the shared state)
  ## Output: settings.json written, the clock timer and the thread ended
  killTimer(ClockTimer)
  creditDwell()
  if selectedNavIndex < nav.len:
    lastSource = sourceKey(nav[selectedNavIndex])
    savePrefs()
  stopLink()   # the thread only; the daemon keeps running for the other programs
