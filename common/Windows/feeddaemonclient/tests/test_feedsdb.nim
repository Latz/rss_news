## feedsdb.readArticles against feeds.db files of three daemon generations: without author, with author, and with
## author and thumb_url. Build with --path to common/sqlite/src (used only to write the files).
import std/os
import feedsdb
import sqlite

var failures = 0
template check(cond: bool, msg: string) =
  if not (cond):
    echo "FAIL: ", msg
    inc failures

const Base = "rowid INTEGER PRIMARY KEY, feed_url TEXT, feed_title TEXT, title TEXT, url TEXT, guid TEXT, summary TEXT, " &
             "content TEXT, image_url TEXT, published_at INTEGER, fetched_at INTEGER"
let dir = getTempDir() / ("feedsdb_test_" & $getCurrentProcessId())
createDir(dir)
for (name, columns, values) in [("old", "", ""), ("author", ", author TEXT", ", 'Ann'"),
                                ("thumb", ", author TEXT, thumb_url TEXT", ", 'Ann', 'http://h/t-500.jpg'")]:
  let path = dir / (name & ".db")
  let db = openDb(path)
  db.exec("CREATE TABLE articles (" & Base & columns & ")")
  db.exec("INSERT INTO articles VALUES (1, 'http://f', 'F', 'Title', 'http://a', 'g', 's', 'c', 'http://h/t.jpg', 1, 2" & values & ")")
  close(db)
  let rows = readArticles(path, 0)
  check rows.len == 1 and rows[0].title == "Title" and rows[0].imageUrl == "http://h/t.jpg", name & ": row read"
  if rows.len == 1:
    check rows[0].author == (if name == "old": "" else: "Ann"), name & ": author"
    check rows[0].thumbUrl == (if name == "thumb": "http://h/t-500.jpg" else: ""), name & ": thumbUrl"
removeDir(dir)
if failures > 0:
  echo failures, " FAILED"; quit(1)
echo "ALL OK"
