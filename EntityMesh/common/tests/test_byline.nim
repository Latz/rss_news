import unittest2
import entitymesh/byline

suite "byline":
  test "people, joined by commas, and, und, &":
    check splitByline("Jane Doe and John Roe") == @["Jane Doe", "John Roe"]
    check splitByline("Anna Muster, Bernd Beispiel und Clara Test") == @["Anna Muster", "Bernd Beispiel", "Clara Test"]
    check splitByline("By Jane Doe") == @["Jane Doe"]
    check splitByline("von Anna Muster") == @["Anna Muster"]
    check splitByline("Jane Doe & Jane Doe") == @["Jane Doe"]

  test "agencies, desks, addresses and odd strings are dropped":
    check splitByline("dpa").len == 0
    check splitByline("dpa/AFP, Anna Muster") == @["Anna Muster"]
    check splitByline("AFP/dpa, Anna Muster") == @["Anna Muster"]
    check splitByline("Reuters Staff").len == 0
    check splitByline("Spiegel.de").len == 0
    check splitByline("SPIEGEL Redaktion").len == 0
    check splitByline("jane@example.org (Jane Doe)").len == 0
    check splitByline("https://example.org/team").len == 0
    check splitByline("a very long string that is surely no name at all").len == 0
    check splitByline("").len == 0
    check splitByline("lowercase name").len == 0

  test "display name drops the author prefix":
    check displayName(AuthorPrefix & "Jane Doe") == "Jane Doe"
    check displayName("Siemens") == "Siemens"
