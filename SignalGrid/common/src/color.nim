## RGBA colour of the drawing API (gfx.nim of each platform exports it).

type
  Color* = object
    r*, g*, b*, a*: float32

proc col*(hex: uint32, alpha: float32 = 1.0): Color =
  Color(r: float32((hex shr 16) and 255) / 255, g: float32((hex shr 8) and 255) / 255,
        b: float32(hex and 255) / 255, a: alpha)

proc lerp*(start, to: Color, progress: float32): Color =
  let k = clamp(progress, 0'f32, 1'f32)
  Color(r: start.r + (to.r - start.r) * k, g: start.g + (to.g - start.g) * k, b: start.b + (to.b - start.b) * k, a: start.a + (to.a - start.a) * k)

proc withA*(color: Color, a: float32): Color = Color(r: color.r, g: color.g, b: color.b, a: a)
