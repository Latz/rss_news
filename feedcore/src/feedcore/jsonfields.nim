## Tolerant reading of JSON object fields into existing values: a field only
## overwrites `dest` when it is present with the expected JSON type, so a file
## from an older version (missing fields) or a hand-edited one with a bad value
## still loads everything else. Numeric readers clamp to the given bounds.
## Variants taking several keys read the first one that is present with the
## right type (current name first, older name after it).

import std/[json, times]

proc intField*(node: JsonNode, key: string, dest: var int, lo = low(int), hi = high(int)) =
  if node.hasKey(key) and node[key].kind == JInt: dest = clamp(node[key].getInt(), lo, hi)

proc intField*(node: JsonNode, keys: openArray[string], dest: var int, lo = low(int), hi = high(int)) =
  for key in keys:
    if node.hasKey(key) and node[key].kind == JInt:
      dest = clamp(node[key].getInt(), lo, hi)
      return

proc floatField*(node: JsonNode, key: string, dest: var float, lo = NegInf, hi = Inf) =
  ## An integer in the file is accepted as a float.
  if node.hasKey(key) and node[key].kind in {JFloat, JInt}: dest = clamp(node[key].getFloat(), lo, hi)

proc strField*(node: JsonNode, key: string, dest: var string) =
  if node.hasKey(key) and node[key].kind == JString: dest = node[key].str

proc boolField*(node: JsonNode, key: string, dest: var bool) =
  if node.hasKey(key) and node[key].kind == JBool: dest = node[key].getBool()

proc strListField*(node: JsonNode, key: string, dest: var seq[string]) =
  ## Appends every string element of an array field (other elements are skipped).
  if node.hasKey(key) and node[key].kind == JArray:
    for element in node[key]:
      if element.kind == JString: dest.add(element.str)

proc timeField*(node: JsonNode, keys: openArray[string], dest: var Time) =
  ## Unix seconds -> Time.
  for key in keys:
    if node.hasKey(key) and node[key].kind == JInt:
      dest = fromUnix(node[key].getBiggestInt())
      return
