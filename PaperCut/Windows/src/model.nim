## Papercut data model. The first block mirrors the spec; the layout block
## (SlotKind/TextStyle and the extra PageSlot fields) is what the typesetter emits.
import std/tables

type
  EditionType* = enum
    etMorning, etEvening, etSpecial

  ArticleRole* = enum
    roleLeadStory,     # Front-page hero headline with large image and drop cap
    roleSecondary,     # Multi-column article with subdeck
    roleBrief,         # Short digest item on summary page
    roleFeature        # Deep-dive longread spread

  Article* = object
    id*: string
    title*: string
    author*: string
    teaser*: string
    fullContent*: string
    url*: string
    publisher*: string
    imageUrl*: string
    imageW*, imageH*: int32   # cached image size (0 = no image); lets layout run without decoding
    publishedAt*: int64
    score*: float32
    category*: string
    role*: ArticleRole

  SlotKind* = enum
    skText, skImage, skHRule, skVRule, skDoubleRule, skDiamond

  TextStyle* = enum
    tsMasthead, tsMastSub, tsFolio, tsSection, tsKicker,
    tsHeadLead, tsHeadFeature, tsHead, tsHeadSmall, tsDeck, tsByline,
    tsBody, tsDropCap, tsBrief,
    tsDoneTitle, tsDoneSub, tsHint

  PageSlot* = object
    rect*: array[4, float32]  # [x, y, width, height]
    articleId*: string
    columnCount*: int
    kind*: SlotKind
    style*: TextStyle
    text*: seq[uint16]        # UTF-16, exactly what DirectWrite is given
    size*: float32            # font size override in px (0 = style default)
    boldLen*: int             # leading UTF-16 units rendered bold (brief run-in heads)
    align*: int               # 0 leading, 1 trailing, 2 centre, 3 justified
    clip*: bool               # clip to rect (body text is given a little look-ahead)

  PageLayout* = object
    pageNumber*: int
    slots*: seq[PageSlot]

  Edition* = object
    id*: string               # e.g. "2026-10-05-morning"
    editionType*: EditionType
    createdAt*: int64
    pages*: seq[PageLayout]
    articles*: Table[string, Article]
    order*: seq[string]       # article ids in editorial order (lead, secondary, features, briefs)
    isRead*: bool

  PapercutState* = object
    currentEdition*: Edition
    currentPageIndex*: int
    archive*: seq[string]     # Historic edition IDs
    isDarkMode*: bool

proc toUtf16*(s: string): seq[uint16] =
  ## UTF-8 -> UTF-16 (invalid bytes become U+FFFD).
  result = newSeqOfCap[uint16](s.len)
  var i = 0
  while i < s.len:
    let c = ord(s[i])
    var cp = 0xFFFD
    var n = 1
    if c < 0x80: cp = c
    elif c >= 0xC2 and c < 0xE0 and i + 1 < s.len: cp = ((c and 0x1F) shl 6) or (ord(s[i+1]) and 0x3F); n = 2
    elif c >= 0xE0 and c < 0xF0 and i + 2 < s.len:
      cp = ((c and 0x0F) shl 12) or ((ord(s[i+1]) and 0x3F) shl 6) or (ord(s[i+2]) and 0x3F); n = 3
    elif c >= 0xF0 and c < 0xF5 and i + 3 < s.len:
      cp = ((c and 0x07) shl 18) or ((ord(s[i+1]) and 0x3F) shl 12) or
           ((ord(s[i+2]) and 0x3F) shl 6) or (ord(s[i+3]) and 0x3F); n = 4
    i += n
    if cp >= 0x10000:
      let v = cp - 0x10000
      result.add uint16(0xD800 + (v shr 10))
      result.add uint16(0xDC00 + (v and 0x3FF))
    else:
      result.add uint16(cp)
