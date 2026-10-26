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

proc computeTargets*(state: var CanvasState) =
  for article in state.articles.mvalues:
    article.baseX = (article.publishedAt.float - state.t0) / 3600.0 * XPerHour

  type Placement = tuple[id: string, lane: int]
  var islandLanes = newSeq[int](state.islands.len)
  var placements = newSeq[seq[Placement]](state.islands.len)

  for islandIndex, isl in state.islands:
    var lanes: seq[seq[tuple[a, b: float]]]
    var keyedClusters: seq[(float32, string)]
    for cid in isl.clusters: keyedClusters.add (-state.clusters[cid].importanceScore, cid)
    keyedClusters.sort()
    for (_, cid) in keyedClusters:
      var keyedMembers: seq[(float, string)]
      for id in state.clusters[cid].articles: keyedMembers.add (state.articles[id].baseX, id)
      keyedMembers.sort()
      var members: seq[string]
      for member in keyedMembers: members.add member[1]
      # greedy row partition inside the cluster
      var rowEnd: seq[float]
      var rowOf = newSeq[int](members.len)
      var xmin = Inf
      var xmax = -Inf
      for k, id in members:
        let article = addr state.articles[id]
        let left = article.baseX - article.width.float / 2
        let right = article.baseX + article.width.float / 2
        xmin = min(xmin, left)
        xmax = max(xmax, right)
        var row = -1
        for rowIndex in 0 ..< rowEnd.len:
          if rowEnd[rowIndex] + 16 <= left:
            row = rowIndex
            break
        if row < 0:
          if rowEnd.len < 5:
            rowEnd.add right
            row = rowEnd.high
          else:
            row = 0
            for rowIndex in 1 ..< rowEnd.len:
              if rowEnd[rowIndex] < rowEnd[row]: row = rowIndex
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
            for occupant in lanes[L + k]:
              if occupant.a < xmax and xmin < occupant.b:
                ok = false
                break
          if not ok: break
        if ok: break
        inc L
      while lanes.len < L + rows: lanes.add @[]
      for k in 0 ..< rows: lanes[L + k].add (xmin, xmax)
      for k, id in members: placements[islandIndex].add (id, L + rowOf[k])
    islandLanes[islandIndex] = lanes.len

  # stack islands: most important at the centre, alternating up / down
  var top = 0.0
  var bottom = 0.0
  const Gap = 300.0
  for islandIndex in 0 ..< state.islands.len:
    let h = max(1, islandLanes[islandIndex]).float * RowH
    var y0: float
    if islandIndex == 0:
      y0 = -h / 2
      top = y0
      bottom = y0 + h
    elif -top <= bottom:
      y0 = top - Gap - h
      top = y0
    else:
      y0 = bottom + Gap
      bottom = y0 + h
    for (id, lane) in placements[islandIndex]:
      let article = addr state.articles[id]
      article.targetX = article.baseX
      article.targetY = y0 + lane.float * RowH + RowH / 2
      if not article.placed:
        article.placed = true
        article.worldX = article.targetX + FlyIn
        article.worldY = article.targetY
  state.physicsActive = true

proc updateBounds*(state: var CanvasState) =
  for cluster in state.clusters.mvalues:
    cluster.minX = Inf; cluster.minY = Inf; cluster.maxX = -Inf; cluster.maxY = -Inf
    var sx, sy = 0.0
    for id in cluster.articles:
      let article = addr state.articles[id]
      cluster.minX = min(cluster.minX, article.worldX - article.width.float / 2)
      cluster.maxX = max(cluster.maxX, article.worldX + article.width.float / 2)
      cluster.minY = min(cluster.minY, article.worldY - article.height.float / 2)
      cluster.maxY = max(cluster.maxY, article.worldY + article.height.float / 2)
      sx += article.worldX
      sy += article.worldY
    let n = max(1, cluster.articles.len).float
    cluster.centroidX = sx / n
    cluster.centroidY = sy / n
  for isl in state.islands.mitems:
    isl.minX = Inf; isl.minY = Inf; isl.maxX = -Inf; isl.maxY = -Inf
    var wsum, wx, wy = 0.0
    for cid in isl.clusters:
      let cluster = addr state.clusters[cid]
      let wgt = cluster.importanceScore.float * (1 + cluster.articles.len.float)
      wsum += wgt
      wx += cluster.centroidX * wgt
      wy += cluster.centroidY * wgt
      isl.minX = min(isl.minX, cluster.minX)
      isl.maxX = max(isl.maxX, cluster.maxX)
      isl.minY = min(isl.minY, cluster.minY)
      isl.maxY = max(isl.maxY, cluster.maxY)
    if wsum > 0:
      isl.centerX = wx / wsum
      isl.centerY = wy / wsum

proc updatePositions*(state: var CanvasState, dtIn: float): bool =
  ## One relaxation step. Returns true while the layout is still moving.
  let deltaSeconds = min(dtIn, 1.0 / 30)
  var arts: seq[ptr Article]
  for article in state.articles.mvalues: arts.add addr article
  let n = arts.len
  if n == 0: return false

  # cluster centroids (current positions)
  var sums = initTable[string, tuple[y: float, n: int]]()
  for article in arts:
    var sum = sums.getOrDefault(article.clusterId, (0.0, 0))
    sum.y += article.worldY
    inc sum.n
    sums[article.clusterId] = sum

  var fx = newSeq[float](n)
  var fy = newSeq[float](n)
  for i, article in arts:
    fx[i] = -KHomeX * (article.worldX - article.targetX)
    fy[i] = -KHomeY * (article.worldY - article.targetY)
    let sum = sums[article.clusterId]
    if sum.n > 1: fy[i] += KAttract * (sum.y / sum.n.float - article.worldY)

  # spatial hash for the repulsion pass
  var head = newSeq[int32](GridSlots)
  for h in head.mitems: h = -1
  var nxt = newSeq[int32](n)
  var stamp = newSeq[int32](n)
  for i in 0 ..< n: stamp[i] = -1
  template slot(cx, cy: int): int = ((cx * 73856093) xor (cy * 19349663)) and (GridSlots - 1)
  for i, article in arts:
    let cell = slot(floor(article.worldX / GridW).int, floor(article.worldY / GridH).int)
    nxt[i] = head[cell]
    head[cell] = i.int32
  for i, article in arts:
    let cx = floor(article.worldX / GridW).int
    let cy = floor(article.worldY / GridH).int
    for gx in cx - 1 .. cx + 1:
      for gy in cy - 1 .. cy + 1:
        var j = head[slot(gx, gy)]
        while j >= 0:
          let otherIndex = j.int
          j = nxt[otherIndex]
          if otherIndex <= i or stamp[otherIndex] == i.int32: continue
          stamp[otherIndex] = i.int32
          let other = arts[otherIndex]
          let dx = article.worldX - other.worldX
          let dy = article.worldY - other.worldY
          let overlapX = (article.width.float + other.width.float) / 2 + Margin - abs(dx)
          let overlapY = (article.height.float + other.height.float) / 2 + Margin - abs(dy)
          if overlapX <= 0 or overlapY <= 0: continue
          let d2 = max(dx * dx + dy * dy, 2500.0)
          let repulsion = min(MaxF, KRepel / d2)
          let sy = if dy > 0: 1.0 elif dy < 0: -1.0 elif i mod 2 == 0: 1.0 else: -1.0
          let sx = if dx > 0: 1.0 elif dx < 0: -1.0 else: 1.0
          fy[i] += sy * repulsion
          fy[otherIndex] -= sy * repulsion
          fx[i] += sx * repulsion * 0.15
          fx[otherIndex] -= sx * repulsion * 0.15

  var energy = 0.0
  var flying = false
  let damp = exp(-Damp * deltaSeconds)
  for i, article in arts:
    article.velX = (article.velX + fx[i] * deltaSeconds) * damp
    article.velY = (article.velY + fy[i] * deltaSeconds) * damp
    article.worldX += article.velX * deltaSeconds
    article.worldY += article.velY * deltaSeconds
    if not article.landed:
      if abs(article.worldX - article.baseX) <= MaxDx: article.landed = true
      else: flying = true
    if article.landed:
      let lo = article.baseX - MaxDx
      let hi = article.baseX + MaxDx
      if article.worldX < lo: (article.worldX = lo; article.velX = 0)
      elif article.worldX > hi: (article.worldX = hi; article.velX = 0)
    energy += abs(article.velX) + abs(article.velY)
  updateBounds(state)
  state.physicsActive = flying or energy / n.float > 0.6
  state.physicsActive
