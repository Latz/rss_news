## Feed parsing through feedcore (common/feedcore: charset detection, XML repair, RSS 2.0/1.0, Atom, JSON Feed).
import std/times
from feedcore/parser import nil
from feedcore/types import nil

type RawItem* = object
  title*, link*, summary*: string
  ts*: int64

proc parseDate*(s: string): int64 = parser.parsePublished(s).toUnix

proc toRaw*(fi: types.FeedItem): RawItem =
  ## feedcore item -> StoryArc's slim item (summary cut to 300 bytes on a UTF-8 boundary).
  result = RawItem(title: fi.title, link: fi.link, ts: fi.publishedTime.toUnix,
                   summary: if fi.summary.len > 0: fi.summary else: fi.body)
  if result.summary.len > 300:
    var cut = 300
    while cut > 0 and (ord(result.summary[cut]) and 0xC0) == 0x80: dec cut
    result.summary.setLen(cut)

proc parseFeed*(xml: string, contentType = ""): seq[RawItem] =
  ## Items need a title, a link and a date.
  let parsed = parser.parseFeed(xml, contentType)
  if not parsed.ok: return
  for fi in parsed.items:
    let it = toRaw(fi)
    if it.title.len > 0 and it.link.len > 0 and it.ts > 0: result.add it
