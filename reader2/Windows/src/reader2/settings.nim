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

proc loadShowImages*(workDir: string): bool =
  ## "Bilder anzeigen" (tab Darstellung): pictures of the story in the reading pane; on unless switched off.
  readSettings(workDir).getOrDefault("showImages", "1") != "0"

proc saveShowImages*(workDir: string, on: bool) =
  var values = readSettings(workDir)
  values["showImages"] = if on: "1" else: "0"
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
