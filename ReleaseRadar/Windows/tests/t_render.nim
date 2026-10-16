import std/[unittest, strutils]
import view, store, classify, links

proc rel(id: int64, tags: TagSet, pub = 0'i64): Release =
  Release(id: id, appId: 1, appName: "app", title: "v" & $id, link: "https://x/" & $id, tags: tags, published: pub + id)

func sample(n: int): seq[Release] =
  for i in 1 .. n: result.add rel(i.int64, (if i mod 2 == 0: {tgSecurity} else: {tgFeature}))

suite "view":
  test "selection, scrolling and visibility":
    var v = newView()
    v.setReleases(sample(20))
    check v.sel == 0
    for _ in 1 .. 12: discard v.key(0x28)
    check v.sel == 12
    check v.cardRect(12).t >= listTop() - 0.01
    check v.cardRect(12).b <= listBottom() + 0.01
    discard v.key(0x23)                   # End
    check v.sel == 19
    check v.scroll == v.maxScroll
    discard v.key(0x24)                   # Home
    check v.sel == 0 and v.scroll == 0

  test "filters via keys and chips":
    var v = newView()
    v.setReleases(sample(10))
    discard v.key(ord('1'))               # SECURITY
    check v.shown.len == 5
    check v.countWith(tgSecurity) == 5
    discard v.click(Hit(kind: hkChip, index: ord(tgFeature)))
    check v.shown.len == 10               # both filters on: union
    discard v.key(ord('1')); discard v.key(ord('3'))
    check v.shown.len == 10               # none on = everything

  test "mark seen removes the card and keeps a sensible selection":
    var v = newView()
    v.setReleases(sample(3))
    discard v.key(0x28)
    check v.selectedId == 2
    let a = v.key(0x20)
    check a.kind == akMarkSeen and a.id == 2
    v.removeSelected()
    check v.shown.len == 2
    check v.selectedId == 3
    v.removeSelected(); v.removeSelected()
    check v.sel == -1
    check v.key(0x20).kind == akNone

  test "detail mode and escape":
    var v = newView()
    v.setReleases(sample(3))
    check v.key(0x27).kind == akRedraw and v.mode == vmDetail
    check v.key(0x1B).kind == akRedraw and v.mode == vmList
    check v.key(0x1B).kind == akClose
    check v.key(0x0D).kind == akOpen
    check v.key(ord('D')).kind == akDiff

  test "hit testing":
    var v = newView()
    v.setReleases(sample(3))
    let c = v.cardRect(1)
    check v.hit((c.l + c.r) / 2, (c.t + c.b) / 2) == Hit(kind: hkCard, index: 1)
    let ch = chipRect(tgBreaking)
    check v.hit((ch.l + ch.r) / 2, (ch.t + ch.b) / 2) == Hit(kind: hkChip, index: ord(tgBreaking))
    check v.hit(1, DrawerH - 1).kind == hkNone
    discard v.click(v.hit((c.l + c.r) / 2, (c.t + c.b) / 2))
    check v.mode == vmDetail
    let b = detailButtons()[1]
    check v.hit((b.l + b.r) / 2, (b.t + b.b) / 2).kind == hkDiff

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
    let p = preview("alpha beta gamma delta epsilon", 14)
    check p == "alpha beta…"
    let u = preview("ääääääääääääääääääää ääää", 7)
    check u.len > 0 and u.endsWith("…")
    check preview("", 10) == ""

  test "ageText":
    check ageText(1000, 1000) == "now"
    check ageText(0, 90) == "1 min ago"
    check ageText(0, 3 * 3600) == "3 h ago"
    check ageText(0, 5 * 86400) == "5 d ago"
