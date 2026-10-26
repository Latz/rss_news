import unittest2
import ../scene
import ../win32/d2d

suite "HiDPI":
  test "DIP-Groesse folgt der DPI":
    for (dpi, px) in [(96.0'f32, 1280), (120.0'f32, 1600), (144.0'f32, 1920), (192.0'f32, 2560)]:
      let gfx = Gfx(widthPx: px, heightPx: px div 2, dpi: dpi)
      check abs(gfx.dipWidth - 1280.0'f32) < 0.01
      check abs(gfx.dipHeight - 640.0'f32) < 0.01

  test "Zoom um den Mauszeiger ist DPI-unabhaengig":
    # Mausposition in Pixeln -> DIP (wie in updateInput), Zoom haelt den Weltpunkt fest
    for dpi in [96.0'f32, 144.0'f32, 192.0'f32]:
      let toDip = 96.0'f32 / dpi
      let mouseDip = (px: 700.0'f32 * dpi / 96.0'f32 * toDip, py: 300.0'f32 * dpi / 96.0'f32 * toDip)
      let cam = initCamera(1280, 640)
      let (wx, wy) = cam.screenToWorld(mouseDip.px, mouseDip.py)
      let z = cam.zoomAt(1.5, mouseDip.px, mouseDip.py)
      let (sx, sy) = z.worldToScreen(wx, wy)
      check abs(sx - 700) < 0.01
      check abs(sy - 300) < 0.01
