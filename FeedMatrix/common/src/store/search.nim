## Full-text search over the stories.
##
## Input:  the open database, the words searched for, the highest number of hits.
## Output: the ids of the matching stories, best match first; nothing is changed.
import std/strutils
import sqlite

proc searchStories*(db: PDb, query: string, limit = 100): seq[int64] =
  ## Story ids matching all words of `query` (prefix match on the last word), best match first.
  var terms: seq[string]
  for w in query.splitWhitespace():
    terms.add('"' & w.replace("\"", "\"\"") & '"')
  if terms.len == 0: return
  terms[^1].add('*')
  let st = db.prepare("SELECT rowid FROM story_fts WHERE story_fts MATCH ?1 ORDER BY rank LIMIT ?2")
  defer: finalize(st)
  st.bindText(1, terms.join(" ")); st.bindInt(2, limit)
  while st.step(): result.add st.colInt(0)
