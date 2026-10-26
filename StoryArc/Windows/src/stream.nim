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

proc smooth(values: seq[float32]): seq[float32] =
  ## One pass of [1 2 1] / 4.
  result = newSeq[float32](values.len)
  for bucket in 0 ..< values.len:
    let left = if bucket > 0: values[bucket - 1] else: 0'f32
    let right = if bucket + 1 < values.len: values[bucket + 1] else: 0'f32
    result[bucket] = (left + 2 * values[bucket] + right) / 4

proc buildStream*(arts: seq[Article], stories: seq[Story], shown: seq[int32]): Stream =
  ## The bands of the `shown` stories. Empty when there is nothing to show.
  if shown.len == 0: return
  var tmin = high(int64)
  var tmax = low(int64)
  for storyIndex in shown:
    tmin = min(tmin, stories[storyIndex].first)
    tmax = max(tmax, stories[storyIndex].last)
  result.t0 = (tmin div Bucket) * Bucket - Bucket
  result.nb = int((tmax - result.t0) div Bucket) + 3
  let bucketCount = result.nb
  var flows = newSeq[seq[float32]](shown.len)
  var peaks = newSeq[int](shown.len)
  for k, storyIndex in shown:
    var raw = newSeq[float32](bucketCount)
    for articleIndex in stories[storyIndex].arts: raw[int((arts[articleIndex].ts - result.t0) div Bucket)] += 1
    var values = smooth(smooth(raw))
    # a thin base along the story's lifetime keeps single-article stories visible
    let b0 = int((stories[storyIndex].first - result.t0) div Bucket)
    let lastBucket = int((stories[storyIndex].last - result.t0) div Bucket)
    for bucket in max(0, b0 - 1) .. min(bucketCount - 1, lastBucket + 1): values[bucket] += 0.22'f32
    var best = 0
    for bucket in 1 ..< bucketCount:
      if values[bucket] > values[best]: best = bucket
    flows[k] = values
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
  var tot = newSeq[float32](bucketCount)
  for k in idx:
    for bucket in 0 ..< bucketCount: tot[bucket] += flows[k][bucket]
  for bucket in 0 ..< bucketCount: result.total = max(result.total, tot[bucket])
  var acc = newSeq[float32](bucketCount)
  for bucket in 0 ..< bucketCount: acc[bucket] = -tot[bucket] / 2
  for k in idx:
    var a0 = newSeq[float32](bucketCount)
    var cumulative = newSeq[float32](bucketCount)
    for bucket in 0 ..< bucketCount:
      a0[bucket] = acc[bucket]
      acc[bucket] += flows[k][bucket]
      cumulative[bucket] = acc[bucket]
    result.order.add shown[k]
    result.y0.add a0
    result.y1.add cumulative
    result.peak.add peaks[k]

proc sampleAt*(values: seq[float32], position: float32): float32 =
  ## Value at bucket position `p` (bucket b is centred on p = b + 0.5); smooth step between neighbouring centres, so
  ## the band edges leave every centre horizontally.
  if values.len == 0: return 0
  let shifted = position - 0.5'f32
  if shifted <= 0: return values[0]
  if shifted >= float32(values.len - 1): return values[^1]
  let bucket = int(floor(shifted))
  let fraction = shifted - float32(bucket)
  let smoothed = fraction * fraction * (3 - 2 * fraction)
  values[bucket] + (values[bucket + 1] - values[bucket]) * smoothed
