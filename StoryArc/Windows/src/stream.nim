## Streamgraph data: every story is a band whose thickness is its article rate (6 h buckets, smoothed), the bands are
## stacked around a centre line. Pure computation, drawing and hit-testing live in storyarc.nim.
import std/math
import model

const Bucket* = 6 * 3600'i64

type
  Stream* = object
    t0*: int64                  ## start of bucket 0
    nb*: int
    order*: seq[int32]          ## story indices, bottom to top (by time of the thickest part)
    y0*, y1*: seq[seq[float32]] ## per layer (parallel to `order`), per bucket: band edges in articles, centred on 0
    peak*: seq[int]             ## per layer: bucket where the band is thickest
    total*: float32             ## thickness of the thickest bucket column

proc smooth(v: seq[float32]): seq[float32] =
  ## One pass of [1 2 1] / 4.
  result = newSeq[float32](v.len)
  for b in 0 ..< v.len:
    let l = if b > 0: v[b - 1] else: 0'f32
    let r = if b + 1 < v.len: v[b + 1] else: 0'f32
    result[b] = (l + 2 * v[b] + r) / 4

proc buildStream*(arts: seq[Article], stories: seq[Story], shown: seq[int32]): Stream =
  ## The bands of the `shown` stories. Empty when there is nothing to show.
  if shown.len == 0: return
  var tmin = high(int64)
  var tmax = low(int64)
  for si in shown:
    tmin = min(tmin, stories[si].first)
    tmax = max(tmax, stories[si].last)
  result.t0 = (tmin div Bucket) * Bucket - Bucket
  result.nb = int((tmax - result.t0) div Bucket) + 3
  let nb = result.nb
  var flows = newSeq[seq[float32]](shown.len)
  var peaks = newSeq[int](shown.len)
  for k, si in shown:
    var raw = newSeq[float32](nb)
    for ai in stories[si].arts: raw[int((arts[ai].ts - result.t0) div Bucket)] += 1
    var v = smooth(smooth(raw))
    # a thin base along the story's lifetime keeps single-article stories visible
    let b0 = int((stories[si].first - result.t0) div Bucket)
    let b1 = int((stories[si].last - result.t0) div Bucket)
    for b in max(0, b0 - 1) .. min(nb - 1, b1 + 1): v[b] += 0.22'f32
    var best = 0
    for b in 1 ..< nb:
      if v[b] > v[best]: best = b
    flows[k] = v
    peaks[k] = best
  var idx = newSeq[int](shown.len)
  for k in 0 ..< idx.len: idx[k] = k
  # stable order: by peak, ties by original position (sort is not stable, so compare the position as well)
  for i in 1 ..< idx.len:
    let x = idx[i]
    var j = i - 1
    while j >= 0 and (peaks[idx[j]] > peaks[x]):
      idx[j + 1] = idx[j]
      dec j
    idx[j + 1] = x
  var tot = newSeq[float32](nb)
  for k in idx:
    for b in 0 ..< nb: tot[b] += flows[k][b]
  for b in 0 ..< nb: result.total = max(result.total, tot[b])
  var acc = newSeq[float32](nb)
  for b in 0 ..< nb: acc[b] = -tot[b] / 2
  for k in idx:
    var a0 = newSeq[float32](nb)
    var a1 = newSeq[float32](nb)
    for b in 0 ..< nb:
      a0[b] = acc[b]
      acc[b] += flows[k][b]
      a1[b] = acc[b]
    result.order.add shown[k]
    result.y0.add a0
    result.y1.add a1
    result.peak.add peaks[k]

proc sampleAt*(v: seq[float32], p: float32): float32 =
  ## Value at bucket position `p` (bucket b is centred on p = b + 0.5); smooth step between neighbouring centres, so
  ## the band edges leave every centre horizontally.
  if v.len == 0: return 0
  let q = p - 0.5'f32
  if q <= 0: return v[0]
  if q >= float32(v.len - 1): return v[^1]
  let b = int(floor(q))
  let u = q - float32(b)
  let s = u * u * (3 - 2 * u)
  v[b] + (v[b + 1] - v[b]) * s
