import std/unittest
import entitymesh/nav

proc st(id: int64, zoom = 1'f32): NavState = NavState(id: id, zoom: zoom)

suite "navigation history":
  test "pop returns the states in reverse order":
    var n: NavStack
    n.push st(-1)
    n.push st(5)
    n.push st(7)
    check n.len == 3
    check n.pop() == (true, st(7))
    check n.pop() == (true, st(5))
    check n.pop() == (true, st(-1))
    check not n.pop()[0]

  test "the same entity twice in a row is recorded once":
    var n: NavStack
    n.push st(5, 1)
    n.push st(5, 2)
    check n.len == 1
    check n.top.zoom == 1

  test "the history is capped, the oldest entry goes first":
    var n: NavStack
    for i in 0 ..< MaxHistory + 10: n.push st(int64(i))
    check n.len == MaxHistory
    check n.pop()[1].id == int64(MaxHistory + 9)
    while n.len > 1: discard n.pop()
    check n.top.id == 10

  test "crumbs list the selected ones with their stack position; truncate cuts the history":
    var n: NavStack
    n.push st(-1)
    n.push st(5)
    n.push st(7)
    n.push st(9)
    check n.crumbs == @[(5'i64, 1), (7'i64, 2), (9'i64, 3)]
    n.truncate(2)                       # jump to the crumb at position 2: it and everything after it is gone
    check n.len == 2
    check n.crumbs == @[(5'i64, 1)]
    n.truncate(0)
    check n.len == 0
