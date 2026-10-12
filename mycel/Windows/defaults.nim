## Vorkonfigurierte deutsche Feeds (am 2026-10-11 geprueft: HTTP 200).
import db

const DefaultFeeds* = [
  (title: "Tagesschau", url: "https://www.tagesschau.de/index~rss2.xml"),
  (title: "ZEIT ONLINE", url: "https://newsfeed.zeit.de/index"),
  (title: "heise online", url: "https://www.heise.de/rss/heise-atom.xml"),
  (title: "Deutschlandfunk", url: "https://www.deutschlandfunk.de/nachrichten-100.rss"),
  (title: "SPIEGEL", url: "https://www.spiegel.de/schlagzeilen/index.rss")]

proc seedDefaultFeeds*(db: Db) =
  ## Legt die Standard-Feeds an, falls noch kein Feed existiert.
  if db.scalarInt("SELECT COUNT(*) FROM feeds") > 0: return
  for f in DefaultFeeds:
    db.exec("INSERT OR IGNORE INTO feeds (url, title) VALUES (?, ?)", f.url, f.title)
