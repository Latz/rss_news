## What differs between the programs built on this shared code: data folder, daemon id, user agent.
## Each program calls `setAppInfo` once at startup; afterwards the value is only read (also from threads).

type AppInfo* = object
  name*: string          ## display name, e.g. "PaperRadar"
  dataDirName*: string   ## folder below %APPDATA%
  dbFileName*: string    ## database file inside it
  daemonAppId*: string   ## registration name at the feed daemon
  userAgent*: string

var current: AppInfo

proc setAppInfo*(info: AppInfo) =
  doAssert info.name.len > 0 and info.dataDirName.len > 0 and info.dbFileName.len > 0 and info.daemonAppId.len > 0
  current = info

proc appInfo*(): AppInfo =
  {.cast(gcsafe).}:
    doAssert current.name.len > 0, "setAppInfo must be called before the shared modules are used"
    result = current
