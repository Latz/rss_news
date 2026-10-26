import unittest2
import entitymesh/[listview, model]

proc mk(names: seq[string], mentions: seq[int32]): (seq[NodeInfo], seq[string]) =
  for i, n in names:
    result[0].add NodeInfo(name: n, mentions: mentions[i])
    result[1].add foldName(n)

suite "list view":
  test "fold: case, umlauts, accents":
    check foldName("Müller") == foldName("mueller")
    check foldName("Müller") == foldName("MULLER")
    check foldName("Straße") == "strasse"
    check foldName("Café") == "cafe"

  test "prefix matches before substring matches, filtered nodes stay out":
    let (info, low) = mk(@["Angela Merz", "Merz", "Friedrich Merz", "Scholz"], @[3'i32, 9, 5, 1])
    let rows = buildRows(info, low, [true, true, false, true], "merz")
    check rows.rows == @[1'i32, 0]                         # "Merz" starts with it, "Angela Merz" contains it
    check rows.maxMentions == 9
    check not rows.hidden

  test "no query: every shown node in order":
    let (info, low) = mk(@["A", "B", "C"], @[1'i32, 2, 3])
    check buildRows(info, low, [true, false, true], "").rows == @[0'i32, 2]

  test "a match hidden by a filter is reported":
    let (info, low) = mk(@["Berlin", "Bonn"], @[1'i32, 4])
    let rows = buildRows(info, low, [true, false], "bonn")
    check rows.rows.len == 0
    check rows.hidden
    check not buildRows(info, low, [true, false], "xyz").hidden

  test "rising order: only entities rising by RiseListed, steepest first, ties keep the ranking":
    var (info, low) = mk(@["A", "B", "C", "D"], @[9'i32, 5, 3, 1])
    for i, riser in [1.5'f32, 1.2, 4, 1.5]: info[i].rise = riser
    check buildRows(info, low, [true, true, true, true], "", loRise).rows == @[2'i32, 0, 3]
    check buildRows(info, low, [true, true, false, true], "", loRise).rows == @[0'i32, 3]
    check buildRows(info, low, [true, true, true, true], "", loRank).rows == @[0'i32, 1, 2, 3]

  test "stepping through the rows":
    let rows = @[4'i32, 7, 9]
    check stepRow(rows, 7, 1) == 9
    check stepRow(rows, 9, 1) == 9                       # clamped
    check stepRow(rows, 4, -1) == 4
    check stepRow(rows, -1, 1) == 4                      # no selection: first row down, last row up
    check stepRow(rows, 3, -1) == 9
    check stepRow(rows, 4, 5) == 9
    check stepRow(newSeq[int32](), 0, 1) == -1

  test "fold keeps umlaut and digraph spellings equal":
    check foldName("Jürgen") == foldName("Juergen")
    check foldName("Österreich") == foldName("Oesterreich")
    check foldName("ÄGYPTEN") == foldName("aegypten")
    check foldName("Ελλάδα") == "ελλάδα"                  # other scripts: only lower case
    check foldName("Merz") == "merz"
