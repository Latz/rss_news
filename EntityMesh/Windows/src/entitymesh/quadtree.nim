## Point quadtree over the node positions. It serves two jobs: Barnes-Hut approximation of the all-pairs Coulomb
## repulsion (O(n log n) instead of O(n^2)), and fast "which node is under the cursor" queries.
## Nodes live in one preallocated pool that is reused by every rebuild (no allocation per frame).

import std/math

const
  MaxDepth = 22                  ## points closer together than that share a leaf ("bucket")
  NoChild = -1'i32

type
  QNode = object
    cx, cy, half: float32        ## the square this node covers
    mass: float32                ## number of points below
    sx, sy: float32              ## sum of their coordinates (centre of mass = s / mass)
    child: array[4, int32]
    leaf: int32                  ## the point of a leaf, -1 for inner nodes
    bucket: bool                 ## a leaf at MaxDepth that holds several points

  QuadTree* = object
    nodes: seq[QNode]
    count: int

proc newNode(t: var QuadTree, cx, cy, half: float32): int32 =
  let n = QNode(cx: cx, cy: cy, half: half, child: [NoChild, NoChild, NoChild, NoChild], leaf: -1)
  if t.count < t.nodes.len: t.nodes[t.count] = n
  else: t.nodes.add n
  result = int32(t.count)
  inc t.count

proc quadrant(n: QNode, x, y: float32): int =
  (if x > n.cx: 1 else: 0) or (if y > n.cy: 2 else: 0)

proc insert(t: var QuadTree, node: int32, i: int32, xs, ys: openArray[float32], depth: int)

proc insertChild(t: var QuadTree, node: int32, i: int32, xs, ys: openArray[float32], depth: int) =
  let q = t.nodes[node].quadrant(xs[i], ys[i])
  if t.nodes[node].child[q] == NoChild:
    let h = t.nodes[node].half * 0.5'f32
    let cx = t.nodes[node].cx + (if (q and 1) != 0: h else: -h)
    let cy = t.nodes[node].cy + (if (q and 2) != 0: h else: -h)
    let c = t.newNode(cx, cy, h)               # may reallocate the pool: index again afterwards
    t.nodes[node].child[q] = c
  t.insert(t.nodes[node].child[q], i, xs, ys, depth + 1)

proc insert(t: var QuadTree, node: int32, i: int32, xs, ys: openArray[float32], depth: int) =
  t.nodes[node].mass += 1
  t.nodes[node].sx += xs[i]
  t.nodes[node].sy += ys[i]
  if t.nodes[node].mass == 1:
    t.nodes[node].leaf = i
    return
  if t.nodes[node].leaf >= 0:                  # a leaf receives a second point: split it
    if depth >= MaxDepth:
      t.nodes[node].bucket = true
      return
    let old = t.nodes[node].leaf
    t.nodes[node].leaf = -1
    t.insertChild(node, old, xs, ys, depth)
  if not t.nodes[node].bucket:
    t.insertChild(node, i, xs, ys, depth)

proc build*(t: var QuadTree, xs, ys: openArray[float32], n: int) =
  t.count = 0
  if n == 0: return
  var minX, minY = high(float32)
  var maxX, maxY = low(float32)
  for i in 0 ..< n:
    minX = min(minX, xs[i]); maxX = max(maxX, xs[i])
    minY = min(minY, ys[i]); maxY = max(maxY, ys[i])
  let half = max(max(maxX - minX, maxY - minY) * 0.5'f32, 1'f32) * 1.001'f32
  let root = t.newNode((minX + maxX) * 0.5'f32, (minY + maxY) * 0.5'f32, half)
  for i in 0 ..< n: t.insert(root, int32(i), xs, ys, 0)

proc repulse*(t: QuadTree, i: int, x, y, k2, theta, cutoff: float32, fx, fy: var float32) =
  ## Adds the Coulomb repulsion  F = k^2 / d  (pointing away) of all other points on the point at (x, y).
  ## Points farther away than `cutoff` are ignored: separate components must not push each other out of sight.
  if t.count == 0: return
  var stack: array[128, int32]
  var sp = 1
  stack[0] = 0
  let theta2 = theta * theta
  while sp > 0:
    dec sp
    let nd = t.nodes[stack[sp]].unsafeAddr
    if nd.mass == 0: continue
    let isLeaf = nd.leaf >= 0 or nd.bucket
    if isLeaf and nd.leaf == int32(i) and not nd.bucket: continue
    let mx = nd.sx / nd.mass
    let my = nd.sy / nd.mass
    var dx = x - mx
    var dy = y - my
    var d2 = dx * dx + dy * dy
    let size = nd.half * 2
    let reach = cutoff + nd.half * 1.5'f32
    if d2 > reach * reach: continue
    if isLeaf or size * size < theta2 * d2:
      if d2 > cutoff * cutoff: continue
      if d2 < 1e-4'f32:                        # coincident: push apart along a fixed, point-dependent direction
        let a = float32(i) * 2.399963'f32
        dx = cos(a); dy = sin(a); d2 = 1
      let f = k2 * nd.mass / d2                # (k^2 / d) * (1 / d) to normalise (dx, dy)
      fx += dx * f
      fy += dy * f
    else:
      for c in nd.child:
        if c != NoChild and sp < stack.len: (stack[sp] = c; inc sp)

proc query*(t: QuadTree, px, py, r: float32, found: var seq[int32]) =
  ## Points whose quadtree cell touches the circle (px, py, r), as candidates for an exact test by the caller.
  found.setLen(0)
  if t.count == 0: return
  var stack: array[128, int32]
  var sp = 1
  stack[0] = 0
  while sp > 0:
    dec sp
    let nd = t.nodes[stack[sp]].unsafeAddr
    if nd.mass == 0: continue
    if abs(px - nd.cx) > nd.half + r or abs(py - nd.cy) > nd.half + r: continue
    if nd.leaf >= 0: found.add nd.leaf
    else:
      for c in nd.child:
        if c != NoChild and sp < stack.len: (stack[sp] = c; inc sp)
