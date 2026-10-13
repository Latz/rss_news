## RGBA colour of the drawing API (gfx.nim of each platform exports it).

type
  Color* = object
    r*, g*, b*, a*: float32

proc col*(hex: uint32, a: float32 = 1.0): Color =
  Color(r: float32((hex shr 16) and 255) / 255, g: float32((hex shr 8) and 255) / 255,
        b: float32(hex and 255) / 255, a: a)

proc lerp*(a, b: Color, t: float32): Color =
  let k = clamp(t, 0'f32, 1'f32)
  Color(r: a.r + (b.r - a.r) * k, g: a.g + (b.g - a.g) * k, b: a.b + (b.b - a.b) * k, a: a.a + (b.a - a.a) * k)

proc withA*(c: Color, a: float32): Color = Color(r: c.r, g: c.g, b: c.b, a: a)
