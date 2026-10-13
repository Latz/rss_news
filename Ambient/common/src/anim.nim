## Easing + timing helpers (pure, unit-testable).

proc easeOutCubic*(t: float32): float32 =
  ## f(t) = 1 - (1 - t)^3
  let c = max(0'f32, min(1'f32, t))
  let u = 1'f32 - c
  1'f32 - u * u * u

proc clamp01*(v: float32): float32 = max(0'f32, min(1'f32, v))

const
  MorphMs* = 400
  ExpandMs* = 150
  SlidePx* = 10'f32
