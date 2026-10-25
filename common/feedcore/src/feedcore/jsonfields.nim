## Tolerant reading of JSON object fields into existing values: a field only
## overwrites `target` when it is present with the expected JSON type, so a file
## from an older version (missing fields) or a hand-edited one with a bad value
## still loads everything else. Numeric readers clamp to the given bounds.
## Variants taking several keys read the first one that is present with the
## right type (current name first, older name after it).

import std/[json, times]

proc intField*(node: JsonNode, key: string, target: var int, minValue = low(int), maxValue = high(int)) =
  if node.hasKey(key) and node[key].kind == JInt: target = clamp(node[key].getInt(), minValue, maxValue)

proc intField*(node: JsonNode, keys: openArray[string], target: var int, minValue = low(int), maxValue = high(int)) =
  for key in keys:
    if node.hasKey(key) and node[key].kind == JInt:
      target = clamp(node[key].getInt(), minValue, maxValue)
      return

proc floatField*(node: JsonNode, key: string, target: var float, minValue = NegInf, maxValue = Inf) =
  ## An integer in the file is accepted as a float.
  if node.hasKey(key) and node[key].kind in {JFloat, JInt}: target = clamp(node[key].getFloat(), minValue, maxValue)

proc strField*(node: JsonNode, key: string, target: var string) =
  if node.hasKey(key) and node[key].kind == JString: target = node[key].str

proc boolField*(node: JsonNode, key: string, target: var bool) =
  if node.hasKey(key) and node[key].kind == JBool: target = node[key].getBool()

proc strListField*(node: JsonNode, key: string, target: var seq[string]) =
  ## Appends every string element of an array field (other elements are skipped).
  if node.hasKey(key) and node[key].kind == JArray:
    for element in node[key]:
      if element.kind == JString: target.add(element.str)

proc timeField*(node: JsonNode, keys: openArray[string], target: var Time) =
  ## Unix seconds -> Time.
  for key in keys:
    if node.hasKey(key) and node[key].kind == JInt:
      target = fromUnix(node[key].getBiggestInt())
      return
