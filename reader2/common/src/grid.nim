## The time grid: stories per feed and hour over the last `Hours` hours (a heat map).
import std/[tables, math]
import store/store

const Hours* = 48

type Heat* = object
  firstHour*: int64                     # unix hour (seconds div 3600) of column 0; the last column is the current hour
  counts*: Table[int64, array[Hours, int]]
  maxCount*: int

proc heat*(db: PDb, now: int64): Heat =
  result.firstHour = now div 3600 - Hours + 1
  let st = db.prepare("""SELECT feed_id, published / 3600, count(*) FROM story
    WHERE published >= ?1 AND published < ?2 GROUP BY 1, 2""")
  defer: finalize(st)
  st.bindInt(1, result.firstHour * 3600); st.bindInt(2, (result.firstHour + Hours) * 3600)
  while st.step():
    let n = int(st.colInt(2))
    result.counts.mgetOrPut(st.colInt(0), default(array[Hours, int]))[int(st.colInt(1) - result.firstHour)] = n
    result.maxCount = max(result.maxCount, n)

proc level*(h: Heat, count: int): float32 =
  ## 0 for none, else 0.25 .. 1 on a log scale, so a single story is visible next to a busy hour.
  if count <= 0 or h.maxCount <= 0: return 0
  0.25 + 0.75 * float32(ln(float(count)) / max(ln(float(h.maxCount)), 1e-9))

proc cellIds*(db: PDb, feedId, hour: int64): seq[int64] =
  ## Stories of one feed in one unix hour, newest first.
  let st = db.prepare("SELECT id FROM story WHERE feed_id = ?1 AND published >= ?2 AND published < ?3 ORDER BY published DESC")
  defer: finalize(st)
  st.bindInt(1, feedId); st.bindInt(2, hour * 3600); st.bindInt(3, hour * 3600 + 3600)
  while st.step(): result.add st.colInt(0)
