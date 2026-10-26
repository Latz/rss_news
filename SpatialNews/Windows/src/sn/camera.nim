## Infinite-canvas camera: damped follow, cursor-anchored zoom, inertia.
import std/math
import types

const
  MinZoom* = 0.02
  MaxZoom* = 6.0

proc newCamera*(): Camera =
  Camera(zoom: 0.5, targetZoom: 0.5)

proc worldToScreen*(camera: Camera, viewWidth, viewHeight: int, wx, wy: float): (float, float) {.inline.} =
  ((wx - camera.x) * camera.zoom + viewWidth.float / 2, (wy - camera.y) * camera.zoom + viewHeight.float / 2)

proc screenToWorld*(camera: Camera, viewWidth, viewHeight: int, sx, sy: float): (float, float) {.inline.} =
  ((sx - viewWidth.float / 2) / camera.zoom + camera.x, (sy - viewHeight.float / 2) / camera.zoom + camera.y)

proc panBy*(camera: var Camera, dxScreen, dyScreen: float) =
  camera.x -= dxScreen / camera.zoom
  camera.y -= dyScreen / camera.zoom
  camera.targetX = camera.x
  camera.targetY = camera.y
  camera.anchorOn = false

proc zoomAt*(camera: var Camera, viewWidth, viewHeight: int, sx, sy, factor: float) =
  ## Zoom so the world point under (sx, sy) stays fixed on screen.
  let (wx, wy) = screenToWorld(camera, viewWidth, viewHeight, sx, sy)
  camera.targetZoom = clamp(camera.targetZoom * factor, MinZoom, MaxZoom)
  camera.anchorOn = true
  camera.anchorWx = wx
  camera.anchorWy = wy
  camera.anchorSx = sx
  camera.anchorSy = sy
  camera.targetX = wx - (sx - viewWidth.float / 2) / camera.targetZoom
  camera.targetY = wy - (sy - viewHeight.float / 2) / camera.targetZoom
  camera.velX = 0
  camera.velY = 0

proc flyTo*(camera: var Camera, x, y, zoom: float) =
  camera.anchorOn = false
  camera.targetX = x
  camera.targetY = y
  camera.targetZoom = clamp(zoom, MinZoom, MaxZoom)
  camera.velX = 0
  camera.velY = 0

proc updateCamera*(camera: var Camera, deltaSeconds: float, viewWidth, viewHeight: int, dragging: bool): bool =
  ## Advances the camera; returns true while anything is still moving.
  let blend = 1.0 - exp(-deltaSeconds * 10.0)
  let logZoom = ln(camera.zoom)
  let logTarget = ln(camera.targetZoom)
  if abs(logTarget - logZoom) > 1e-4:
    camera.zoom = exp(logZoom + (logTarget - logZoom) * blend)
    result = true
  else:
    camera.zoom = camera.targetZoom
  if camera.anchorOn:
    camera.x = camera.anchorWx - (camera.anchorSx - viewWidth.float / 2) / camera.zoom
    camera.y = camera.anchorWy - (camera.anchorSy - viewHeight.float / 2) / camera.zoom
    camera.targetX = camera.anchorWx - (camera.anchorSx - viewWidth.float / 2) / camera.targetZoom
    camera.targetY = camera.anchorWy - (camera.anchorSy - viewHeight.float / 2) / camera.targetZoom
    if camera.zoom == camera.targetZoom: camera.anchorOn = false
  else:
    let dx = camera.targetX - camera.x
    let dy = camera.targetY - camera.y
    if abs(dx) * camera.zoom > 0.05 or abs(dy) * camera.zoom > 0.05:
      camera.x += dx * blend
      camera.y += dy * blend
      result = true
    else:
      camera.x = camera.targetX
      camera.y = camera.targetY
  # inertia after right/middle drag release
  if not dragging and (abs(camera.velX) > 4 or abs(camera.velY) > 4):
    camera.x -= camera.velX * deltaSeconds / camera.zoom
    camera.y -= camera.velY * deltaSeconds / camera.zoom
    camera.targetX = camera.x
    camera.targetY = camera.y
    let k = exp(-deltaSeconds * 4.2)
    camera.velX *= k
    camera.velY *= k
    result = true
  elif not dragging:
    camera.velX = 0
    camera.velY = 0
