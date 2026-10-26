## Easing + timing helpers (pure, unit-testable).

proc easeOutCubic*(progress: float32): float32 =
  ## f(t) = 1 - (1 - t)^3
  let clamped = max(0'f32, min(1'f32, progress))
  let remaining = 1'f32 - clamped
  1'f32 - remaining * remaining * remaining

proc clamp01*(value: float32): float32 = max(0'f32, min(1'f32, value))

const
  MorphMs* = 400
  ExpandMs* = 150
  SlidePx* = 10'f32
