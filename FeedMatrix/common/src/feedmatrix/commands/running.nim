## Runs an entered `:` line: looks the command up by its name and calls it.
##
## Input:  the line, with or without its ':'.
## Output: whatever the command does; a status message for an unknown one.
import std/[strutils, tables]
import win
from logwin import openLogWindow
import ../cmdline/cmdline
import ../state/state, ../model/model, ../fetching/fetching
import adding, alertswitch, appearance, deletion, feedinfo, folders, muting, navigation, opmlfiles, readviews, renaming, simplesettings
import gettext_i18n

useDomain "feedmatrix"

proc showHelpBox(about: bool) =
  ## Opens the help, or the "about" text in the same box.
  ## Input:  about: true = the "about" text
  ## Output: helpAbout, showHelp
  helpAbout = about
  showHelp = true

type CommandProc = proc (args: seq[string]) {.nimcall.}

let commandProcs: Table[string, CommandProc] = {
  "q": CommandProc(proc (_: seq[string]) = quitApp()),
  "quit": CommandProc(proc (_: seq[string]) = quitApp()),
  "add": CommandProc(addFeedCmd),
  "del": CommandProc(delCmd),
  "ren": CommandProc(renCmd),
  "mv": CommandProc(mvCmd),
  "stats": CommandProc(statsCmd),
  "folder": CommandProc(folderCmd),
  "import": CommandProc(importCmd),
  "export": CommandProc(exportCmd),
  "go": CommandProc(goCmd),
  "log": CommandProc(proc (_: seq[string]) = openLogWindow()),
  "site": CommandProc(siteCmd),
  "stale": CommandProc(staleCmd),
  "mute": CommandProc(muteCmd),
  "unmute": CommandProc(unmuteCmd),
  "font": CommandProc(fontCmd),
  "view": CommandProc(viewCmd),
  "reload": CommandProc(proc (_: seq[string]) = reloadPageCmd()),
  "theme": CommandProc(themeCmd),
  "read": CommandProc(proc (_: seq[string]) = markViewRead()),
  "refresh": CommandProc(proc (_: seq[string]) = refreshNow()),
  "settings": CommandProc(settingsCmd),
  "language": CommandProc(proc (args: seq[string]) = settingsCmd(@["language"] & args)),
  "help": CommandProc(proc (_: seq[string]) = showHelpBox(about = false)),
  "about": CommandProc(proc (_: seq[string]) = showHelpBox(about = true)),
  "alert": CommandProc(alertCmd),
  "images": CommandProc(imagesCmd),
  "mouse": CommandProc(mouseCmd),
  "layout": CommandProc(layoutCmd),
  "r": CommandProc(proc (_: seq[string]) =
    markFeedRead()
    dropHidden())}.toTable

proc runCmd*(line: string) =
  ## Runs an entered `:` line.
  ## Input:  line: the line, with or without the colon
  ## Output: what the command does; statusMessage for an unknown one
  let (name, args) = parseCommand(line)
  if name.len == 0: return
  if name in commandProcs: commandProcs[name](args)
  else:
    # :7r = the key `7R`: older than 7 days read; unlike the key, the read headlines leave the list at once
    if name.len > 1 and name[^1] == 'r' and name[0 ..< ^1].allCharsInSet(Digits):
      markFeedRead(try: parseInt(name[0 ..< ^1]) except ValueError: 0)
      dropHidden()
    else: statusMessage = tr("unknown command: $1", [name])
