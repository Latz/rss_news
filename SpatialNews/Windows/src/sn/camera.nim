## Infinite-canvas camera: damped follow, cursor-anchored zoom, inertia.
import std/math
import types

const
  MinZoom* = 0.02
  MaxZoom* = 6.0

proc newCamera*(): Camera =
  Camera(zoom: 0.5, targetZoom: 0.5)

proc worldToScreen*(c: Camera, vw, vh: int, wx, wy: float): (float, float) {.inline.} =
  ((wx - c.x) * c.zoom + vw.float / 2, (wy - c.y) * c.zoom + vh.float / 2)

proc screenToWorld*(c: Camera, vw, vh: int, sx, sy: float): (float, float) {.inline.} =
  ((sx - vw.float / 2) / c.zoom + c.x, (sy - vh.float / 2) / c.zoom + c.y)

proc panBy*(c: var Camera, dxScreen, dyScreen: float) =
  c.x -= dxScreen / c.zoom
  c.y -= dyScreen / c.zoom
  c.targetX = c.x
  c.targetY = c.y
  c.anchorOn = false

proc zoomAt*(c: var Camera, vw, vh: int, sx, sy, factor: float) =
  ## Zoom so the world point under (sx, sy) stays fixed on screen.
  let (wx, wy) = screenToWorld(c, vw, vh, sx, sy)
  c.targetZoom = clamp(c.targetZoom * factor, MinZoom, MaxZoom)
  c.anchorOn = true
  c.anchorWx = wx
  c.anchorWy = wy
  c.anchorSx = sx
  c.anchorSy = sy
  c.targetX = wx - (sx - vw.float / 2) / c.targetZoom
  c.targetY = wy - (sy - vh.float / 2) / c.targetZoom
  c.velX = 0
  c.velY = 0

proc flyTo*(c: var Camera, x, y, zoom: float) =
  c.anchorOn = false
  c.targetX = x
  c.targetY = y
  c.targetZoom = clamp(zoom, MinZoom, MaxZoom)
  c.velX = 0
  c.velY = 0

proc updateCamera*(c: var Camera, dt: float, vw, vh: int, dragging: bool): bool =
  ## Advances the camera; returns true while anything is still moving.
  let a = 1.0 - exp(-dt * 10.0)
  let lz = ln(c.zoom)
  let lt = ln(c.targetZoom)
  if abs(lt - lz) > 1e-4:
    c.zoom = exp(lz + (lt - lz) * a)
    result = true
  else:
    c.zoom = c.targetZoom
  if c.anchorOn:
    c.x = c.anchorWx - (c.anchorSx - vw.float / 2) / c.zoom
    c.y = c.anchorWy - (c.anchorSy - vh.float / 2) / c.zoom
    c.targetX = c.anchorWx - (c.anchorSx - vw.float / 2) / c.targetZoom
    c.targetY = c.anchorWy - (c.anchorSy - vh.float / 2) / c.targetZoom
    if c.zoom == c.targetZoom: c.anchorOn = false
  else:
    let dx = c.targetX - c.x
    let dy = c.targetY - c.y
    if abs(dx) * c.zoom > 0.05 or abs(dy) * c.zoom > 0.05:
      c.x += dx * a
      c.y += dy * a
      result = true
    else:
      c.x = c.targetX
      c.y = c.targetY
  # inertia after right/middle drag release
  if not dragging and (abs(c.velX) > 4 or abs(c.velY) > 4):
    c.x -= c.velX * dt / c.zoom
    c.y -= c.velY * dt / c.zoom
    c.targetX = c.x
    c.targetY = c.y
    let k = exp(-dt * 4.2)
    c.velX *= k
    c.velY *= k
    result = true
  elif not dragging:
    c.velX = 0
    c.velY = 0
