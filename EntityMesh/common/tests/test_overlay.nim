import unittest2
import entitymesh/[overlay, model]

suite "overlay":
  test "wrap breaks at blanks and cuts with an ellipsis":
    check wrap("aa bb cc", 5, 2) == @["aa bb", "cc"]
    check wrap("aa bb cc dd ee", 5, 2) == @["aa bb", "cc d…"]
    check wrap("", 10, 2).len == 0
    check wrap("Übergrößenträgerkonferenz", 8, 2) == @["Übergrö…"]

  test "cards stack with their heights; a hop without an article says so":
    let hops = @[Headline(title: "Apple and Google sign a long agreement about phones", domain: "x.org"), Headline()]
    let cards = layoutChain(@["Apple", "Google", "Meta"], hops, @[3'i32, 0], @["3 days ago", ""], 330)
    check cards.len == 2
    check cards[0].head == "Apple  →  Google"
    check cards[0].meta == "x.org · 3 days ago · +2 more"
    check cards[0].title.len <= TitleLines
    check cards[1].y == cards[0].y + cards[0].h + CardGap
    check not cards[1].hasArticle
    check cards[1].title.len == 1
