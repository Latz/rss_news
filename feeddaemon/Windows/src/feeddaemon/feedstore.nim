## The daemon's own durable store, %ProgramData%\FeedDaemon\store.db: which feeds the apps want
## (subscriptions), what was fetched (articles), and how far each app has taken it (cursors).
## Fetching needs no user identity, so it keeps going while no app is running or logged in.
## The part shared with the Linux daemon (schema, retention, fetch side, cursors) is common/src/storebase.nim.
##
## Here an article is fetched once per URL no matter how many apps subscribe and copied into each subscriber's
## own database (delivery, see scheduler.nim); the store keeps it for `retention_days` like the Linux daemon.
import std/[json, sets, locks, times, os, tables]
import feedcore/[types, identity, atomicwrite]
import sqlite
import ./common
import ../../../common/src/storecore
export storecore.SubSpec

include ../../../common/src/storebase

# -- Delivery side -----------------------------------------------------------------

proc storePending*(appId: string, limit: int): tuple[items: seq[FeedItem], maxId: int64] =
  ## The next batch of articles of the app's feeds that it has not been given yet.
  ## The ids are picked and sorted first (covering idx_articles_feed), then the full rows are read by
  ## primary key: sorting the rows themselves put every content column through a temp B-tree (~5x slower).
  withStore(db):
    eachRow(db, "SELECT id,url,feed_url,feed_title,title,guid,summary,content,image_url,published_at,author,thumb_url,categories FROM articles " &
                "WHERE id IN (SELECT id FROM articles " &
                "WHERE id > COALESCE((SELECT delivered_id FROM cursors WHERE app_id=?1),0) " &
                "AND feed_url IN (SELECT url FROM subscriptions WHERE app_id=?1) ORDER BY id LIMIT ?2) ORDER BY id",
            [sqlArg(appId), sqlArg(limit)], row):
      result.maxId = row.colInt(0)
      result.items.add FeedItem(link: row.colText(1), feedUrl: row.colText(2), feedTitle: row.colText(3),
                                title: row.colText(4), guid: row.colText(5), summary: row.colText(6),
                                body: row.colText(7), imageUrl: row.colText(8),
                                publishedTime: fromUnix(row.colInt(9)), author: row.colText(10), thumbUrl: row.colText(11),
                                categories: linesOf(row.colText(12)))

# -- Retention ---------------------------------------------------------------------

const DefaultSeenKeepSec = 60 * 86400   # dedup memory when no app's age window is known (the registry widens it, see seenKeepSec)

proc storePrune*() = storePrune(DefaultSeenKeepSec)
