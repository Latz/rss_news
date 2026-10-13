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
      for k, v in root:
        if v.kind == JString and v.str.len > 0: result[k] = v.str
  except CatchableError: discard

proc saveTitles*(t: Table[string, string]) =
  var o = newJObject()
  for k, v in t: o[k] = %v
  try:
    createDir(dataFile("x").parentDir)
    writeFileAtomic(dataFile("titles.json"), o.pretty)
  except CatchableError: discard
