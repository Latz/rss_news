## Point quadtree over the node positions. It serves two jobs: Barnes-Hut approximation of the all-pairs Coulomb
## repulsion (O(n log n) instead of O(n^2)), and fast "which node is under the cursor" queries.
## Nodes live in one preallocated pool that is reused by every rebuild (no allocation per frame).

import std/math

const
  MaxDepth = 22                  ## points closer together than that share a leaf ("bucket")
  NoChild = -1'i32
  IdxBits = 20                   ## a packed sort value holds the point index in its low bits ...
  IdxMask = (1'u64 shl IdxBits) - 1  ## ... so a tree holds fewer than a million points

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
    order, tmp: seq[uint64]      ## build scratch: points sorted by Morton code (key << IdxBits | index)
    sumX, sumY: seq[float64]     ## prefix sums of the coordinates in that order

proc newNode(tree: var QuadTree, cx, cy, half: float32): int32 =
  let n = QNode(cx: cx, cy: cy, half: half, child: [NoChild, NoChild, NoChild, NoChild], leaf: -1)
  if tree.count < tree.nodes.len: tree.nodes[tree.count] = n
  else: tree.nodes.add n
  result = int32(tree.count)
  inc tree.count

proc spread(value: uint64): uint64 =
  ## Bit i of v moves to bit 2i (v has at most 32 bits).
  result = value and 0xFFFFFFFF'u64
  result = (result or (result shl 16)) and 0x0000FFFF0000FFFF'u64
  result = (result or (result shl 8)) and 0x00FF00FF00FF00FF'u64
  result = (result or (result shl 4)) and 0x0F0F0F0F0F0F0F0F'u64
  result = (result or (result shl 2)) and 0x3333333333333333'u64
  result = (result or (result shl 1)) and 0x5555555555555555'u64

proc radixSort(values, tmp: var seq[uint64], n: int) =
  ## LSD radix sort of the packed (morton key << IdxBits | index) values by their key part: 4 passes of 11 bits.
  var cnt: array[2048, int32]
  for pass in 0 ..< 4:
    let shift = IdxBits + pass * 11
    for i in 0 ..< 2048: cnt[i] = 0
    for i in 0 ..< n: inc cnt[int((values[i] shr shift) and 2047)]
    var sum = 0'i32
    for i in 0 ..< 2048:
      let count = cnt[i]
      cnt[i] = sum
      sum += count
    for i in 0 ..< n:
      let digit = int((values[i] shr shift) and 2047)
      tmp[cnt[digit]] = values[i]
      inc cnt[digit]
    swap(values, tmp)

proc buildRange(tree: var QuadTree, lo, hi, depth: int, cx, cy, half: float32): int32 =
  ## The node for the points order[lo ..< hi], which all share the first `depth` quadrant digits of their key.
  result = tree.newNode(cx, cy, half)
  let node = int(result)
  tree.nodes[node].mass = float32(hi - lo)
  tree.nodes[node].sx = float32(tree.sumX[hi] - tree.sumX[lo])
  tree.nodes[node].sy = float32(tree.sumY[hi] - tree.sumY[lo])
  tree.nodes[node].leaf = int32(tree.order[lo] and IdxMask)
  if hi - lo == 1: return
  if depth >= MaxDepth:
    tree.nodes[node].bucket = true
    return
  tree.nodes[node].leaf = -1
  let shift = IdxBits + 2 * (MaxDepth - 1 - depth)
  let h = half * 0.5'f32
  var j = lo
  for q in 0 ..< 4:
    var last = j
    while last < hi and int((tree.order[last] shr shift) and 3) == q: inc last
    if last > j:
      let c = tree.buildRange(j, last, depth + 1, cx + (if (q and 1) != 0: h else: -h), cy + (if (q and 2) != 0: h else: -h), h)
      tree.nodes[node].child[q] = c
      j = last

proc build*(tree: var QuadTree, xs, ys: openArray[float32], n: int) =
  ## Bottom-up: the points are sorted by their Morton code (the quadrant digits down to MaxDepth), then every cell is a
  ## contiguous range of the sorted order, its mass and centre of mass come from prefix sums. Same cells as inserting
  ## the points one by one, but no pointer chasing through the tree for each point.
  tree.count = 0
  if n == 0: return
  doAssert n <= int(IdxMask)
  var minX, minY = high(float32)
  var maxX, maxY = low(float32)
  for i in 0 ..< n:
    minX = min(minX, xs[i]); maxX = max(maxX, xs[i])
    minY = min(minY, ys[i]); maxY = max(maxY, ys[i])
  let half = max(max(maxX - minX, maxY - minY) * 0.5'f32, 1'f32) * 1.001'f32
  let cx = (minX + maxX) * 0.5'f32
  let cy = (minY + maxY) * 0.5'f32
  let scale = float64(1 shl MaxDepth) / (2.0 * float64(half))
  let x0 = float64(cx) - float64(half)
  let y0 = float64(cy) - float64(half)
  let top = (1'u64 shl MaxDepth) - 1
  if tree.order.len < n:
    tree.order.setLen(n); tree.tmp.setLen(n)
    tree.sumX.setLen(n + 1); tree.sumY.setLen(n + 1)
  for i in 0 ..< n:
    let kx = min(top, uint64(max(0.0, (float64(xs[i]) - x0) * scale)))
    let ky = min(top, uint64(max(0.0, (float64(ys[i]) - y0) * scale)))
    let key = spread(kx) or (spread(ky) shl 1)        # interleave: x is the low bit of each digit, as in `quadrant`
    tree.order[i] = (key shl IdxBits) or uint64(i)
  tree.order.radixSort(tree.tmp, n)
  tree.sumX[0] = 0; tree.sumY[0] = 0
  for k in 0 ..< n:
    let i = int(tree.order[k] and IdxMask)
    tree.sumX[k + 1] = tree.sumX[k] + float64(xs[i])
    tree.sumY[k + 1] = tree.sumY[k] + float64(ys[i])
  discard tree.buildRange(0, n, 0, cx, cy, half)

proc repulse*(tree: QuadTree, i: int, x, y, k2, theta, cutoff: float32, fx, fy: var float32) =
  ## Adds the Coulomb repulsion  F = k^2 / d  (pointing away) of all other points on the point at (x, y).
  ## Points farther away than `cutoff` are ignored: separate components must not push each other out of sight.
  if tree.count == 0: return
  var stack: array[128, int32]
  var stackSize = 1
  stack[0] = 0
  let theta2 = theta * theta
  while stackSize > 0:
    dec stackSize
    let node = tree.nodes[stack[stackSize]].unsafeAddr
    if node.mass == 0: continue
    let isLeaf = node.leaf >= 0 or node.bucket
    if isLeaf and node.leaf == int32(i) and not node.bucket: continue
    let mx = node.sx / node.mass
    let my = node.sy / node.mass
    var dx = x - mx
    var dy = y - my
    var d2 = dx * dx + dy * dy
    let size = node.half * 2
    let reach = cutoff + node.half * 1.5'f32
    if d2 > reach * reach: continue
    if isLeaf or size * size < theta2 * d2:
      if d2 > cutoff * cutoff: continue
      if d2 < 1e-4'f32:                        # coincident: push apart along a fixed, point-dependent direction
        let angle = float32(i) * 2.399963'f32
        dx = cos(angle); dy = sin(angle); d2 = 1
      let force = k2 * node.mass / d2                # (k^2 / d) * (1 / d) to normalise (dx, dy)
      fx += dx * force
      fy += dy * force
    else:
      for child in node.child:
        if child != NoChild and stackSize < stack.len: (stack[stackSize] = child; inc stackSize)

proc query*(tree: QuadTree, px, py, r: float32, found: var seq[int32]) =
  ## Points whose quadtree cell touches the circle (px, py, r), as candidates for an exact test by the caller.
  found.setLen(0)
  if tree.count == 0: return
  var stack: array[128, int32]
  var stackSize = 1
  stack[0] = 0
  while stackSize > 0:
    dec stackSize
    let node = tree.nodes[stack[stackSize]].unsafeAddr
    if node.mass == 0: continue
    if abs(px - node.cx) > node.half + r or abs(py - node.cy) > node.half + r: continue
    if node.leaf >= 0: found.add node.leaf
    else:
      for child in node.child:
        if child != NoChild and stackSize < stack.len: (stack[stackSize] = child; inc stackSize)
