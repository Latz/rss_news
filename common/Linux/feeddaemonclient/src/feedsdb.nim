## The article record a program receives from the daemon. The Linux daemon has no feeds.db: every client pulls
## its articles with the `articles` action (feedbackend.pullArticles), so there is nothing to read from disk here.

type
  DbArticle* = object
    rowid*: int64
    feedUrl*, feedTitle*, title*, url*, guid*, summary*, content*, imageUrl*: string
    author*: string   ## the feed's byline, "" if none (or from a daemon that does not keep it yet)
    thumbUrl*: string ## a smaller variant of imageUrl for thumbnails, "" = use imageUrl (or an older daemon)
    categories*: seq[string]  ## the item's <category> list as the feed delivered it, @[] if none (or an older daemon)
    publishedAt*, fetchedAt*: int64

proc readArticles*(dbPath: string, afterRowid: int64, limit = 5000): seq[DbArticle] =
  ## Pull model: no local database, so never any rows.
  discard
