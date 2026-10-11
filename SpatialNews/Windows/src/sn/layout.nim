## Spatial layout: time on X, topic islands on Y, lane-packed targets, then a light
## spring/repulsion relaxation (`updatePositions`) that glides cards to their targets.
import std/[tables, algorithm, math]
import types

const
  KHomeY = 38.0         ## spring to layout target (1/s^2)
  KHomeX = 22.0
  KAttract = 5.0        ## F_attract = k * (y_centroid - y_i)
  KRepel = 6.0e7        ## F_repel = k / d^2   (capped by MaxF)
  MaxF = 2200.0
  Damp = 8.0
  MaxDx = 90.0          ## hard X clamp around the time position
  Margin = 14.0
  FlyIn = 1500.0        ## new cards enter from the right
  GridW = 460.0
  GridH = 300.0
  GridSlots = 8192

proc computeTargets*(s: var CanvasState) =
  for a in s.articles.mvalues:
    a.baseX = (a.publishedAt.float - s.t0) / 3600.0 * XPerHour

  type Placement = tuple[id: string, lane: int]
  var islandLanes = newSeq[int](s.islands.len)
  var placements = newSeq[seq[Placement]](s.islands.len)

  for ii, isl in s.islands:
    var lanes: seq[seq[tuple[a, b: float]]]
    var ck: seq[(float32, string)]
    for cid in isl.clusters: ck.add (-s.clusters[cid].importanceScore, cid)
    ck.sort()
    for (_, cid) in ck:
      var mk: seq[(float, string)]
      for id in s.clusters[cid].articles: mk.add (s.articles[id].baseX, id)
      mk.sort()
      var members: seq[string]
      for m in mk: members.add m[1]
      # greedy row partition inside the cluster
      var rowEnd: seq[float]
      var rowOf = newSeq[int](members.len)
      var xmin = Inf
      var xmax = -Inf
      for k, id in members:
        let a = addr s.articles[id]
        let left = a.baseX - a.width.float / 2
        let right = a.baseX + a.width.float / 2
        xmin = min(xmin, left)
        xmax = max(xmax, right)
        var row = -1
        for r in 0 ..< rowEnd.len:
          if rowEnd[r] + 16 <= left:
            row = r
            break
        if row < 0:
          if rowEnd.len < 5:
            rowEnd.add right
            row = rowEnd.high
          else:
            row = 0
            for r in 1 ..< rowEnd.len:
              if rowEnd[r] < rowEnd[row]: row = r
            rowEnd[row] = max(rowEnd[row], right)
        else:
          rowEnd[row] = right
        rowOf[k] = row
      let rows = max(1, rowEnd.len)
      xmin -= 30
      xmax += 30
      # find first lane block free over [xmin, xmax]
      var L = 0
      while true:
        var ok = true
        for k in 0 ..< rows:
          if L + k < lanes.len:
            for iv in lanes[L + k]:
              if iv.a < xmax and xmin < iv.b:
                ok = false
                break
          if not ok: break
        if ok: break
        inc L
      while lanes.len < L + rows: lanes.add @[]
      for k in 0 ..< rows: lanes[L + k].add (xmin, xmax)
      for k, id in members: placements[ii].add (id, L + rowOf[k])
    islandLanes[ii] = lanes.len

  # stack islands: most important at the centre, alternating up / down
  var top = 0.0
  var bottom = 0.0
  const Gap = 300.0
  for ii in 0 ..< s.islands.len:
    let h = max(1, islandLanes[ii]).float * RowH
    var y0: float
    if ii == 0:
      y0 = -h / 2
      top = y0
      bottom = y0 + h
    elif -top <= bottom:
      y0 = top - Gap - h
      top = y0
    else:
      y0 = bottom + Gap
      bottom = y0 + h
    for (id, lane) in placements[ii]:
      let a = addr s.articles[id]
      a.targetX = a.baseX
      a.targetY = y0 + lane.float * RowH + RowH / 2
      if not a.placed:
        a.placed = true
        a.worldX = a.targetX + FlyIn
        a.worldY = a.targetY
  s.physicsActive = true

proc updateBounds*(s: var CanvasState) =
  for cl in s.clusters.mvalues:
    cl.minX = Inf; cl.minY = Inf; cl.maxX = -Inf; cl.maxY = -Inf
    var sx, sy = 0.0
    for id in cl.articles:
      let a = addr s.articles[id]
      cl.minX = min(cl.minX, a.worldX - a.width.float / 2)
      cl.maxX = max(cl.maxX, a.worldX + a.width.float / 2)
      cl.minY = min(cl.minY, a.worldY - a.height.float / 2)
      cl.maxY = max(cl.maxY, a.worldY + a.height.float / 2)
      sx += a.worldX
      sy += a.worldY
    let n = max(1, cl.articles.len).float
    cl.centroidX = sx / n
    cl.centroidY = sy / n
  for isl in s.islands.mitems:
    isl.minX = Inf; isl.minY = Inf; isl.maxX = -Inf; isl.maxY = -Inf
    var wsum, wx, wy = 0.0
    for cid in isl.clusters:
      let cl = addr s.clusters[cid]
      let wgt = cl.importanceScore.float * (1 + cl.articles.len.float)
      wsum += wgt
      wx += cl.centroidX * wgt
      wy += cl.centroidY * wgt
      isl.minX = min(isl.minX, cl.minX)
      isl.maxX = max(isl.maxX, cl.maxX)
      isl.minY = min(isl.minY, cl.minY)
      isl.maxY = max(isl.maxY, cl.maxY)
    if wsum > 0:
      isl.centerX = wx / wsum
      isl.centerY = wy / wsum

proc updatePositions*(s: var CanvasState, dtIn: float): bool =
  ## One relaxation step. Returns true while the layout is still moving.
  let dt = min(dtIn, 1.0 / 30)
  var arts: seq[ptr Article]
  for a in s.articles.mvalues: arts.add addr a
  let n = arts.len
  if n == 0: return false

  # cluster centroids (current positions)
  var sums = initTable[string, tuple[y: float, n: int]]()
  for a in arts:
    var e = sums.getOrDefault(a.clusterId, (0.0, 0))
    e.y += a.worldY
    inc e.n
    sums[a.clusterId] = e

  var fx = newSeq[float](n)
  var fy = newSeq[float](n)
  for i, a in arts:
    fx[i] = -KHomeX * (a.worldX - a.targetX)
    fy[i] = -KHomeY * (a.worldY - a.targetY)
    let e = sums[a.clusterId]
    if e.n > 1: fy[i] += KAttract * (e.y / e.n.float - a.worldY)

  # spatial hash for the repulsion pass
  var head = newSeq[int32](GridSlots)
  for h in head.mitems: h = -1
  var nxt = newSeq[int32](n)
  var stamp = newSeq[int32](n)
  for i in 0 ..< n: stamp[i] = -1
  template slot(cx, cy: int): int = ((cx * 73856093) xor (cy * 19349663)) and (GridSlots - 1)
  for i, a in arts:
    let sl = slot(floor(a.worldX / GridW).int, floor(a.worldY / GridH).int)
    nxt[i] = head[sl]
    head[sl] = i.int32
  for i, a in arts:
    let cx = floor(a.worldX / GridW).int
    let cy = floor(a.worldY / GridH).int
    for gx in cx - 1 .. cx + 1:
      for gy in cy - 1 .. cy + 1:
        var j = head[slot(gx, gy)]
        while j >= 0:
          let jj = j.int
          j = nxt[jj]
          if jj <= i or stamp[jj] == i.int32: continue
          stamp[jj] = i.int32
          let b = arts[jj]
          let dx = a.worldX - b.worldX
          let dy = a.worldY - b.worldY
          let ox = (a.width.float + b.width.float) / 2 + Margin - abs(dx)
          let oy = (a.height.float + b.height.float) / 2 + Margin - abs(dy)
          if ox <= 0 or oy <= 0: continue
          let d2 = max(dx * dx + dy * dy, 2500.0)
          let f = min(MaxF, KRepel / d2)
          let sy = if dy > 0: 1.0 elif dy < 0: -1.0 elif i mod 2 == 0: 1.0 else: -1.0
          let sx = if dx > 0: 1.0 elif dx < 0: -1.0 else: 1.0
          fy[i] += sy * f
          fy[jj] -= sy * f
          fx[i] += sx * f * 0.15
          fx[jj] -= sx * f * 0.15

  var energy = 0.0
  var flying = false
  let damp = exp(-Damp * dt)
  for i, a in arts:
    a.velX = (a.velX + fx[i] * dt) * damp
    a.velY = (a.velY + fy[i] * dt) * damp
    a.worldX += a.velX * dt
    a.worldY += a.velY * dt
    if not a.landed:
      if abs(a.worldX - a.baseX) <= MaxDx: a.landed = true
      else: flying = true
    if a.landed:
      let lo = a.baseX - MaxDx
      let hi = a.baseX + MaxDx
      if a.worldX < lo: (a.worldX = lo; a.velX = 0)
      elif a.worldX > hi: (a.worldX = hi; a.velX = 0)
    energy += abs(a.velX) + abs(a.velY)
  updateBounds(s)
  s.physicsActive = flying or energy / n.float > 0.6
  s.physicsActive
