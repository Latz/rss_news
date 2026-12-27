## Full-text search over the stories.
##
## Input:  the open database, the words searched for, the highest number of hits.
## Output: the ids of the matching stories, best match first; nothing is changed.
import std/strutils
import sqlite

proc matchText*(query: string): string =
  ## `query` for FTS5's MATCH: all its words, the last one as a prefix; "" without words.
  ## Input:  query: the words typed
  ## Output: the expression
  var terms: seq[string]
  for w in query.splitWhitespace():
    terms.add('"' & w.replace("\"", "\"\"") & '"')
  if terms.len > 0: result = terms.join(" ") & "*"

proc searchStories*(db: PDb, query: string, limit = 100): seq[int64] =
  ## Story ids matching all words of `query` (prefix match on the last word), best match first.
  ## Input:  db: the store; query: the words typed; limit: how many at most
  ## Output: the ids, none without words
  let match = matchText(query)
  if match.len == 0: return
  let st = db.prepare("SELECT rowid FROM story_fts WHERE story_fts MATCH ?1 ORDER BY rank LIMIT ?2")
  defer: finalize(st)
  st.bindText(1, match); st.bindInt(2, limit)
  while st.step(): result.add st.colInt(0)
