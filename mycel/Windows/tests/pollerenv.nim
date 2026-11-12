## Gemeinsame Hilfen fuer t_daemon / t_nodaemon: Poller in einem privaten APPDATA mit Testserver.
import std/[os, times]
import ../[config, db, poller]

proc freshRss*(tag: string): string =
  let stamp = now().utc.format("ddd, dd MMM yyyy HH:mm:ss") & " GMT"
  """<?xml version="1.0"?><rss version="2.0"><channel><title>T</title><link>http://x.example/</link><description>d</description>""" &
  "<item><title>First " & tag & "</title><link>http://x.example/" & tag & "/1</link><guid>" & tag & "1</guid><pubDate>" & stamp & "</pubDate><description>One</description></item>" &
  "<item><title>Second " & tag & "</title><link>http://x.example/" & tag & "/2</link><guid>" & tag & "2</guid><pubDate>" & stamp & "</pubDate><description>Two</description></item>" &
  "</channel></rss>"

proc setupApp*(root: string, feedUrl: string) =
  ## APPDATA zeigt auf `root`: Datenbank, feeds.db des Daemons und Config liegen dort.
  removeDir(root)
  putEnv("APPDATA", root)
  putEnv("XDG_DATA_HOME", root)   # Linux: config.appDataDir liegt dort (nie die echten Daten)
  createDir(appDataDir())
  let db = openDb(dbPath())
  db.migrate()
  db.exec("INSERT INTO feeds (url, title) VALUES (?, '')", feedUrl)
  db.close()

proc articleCount*(): int =
  let db = openDb(dbPath())
  defer: db.close()
  db.scalarInt("SELECT COUNT(*) FROM articles").int

proc waitFor*(w: var Poller, seconds: int, sources: var seq[string], cond: proc(): bool): bool =
  ## Liest Poller-Nachrichten (Quellen-Status wird gesammelt), bis `cond` gilt.
  for i in 0 ..< seconds * 10:
    var msg: PollMsg
    while w.nextMessage(msg):
      if msg.kind == pmFeedSource: sources.add msg.status
    if cond(): return true
    sleep(100)
