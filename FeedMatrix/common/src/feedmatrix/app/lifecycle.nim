## Start and end of the program's logic, and what the system tells it in between: scale, theme, changed files.
##
## Input:  the open database, the data folder and the path of the feed state file (appInit); the display scale; an OPML path.
## Output: the shared state filled from the database, settings.json and feeds.json, the first story list, the clock timer, file
##         watch and feed link started; appFont: name and pixel size of the font. appShutdown saves the settings.
from std/os import `/`, fileExists
import feedlink
import store/store
import win
import ../state/state, ../model/model, ../readtext/pictures, ../fetching/fetching
import ../commands/commands
from ../prefs/theme import AutoTheme

proc appInit*(openedDatabase: PDb, dir, feedState: string) =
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
  dpiScale = dpi
  (fontName, float32(fontPt) * dpiScale)

proc appSetDpi*(scale: float32) =
  dpiScale = scale
  applyFont()

proc appShown*() =
  ## The window is visible: clock timer and the feed link. Its first event starts the own fetching when no daemon runs.
  setTimer(ClockTimer, 30_000)
  watchFiles(workDir, @["settings.json", "feeds.json"])
  startLink(linkConfig())
  daemonWatch()

proc appFilesChanged*() =
  ## One of the watched files changed (WM_FILECHANGED); an editor writes in several steps, so wait a moment.
  setTimer(FileTimer, FileSettleMs)

proc appSystemThemeChanged*() =
  ## The desktop switched light / dark or its accent colour: theme "auto" follows.
  if themeName == AutoTheme: setTheme(AutoTheme)

proc appImport*(path: string) =
  ## `--import-opml <file>` handed over by a second start (Linux: the running instance does the import).
  importCmd(@[path])
  invalidate()

proc appShutdown*() =
  killTimer(ClockTimer)
  creditDwell()
  if selectedNavIndex < nav.len:
    lastSource = sourceKey(nav[selectedNavIndex])
    savePrefs()
  stopLink()   # the thread only; the daemon keeps running for the other programs
