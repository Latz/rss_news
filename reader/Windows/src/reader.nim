## Reader (Windows) entry point: opens the database and the glass main window, then runs the message loop.
## `reader.exe --import-opml <file>` imports the feeds of an OPML file and exits (result on the console it was started from).
import std/os
import winim/lean
import feedcore/appdata
import store, opml
import reader/ui

proc say(text: string) =
  ## Writes to the redirected stdout (pipe/file) or else the console the program was started from; a GUI exe has neither by default.
  discard AttachConsole(ATTACH_PARENT_PROCESS)
  var h = GetStdHandle(STD_OUTPUT_HANDLE)
  if h == 0 or h == INVALID_HANDLE_VALUE:
    h = CreateFileW(newWideCString("CONOUT$"), GENERIC_WRITE, FILE_SHARE_WRITE, nil, OPEN_EXISTING, 0, 0)
  var written: DWORD
  let line = text & "\r\n"
  discard WriteFile(h, unsafeAddr line[0], DWORD(line.len), addr written, nil)

proc importCommand(db: PDb, path: string) =
  try:
    let res = db.importOpml(readFile(path))
    say("imported " & $res.feeds & " feeds, " & $res.folders & " new folders, " & $res.skipped & " skipped")
  except CatchableError as e:
    say("import failed: " & e.msg)
    quit(1)

proc main() =
  let db = openStore(appDataFile("reader", "reader.db"))
  if paramCount() == 2 and paramStr(1) == "--import-opml":
    importCommand(db, paramStr(2))
    close(db)
    return
  openMainWindow(db, appDataFile("reader", "feedstate.json"), proc () = PostQuitMessage(0))
  var msg: MSG
  while GetMessageW(addr msg, 0, 0, 0) > 0:
    discard TranslateMessage(addr msg)
    discard DispatchMessageW(addr msg)
  close(db)

when isMainModule:
  main()
