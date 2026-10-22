## Developer tool: analyses a copy of a matrix.db and prints the strongest entities and relations.
##   nim c -r tests/inspect_db.nim <path to a COPY of matrix.db>
import std/[os, times, strutils, algorithm]
import entitymesh/[store, model]

let path = paramStr(1)
var s = openStore(path)
let now = getTime().toUnix
let t0 = epochTime()
let n = s.analyze(now)
echo "analysed ", n, " articles in ", int((epochTime() - t0) * 1000), " ms"
let t1 = epochTime()
let snap = s.loadSnapshot(now)
echo "snapshot in ", int((epochTime() - t1) * 1000), " ms: ", snap.nodes.len, " nodes, ", snap.edges.len, " edges, ",
  snap.totalEntities, " entities total"
for i in 0 ..< min(60, snap.nodes.len):
  let nd = snap.nodes[i]
  echo align($i, 3), "  ", alignLeft(nd.name, 34), alignLeft(typeNames[nd.kind], 8), align($nd.mentions, 4), "  strength ", formatFloat(nd.strength, ffDecimal, 1)
echo "--- verb relations"
var shown = 0
for e in snap.edges:
  if e.kind != rkCo and shown < 25:
    echo snap.nodes[e.a].name, (if e.dir == 2: " <- " else: " -> "), snap.nodes[e.b].name, "  ", relNames[e.kind], " ", formatFloat(e.w, ffDecimal, 1)
    inc shown
echo "--- AI deny list (names the AI found to be no entity)"
for (name, reason) in s.rejectedNames(): echo alignLeft(name, 40), reason
s.close()
