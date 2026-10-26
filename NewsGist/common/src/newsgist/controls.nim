## Slider and list-navigation logic, free of any window system.
## The slider runs 100% (left) to 10% (right): moving right compresses more.
import std/math

const
  MinRatio* = 0.1
  MaxRatio* = 1.0

type NavKey* = enum
  nkNone, nkLeft, nkRight, nkPgUp, nkPgDn, nkHome, nkEnd, nkUp, nkDown

func snapRatio*(ratio: float): float =
  ## Whole percents within [MinRatio, MaxRatio].
  clamp(round(ratio * 100) / 100, MinRatio, MaxRatio)

func percent*(ratio: float): int = int(round(ratio * 100))

func ratioAt*(x, left, right: float): float =
  ## Ratio for a pointer at x on a track from left (100%) to right (10%).
  if right <= left: return MaxRatio
  let position = clamp((x - left) / (right - left), 0.0, 1.0)
  snapRatio(MaxRatio - position * (MaxRatio - MinRatio))

func thumbX*(ratio, left, right: float): float =
  let position = (MaxRatio - clamp(ratio, MinRatio, MaxRatio)) / (MaxRatio - MinRatio)
  left + position * (right - left)

func ratioForKey*(ratio: float, key: NavKey): float =
  ## New ratio after a slider key; other keys leave it unchanged.
  case key
  of nkRight: snapRatio(ratio - 0.05)
  of nkLeft: snapRatio(ratio + 0.05)
  of nkPgDn: snapRatio(ratio - 0.20)
  of nkPgUp: snapRatio(ratio + 0.20)
  of nkHome: MaxRatio
  of nkEnd: MinRatio
  else: ratio

func ratioForWheel*(ratio: float, notches: float): float =
  ## One wheel notch up = 5% less compression.
  snapRatio(ratio + 0.05 * round(notches))

func moveSelection*(sel, count: int, key: NavKey): int =
  ## Up/Down in the article list; stays in range.
  if count <= 0: return 0
  case key
  of nkUp: max(0, sel - 1)
  of nkDown: min(count - 1, sel + 1)
  else: clamp(sel, 0, count - 1)
