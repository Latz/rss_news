## The filled store the benches measure on.
##
## Input:  the folder, the number of feeds, a pattern for the headlines.
## Output: the open database.
import std/[os, strutils]
import store/store, fulltext

proc openBenchStore*(dir: string, feedCount: int, title: string): PDb =
  ## A new store in `dir` with 20 stories per feed; `title`: $1 = story number, $2 = feed number.
  ## Input:  dir: the folder, made if missing; feedCount: feeds; title: as above
  ## Output: the open store
  createDir(dir)
  result = openStore(dir / "feedmatrix.db")
  result.exec("BEGIN")
  for feedNumber in 1 .. feedCount:
    let feed = result.addFeed("https://f" & $feedNumber & ".example/rss", "Feed " & $feedNumber)
    for storyNumber in 1 .. 20:
      result.exec("INSERT INTO story (feed_id, guid_key, title, published, text) VALUES (" & $feed & ", 'g" & $storyNumber &
                  "', '" & title % [$storyNumber, $feedNumber] & "', " & $(1_700_000_000 + feedNumber * 20 + storyNumber) & ", 'text')")
  result.exec("COMMIT")
  result.ensureCache()
