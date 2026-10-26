import std/[unittest, strutils]
import view, store, classify, links

proc rel(id: int64, tags: TagSet, pub = 0'i64): Release =
  Release(id: id, appId: 1, appName: "app", title: "v" & $id, link: "https://x/" & $id, tags: tags, published: pub + id)

func sample(n: int): seq[Release] =
  for i in 1 .. n: result.add rel(i.int64, (if i mod 2 == 0: {tgSecurity} else: {tgFeature}))

suite "view":
  test "selection, scrolling and visibility":
    var view = newView()
    view.setReleases(sample(20))
    check view.sel == 0
    for _ in 1 .. 12: discard view.key(0x28)
    check view.sel == 12
    check view.cardRect(12).t >= listTop() - 0.01
    check view.cardRect(12).b <= listBottom() + 0.01
    discard view.key(0x23)                   # End
    check view.sel == 19
    check view.scroll == view.maxScroll
    discard view.key(0x24)                   # Home
    check view.sel == 0 and view.scroll == 0

  test "filters via keys and chips":
    var view = newView()
    view.setReleases(sample(10))
    discard view.key(ord('1'))               # SECURITY
    check view.shown.len == 5
    check view.countWith(tgSecurity) == 5
    discard view.click(Hit(kind: hkChip, index: ord(tgFeature)))
    check view.shown.len == 10               # both filters on: union
    discard view.key(ord('1')); discard view.key(ord('3'))
    check view.shown.len == 10               # none on = everything

  test "mark seen removes the card and keeps a sensible selection":
    var view = newView()
    view.setReleases(sample(3))
    discard view.key(0x28)
    check view.selectedId == 2
    let action = view.key(0x20)
    check action.kind == akMarkSeen and action.id == 2
    view.removeSelected()
    check view.shown.len == 2
    check view.selectedId == 3
    view.removeSelected(); view.removeSelected()
    check view.sel == -1
    check view.key(0x20).kind == akNone

  test "detail mode and escape":
    var view = newView()
    view.setReleases(sample(3))
    check view.key(0x27).kind == akRedraw and view.mode == vmDetail
    check view.key(0x1B).kind == akRedraw and view.mode == vmList
    check view.key(0x1B).kind == akClose
    check view.key(0x0D).kind == akOpen
    check view.key(ord('D')).kind == akDiff

  test "hit testing":
    var view = newView()
    view.setReleases(sample(3))
    let card = view.cardRect(1)
    check view.hit((card.l + card.r) / 2, (card.t + card.b) / 2) == Hit(kind: hkCard, index: 1)
    let ch = chipRect(tgBreaking)
    check view.hit((ch.l + ch.r) / 2, (ch.t + ch.b) / 2) == Hit(kind: hkChip, index: ord(tgBreaking))
    check view.hit(1, DrawerH - 1).kind == hkNone
    discard view.click(view.hit((card.l + card.r) / 2, (card.t + card.b) / 2))
    check view.mode == vmDetail
    let buttons = detailButtons()[1]
    check view.hit((buttons.l + buttons.r) / 2, (buttons.t + buttons.b) / 2).kind == hkDiff

suite "links":
  test "diff urls":
    check diffUrl("https://github.com/o/r/releases/tag/v2", "https://github.com/o/r/releases/tag/v1") ==
      "https://github.com/o/r/compare/v1...v2"
    check diffUrl("https://github.com/o/r/releases/tag/v2", "") == "https://github.com/o/r/releases/tag/v2"
    check diffUrl("https://gitlab.com/g/p/-/tags/b", "https://gitlab.com/g/p/-/tags/a") ==
      "https://gitlab.com/g/p/-/compare/a...b"
    check diffUrl("https://example.com/news/3", "https://example.com/news/2") == "https://example.com/news/3"
    check diffUrl("https://github.com/o/r/releases/tag/v2", "https://github.com/x/y/releases/tag/v1") ==
      "https://github.com/o/r/releases/tag/v2"

suite "names":
  test "repoName and displayName":
    check repoName("https://github.com/microsoft/terminal/releases.atom") == "microsoft/terminal"
    check repoName("https://github.com/o/r/tags.atom") == "o/r"
    check repoName("https://gitlab.com/g/p/-/tags?format=atom") == "g/p"
    check repoName("https://example.com/feed.xml") == ""
    check repoName("https://github.com/o/r/commits/main.atom") == ""
    check displayName("https://github.com/o/r/releases.atom", "Release notes from r") == "o/r"
    check displayName("https://github.com/o/r/releases.atom", "") == "o/r"
    check displayName("https://github.com/o/r/releases.atom", "My Tool") == "My Tool"
    check displayName("https://example.com/f", "Release notes from X") == "X"

suite "text helpers":
  test "preview flattens, cuts at a word and keeps UTF-8 intact":
    check preview("a  b\n\nc", 50) == "a b c"
    let shortText = preview("alpha beta gamma delta epsilon", 14)
    check shortText == "alpha beta…"
    let umlautText = preview("ääääääääääääääääääää ääää", 7)
    check umlautText.len > 0 and umlautText.endsWith("…")
    check preview("", 10) == ""

  test "ageText":
    check ageText(1000, 1000) == "now"
    check ageText(0, 90) == "1 min ago"
    check ageText(0, 3 * 3600) == "3 h ago"
    check ageText(0, 5 * 86400) == "5 d ago"
