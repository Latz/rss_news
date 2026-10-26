## Story titles written by the AI, kept in `titles.json` (cluster id -> title) so each story is asked about once.
import std/[json, os, tables]
import feedcore/atomicwrite
import ./config

proc loadTitles*(): Table[string, string] =
  let path = dataFile("titles.json")
  if not fileExists(path): return
  try:
    let root = parseJson(readFile(path))
    if root.kind == JObject:
      for k, value in root:
        if value.kind == JString and value.str.len > 0: result[k] = value.str
  except CatchableError: discard

proc saveTitles*(titles: Table[string, string]) =
  var node = newJObject()
  for k, value in titles: node[k] = %value
  try:
    createDir(dataFile("x").parentDir)
    writeFileAtomic(dataFile("titles.json"), node.pretty)
  except CatchableError: discard
