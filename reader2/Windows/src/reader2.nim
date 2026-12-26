## reader2 (Windows) entry point: opens the database and the main window, then runs the message loop.
## `reader2.exe --import-opml <file>` imports the feeds of an OPML file and exits.
import std/os
import winim/lean
import feedcore/appdata
import store/store, opml/opml, fulltext
import reader2/ui

proc say(text: string) =
  ## Writes to the console the program was started from; a GUI exe has none by default.
  discard AttachConsole(ATTACH_PARENT_PROCESS)
  var h = GetStdHandle(STD_OUTPUT_HANDLE)
  if h == 0 or h == INVALID_HANDLE_VALUE:
    h = CreateFileW(newWideCString("CONOUT$"), GENERIC_WRITE, FILE_SHARE_WRITE, nil, OPEN_EXISTING, 0, 0)
  var written: DWORD
  let line = text & "\r\n"
  discard WriteFile(h, unsafeAddr line[0], DWORD(line.len), addr written, nil)

proc main() =
  let db = openStore(appDataFile("reader2", "reader2.db"))
  db.ensureCache()
  if paramCount() == 2 and paramStr(1) == "--import-opml":
    try:
      let res = db.importOpml(readFile(paramStr(2)))
      say("imported " & $res.feeds & " feeds, " & $res.folders & " new folders, " & $res.skipped & " skipped")
    except CatchableError as e:
      say("import failed: " & e.msg); close(db); quit(1)
    close(db)
    return
  openMainWindow(db, appDataFile("reader2", "feedstate.json"), proc () = PostQuitMessage(0))
  var msg: MSG
  while GetMessageW(addr msg, 0, 0, 0) > 0:
    discard TranslateMessage(addr msg)
    discard DispatchMessageW(addr msg)
  close(db)

when isMainModule:
  main()
