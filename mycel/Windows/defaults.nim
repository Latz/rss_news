## Vorkonfigurierte deutsche Feeds (am 2026-10-12 geprueft: HTTP 200, gueltiges RSS/Atom).
import db

const
  DefaultFeeds* = [
    (title: "Tagesschau", url: "https://www.tagesschau.de/index~rss2.xml"),
    (title: "ZEIT ONLINE", url: "https://newsfeed.zeit.de/index"),
    (title: "heise online", url: "https://www.heise.de/rss/heise-atom.xml"),
    (title: "Deutschlandfunk", url: "https://www.deutschlandfunk.de/nachrichten-100.rss"),
    (title: "SPIEGEL", url: "https://www.spiegel.de/schlagzeilen/index.rss")]

  ## Ueberregionale Tageszeitungen (je ein Haupt-Feed). Wer Feeds geloescht hat, bekommt sie
  ## nicht erneut: sie werden einmal je Datenbank nachgetragen (`PRAGMA user_version`).
  NewspaperFeeds* = [
    (title: "FAZ", url: "https://www.faz.net/rss/aktuell/"),
    (title: "Süddeutsche Zeitung", url: "https://rss.sueddeutsche.de/rss/Topthemen"),
    (title: "WELT", url: "https://www.welt.de/feeds/latest.rss"),
    (title: "Handelsblatt", url: "https://www.handelsblatt.com/contentexport/feed/top-themen"),
    (title: "taz", url: "https://taz.de/!p4608;rss/"),
    (title: "Tagesspiegel", url: "https://www.tagesspiegel.de/contentexport/feed/home"),
    (title: "Berliner Zeitung", url: "https://www.berliner-zeitung.de/feed.xml"),
    (title: "Frankfurter Rundschau", url: "https://www.fr.de/rssfeed.rdf"),
    (title: "BILD", url: "https://www.bild.de/rssfeeds/rss3-20745882,feed=alles.bild.html"),
    (title: "junge Welt", url: "https://www.jungewelt.de/feeds/newsticker.rss"),
    (title: "Junge Freiheit", url: "https://jungefreiheit.de/feed/"),
    (title: "der Freitag", url: "https://www.freitag.de/@@RSS"),
    (title: "Jüdische Allgemeine", url: "https://www.juedische-allgemeine.de/feed/")]

  NewspapersAdded = 1  ## `user_version`, ab der die Zeitungs-Feeds eingetragen sind

proc addFeeds(db: Db, feeds: openArray[tuple[title, url: string]]) =
  for f in feeds:
    db.exec("INSERT OR IGNORE INTO feeds (url, title) VALUES (?, ?)", f.url, f.title)

proc seedDefaultFeeds*(db: Db) =
  ## Neue Datenbank: alle Standard-Feeds. Bestehende Datenbank: die Zeitungs-Feeds einmalig
  ## nachtragen, sonst nichts aendern (geloeschte Feeds kommen nicht zurueck).
  if db.scalarInt("SELECT COUNT(*) FROM feeds") == 0:
    db.addFeeds(DefaultFeeds)
  if db.scalarInt("PRAGMA user_version") < NewspapersAdded:
    db.addFeeds(NewspaperFeeds)
    db.execScript("PRAGMA user_version = " & $NewspapersAdded & ";")
