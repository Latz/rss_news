## feeds.json -> the wanted feeds and folder paths; knows nothing of the store's content.
##
## Input:  the parsed JSON nodes: the "feeds" list, or one folder path.
## Output: the usable feeds as seq[Want], each address once; a folder path as the list of its names. Unusable entries are
##         left out.
import std/[json, strutils, sets]
import feedcore/types
import ../queries/queries

proc pathOf*(node: JsonNode): seq[string] =
  ## A folder in feeds.json: a list of names from the top down, or one name.
  ## Input:  node: the JSON value, nil = missing
  ## Output: the names without blank ones, empty = top level
  case (if node == nil: JNull else: node.kind)
  of JArray:
    for name in node:
      if name.kind == JString and name.getStr.strip().len > 0: result.add name.getStr.strip()
  of JString:
    if node.getStr.strip().len > 0: result.add node.getStr.strip()
  else: discard

type Want* = tuple[url, title: string, folder: seq[string], images: bool, view: ReadView]

proc wantedFeeds*(feeds: JsonNode): seq[Want] =
  ## The usable entries of the "feeds" list: http(s) addresses, each once (case and trailing slashes ignored).
  ## Input:  feeds: the JSON list
  ## Output: the entries in the file's order
  var seenKeys = initHashSet[string]()
  for item in feeds:
    var want: Want
    case item.kind
    of JString: want.url = item.getStr.strip()
    of JObject:
      want.url = item{"url"}.getStr.strip()
      want.title = item{"title"}.getStr.strip()
      want.folder = pathOf(item{"folder"})
      want.images = item{"images"}.getBool
      want.view = parseEnum[ReadView](item{"view"}.getStr, rvDefault)   # unknown names: the default
    else: continue
    if httpLinkOnly(want.url).len == 0: continue
    let key = want.url.toLowerAscii().strip(chars = {'/'})
    if key in seenKeys: continue
    seenKeys.incl key
    result.add want
