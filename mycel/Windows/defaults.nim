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
  ## nicht erneut: sie werden einmal je Datenbank nachgetragen (`PRAGMA user_version`), ebenso die Rubrik-Feeds.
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

  ## Rubrik-Feeds der grossen Titel (Politik, Wirtschaft, Kultur, Sport). Ein Artikel, der schon ueber den
  ## Haupt-Feed kam, wird nicht doppelt gespeichert (gleicher Link, siehe `ingest.storeItems`).
  SectionFeeds* = [
    (title: "FAZ Politik", url: "https://www.faz.net/rss/aktuell/politik/"),
    (title: "FAZ Wirtschaft", url: "https://www.faz.net/rss/aktuell/wirtschaft/"),
    (title: "FAZ Feuilleton", url: "https://www.faz.net/rss/aktuell/feuilleton/"),
    (title: "FAZ Sport", url: "https://www.faz.net/rss/aktuell/sport/"),
    (title: "SZ Politik", url: "https://rss.sueddeutsche.de/rss/Politik"),
    (title: "SZ Wirtschaft", url: "https://rss.sueddeutsche.de/rss/Wirtschaft"),
    (title: "SZ Kultur", url: "https://rss.sueddeutsche.de/rss/Kultur"),
    (title: "SZ Sport", url: "https://rss.sueddeutsche.de/rss/Sport"),
    (title: "WELT Politik", url: "https://www.welt.de/politik/?service=Rss"),
    (title: "WELT Wirtschaft", url: "https://www.welt.de/wirtschaft/?service=Rss"),
    (title: "WELT Kultur", url: "https://www.welt.de/kultur/?service=Rss"),
    (title: "WELT Sport", url: "https://www.welt.de/sport/?service=Rss"),
    (title: "Tagesspiegel Politik", url: "https://www.tagesspiegel.de/contentexport/feed/politik"),
    (title: "Tagesspiegel Wirtschaft", url: "https://www.tagesspiegel.de/contentexport/feed/wirtschaft"),
    (title: "Handelsblatt Politik", url: "https://www.handelsblatt.com/contentexport/feed/politik"),
    (title: "Handelsblatt Unternehmen", url: "https://www.handelsblatt.com/contentexport/feed/unternehmen"),
    (title: "Frankfurter Rundschau Politik", url: "https://www.fr.de/politik/rssfeed.rdf")]

  NewspapersAdded = 1  ## `user_version`, ab der die Zeitungs-Feeds eingetragen sind
  SectionsAdded = 2    ## `user_version`, ab der auch die Rubrik-Feeds eingetragen sind

proc addFeeds(db: Db, feeds: openArray[tuple[title, url: string]]) =
  for feed in feeds:
    db.exec("INSERT OR IGNORE INTO feeds (url, title) VALUES (?, ?)", feed.url, feed.title)

proc seedDefaultFeeds*(db: Db) =
  ## Neue Datenbank: alle Standard-Feeds. Bestehende Datenbank: Zeitungs- und Rubrik-Feeds je
  ## einmalig nachtragen, sonst nichts aendern (geloeschte Feeds kommen nicht zurueck).
  if db.scalarInt("SELECT COUNT(*) FROM feeds") == 0:
    db.addFeeds(DefaultFeeds)
  let version = db.scalarInt("PRAGMA user_version")
  if version < NewspapersAdded: db.addFeeds(NewspaperFeeds)
  if version < SectionsAdded:
    db.addFeeds(SectionFeeds)
    db.execScript("PRAGMA user_version = " & $SectionsAdded & ";")
