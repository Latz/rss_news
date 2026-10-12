import unittest2
import std/[json, times]
import feedcore/jsonfields

suite "jsonfields":
  let node = parseJson("""{"n": 5, "big": 900, "f": 1.5, "i": 2, "s": "text", "b": true, "list": ["a", 3, "b"], "old": 7, "t": 1000}""")

  test "intField reads only integers and clamps":
    var value = 1
    node.intField("n", value); check value == 5
    node.intField("big", value, 0, 100); check value == 100
    node.intField("s", value); check value == 100          # wrong type: unchanged
    node.intField("missing", value); check value == 100
    node.intField("f", value); check value == 100          # a float is not an int

  test "intField with several keys takes the first one present":
    var value = 0
    node.intField(["gone", "old"], value); check value == 7
    node.intField(["n", "old"], value); check value == 5

  test "floatField accepts floats and integers":
    var value = 0.0
    node.floatField("f", value); check value == 1.5
    node.floatField("i", value); check value == 2.0
    node.floatField("f", value, 0.0, 1.0); check value == 1.0
    node.floatField("s", value); check value == 1.0

  test "strField, boolField and strListField":
    var text = "default"
    var flag = false
    var items = @["x"]
    node.strField("s", text); check text == "text"
    node.strField("b", text); check text == "text"
    node.boolField("b", flag); check flag
    node.strListField("list", items); check items == @["x", "a", "b"]
    node.strListField("n", items); check items.len == 3

  test "timeField reads unix seconds":
    var moment = fromUnix(0)
    node.timeField(["gone", "t"], moment); check moment == fromUnix(1000)
