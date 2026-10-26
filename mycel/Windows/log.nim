## Einfaches Datei-Log (%APPDATA%\MyzelReader\myzel.log) fuer Fehler und Diagnose.
import std/[os, times]
import config

const MaxLogBytes = 512 * 1024

proc logLine*(msg: string) =
  ## Haengt eine Zeitstempel-Zeile an das Log an; Fehler beim Schreiben werden
  ## still ignoriert (das Log darf die App nie stoeren). Rotiert ab 512 KB.
  try:
    let path = appDataDir() / "myzel.log"
    createDir(appDataDir())
    if fileExists(path) and getFileSize(path) > MaxLogBytes:
      moveFile(path, path & ".old")
    let file = open(path, fmAppend)
    defer: file.close()
    file.writeLine(now().format("yyyy-MM-dd HH:mm:ss") & "  " & msg)
  except CatchableError:
    discard
