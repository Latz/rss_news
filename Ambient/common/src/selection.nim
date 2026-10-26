import std/math
import types

const
  CooldownSec = 300
  CooldownPenalty = 2.0'f32

proc priorityWeight(priority: PriorityLevel): float32 =
  case priority
  of plBreaking: 3.0
  of plHigh: 2.0
  of plNormal: 1.0
  of plLow: 0.5

proc scoreOf*(item: HeadlineItem, now: int64): float32 =
  let ageH = max(0.0, (now - item.pubTime).float / 3600.0)
  var score = priorityWeight(item.priority)
  score += float32(exp(-ageH / 6.0))
  score += min(0.9'f32, 0.3'f32 * float32(max(0, item.publishers.len - 1)))
  score -= 0.4'f32 * float32(item.impressionCount)
  if item.lastShownTimestamp > 0 and now - item.lastShownTimestamp < CooldownSec:
    score -= CooldownPenalty
  score

proc pickNext*(items: var seq[HeadlineItem], current: int, now: int64): int =
  ## Recomputes effectiveScore and returns the best index that is not `current`
  ## (or `current` itself when it is the only choice, -1 when empty).
  if items.len == 0: return -1
  var best = -1
  for i in 0 ..< items.len:
    items[i].effectiveScore = scoreOf(items[i], now)
    if i == current and items.len > 1: continue
    if best < 0 or items[i].effectiveScore > items[best].effectiveScore or
       (items[i].effectiveScore == items[best].effectiveScore and
        items[i].lastShownTimestamp < items[best].lastShownTimestamp):
      best = i
  if best < 0: current else: best
