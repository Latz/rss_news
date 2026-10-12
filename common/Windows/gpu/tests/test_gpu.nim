## Headless tests of the hand-written COM bindings (wingpu): DirectWrite text
## measuring, and the whole D3D11 / Direct2D / DirectComposition pipeline on a
## hidden window (falls back to the WARP software device without a GPU).
## Needs a Windows desktop session, not a GUI you look at.

import std/unittest
import winim/lean
import wingpu

type Brush = enum
  ## Roles of the test's brush set; wingpu itself only knows indices.
  brNew, brOld, brNormal, brAccent, brHamBg, brHamIcon, brLoad

proc `[]`(brushes: seq[ComP], role: Brush): ComP = brushes[ord role]

proc toUtf16Z(s: string): seq[uint16] =
  let wide = newWideCString(s)
  result = newSeq[uint16](wide.len + 1)
  for i in 0 ..< wide.len: result[i] = cast[uint16](wide[i])

proc width(fmt: ComP, s: string): float32 =
  var lay = createLayout(fmt, toUtf16Z(s), 100000, 200)
  result = metrics(lay).width
  release(lay)

proc widthWithSpace(fmt: ComP, s: string): float32 =
  var lay = createLayout(fmt, toUtf16Z(s), 100000, 200)
  result = metrics(lay).widthIncludingTrailingWhitespace
  release(lay)

suite "gpu: DirectWrite":
  test "a layout has a positive size and its baseline lies inside the line":
    var fmt = createFormat("Segoe UI", false, 16, false)
    check fmt != nil
    var lay = createLayout(fmt, toUtf16Z("Hello world"), 100000, 200)
    check lay != nil
    let m = metrics(lay)
    check m.width > 20 and m.height > 10
    check m.lineCount == 1
    let b = baseline(lay)
    check b > 0 and b < m.height
    release(lay); release(fmt)
    check fmt == nil and lay == nil

  test "longer text is wider, bigger text is proportionally wider":
    var small = createFormat("Segoe UI", false, 16, false)
    var big   = createFormat("Segoe UI", false, 32, false)
    check width(small, "Hello world") > width(small, "Hello")
    let ratio = width(big, "Hello world") / width(small, "Hello world")
    check ratio > 1.8 and ratio < 2.2
    release(small); release(big)

  test "bold is at least as wide as regular":
    var reg  = createFormat("Segoe UI", false, 16, false)
    var bold = createFormat("Segoe UI", true, 16, false)
    check width(bold, "Reuters: ") >= width(reg, "Reuters: ")
    release(reg); release(bold)

  test "trailing whitespace counts only in widthIncludingTrailingWhitespace":
    var fmt = createFormat("Segoe UI", false, 16, false)
    check widthWithSpace(fmt, "name: ") > width(fmt, "name: ")
    check widthWithSpace(fmt, "name:") == width(fmt, "name:")
    release(fmt)

  test "an unknown font family still produces a usable format (system fallback)":
    var fmt = createFormat("No Such Font Family 42", false, 16, false)
    check fmt != nil
    check width(fmt, "abc") > 0
    release(fmt)

  test "a centred format keeps the measured width of the text":
    var left = createFormat("Segoe UI", false, 16, false)
    var mid  = createFormat("Segoe UI", false, 16, true)
    check abs(width(left, "Loading") - width(mid, "Loading")) < 0.5
    release(left); release(mid)

  test "an empty text yields nil instead of crashing":
    var fmt = createFormat("Segoe UI", false, 16, false)
    check createLayout(fmt, newSeq[uint16](), 100, 20) == nil
    release(fmt)

  test "release is safe on a nil pointer":
    var p: ComP = nil
    release(p)
    check p == nil

proc testWindow(w, h: int32): HWND =
  # WS_EX_NOREDIRECTIONBITMAP (0x00200000) like the ticker; never shown
  CreateWindowExW(DWORD(0x00200000), "STATIC", "gpu-test", DWORD(WS_POPUP),
                  0, 0, w, h, 0, 0, GetModuleHandleW(nil), nil)

let palette = [color(255, 100, 100), color(130, 130, 130),
               color(240, 240, 240), color(64, 156, 255),
               color(30, 30, 30), color(220, 220, 220),
               color(200, 200, 200)]

suite "gpu: device, swapchain and composition":
  setup:
    let hwnd = testWindow(240, 60)
  teardown:
    discard DestroyWindow(hwnd)

  test "initGpu builds every object and releaseGpu tears them down":
    var g: Gpu
    check hwnd != 0
    check initGpu(g, hwnd, 240, 60, palette)
    check g.deviceContext != nil and g.width == 240 and g.height == 60
    check g.brushes.len == palette.len
    for brush in g.brushes: check brush != nil
    releaseGpu(g)
    check g.deviceContext == nil and g.width == 0
    check g.brushes.len == 0

  test "a frame with every drawing call presents":
    var g: Gpu
    check initGpu(g, hwnd, 240, 60, palette)
    var fmt = createFormat("Segoe UI", false, 16, false)
    var lay = createLayout(fmt, toUtf16Z("Headline text"), 100000, 60)
    g.beginFrame()
    clear(g.deviceContext, color(20, 20, 20, 0.5))
    pushClip(g.deviceContext, 12, 0, 228, 60)
    drawLayout(g.deviceContext, 12.5, 0, lay, g.brushes[brNormal])
    fillEllipse(g.deviceContext, 100, 30, 4, 4, g.brushes[brOld])
    popClip(g.deviceContext)
    fillRect(g.deviceContext, 0, 0, 60, 60, g.brushes[brHamBg])
    check g.endDrawFrame() >= 0
    check g.presentFrame() >= 0          # S_OK, or DXGI_STATUS_OCCLUDED for the hidden window
    release(lay); release(fmt)
    releaseGpu(g)

  test "resizeGpu changes the swapchain and drawing still works":
    var g: Gpu
    check initGpu(g, hwnd, 240, 60, palette)
    check resizeGpu(g, 240, 60)                 # same size: nothing to do
    check resizeGpu(g, 400, 80)
    check g.width == 400 and g.height == 80
    g.beginFrame()
    clear(g.deviceContext, color(0, 0, 0))
    check g.endDrawFrame() >= 0
    check g.presentFrame() >= 0
    check resizeGpu(g, 0, 0)                    # clamped to 1x1, never invalid
    check g.width == 1 and g.height == 1
    releaseGpu(g)

  test "setBrushColors replaces the brushes":
    var g: Gpu
    check initGpu(g, hwnd, 240, 60, palette)
    var other = palette
    other[ord brNormal] = color(0, 0, 0)
    check setBrushColors(g, other)
    check g.brushes[brNormal] != nil
    let before = g.brushes[brNormal]
    other[ord brNormal] = color(9, 9, 9)
    check setBrushColors(g, other)
    check g.brushes[brNormal] == before     # same count: recoloured in place
    g.beginFrame()
    fillRect(g.deviceContext, 0, 0, 10, 10, g.brushes[brNormal])
    check g.endDrawFrame() >= 0
    releaseGpu(g)

  test "setBrushColors on an uninitialized Gpu fails cleanly":
    var g: Gpu
    check not setBrushColors(g, palette)
    check g.brushes.len == 0

  test "initGpu on a live Gpu re-initializes without leaking":
    var g: Gpu
    check initGpu(g, hwnd, 240, 60, palette)
    check initGpu(g, hwnd, 300, 70, palette)
    check g.width == 300 and g.brushes.len == palette.len
    releaseGpu(g)

  test "the GPU can be rebuilt after a release (device-lost recovery path)":
    var g: Gpu
    check initGpu(g, hwnd, 240, 60, palette)
    releaseGpu(g)
    check initGpu(g, hwnd, 240, 60, palette)
    g.beginFrame()
    clear(g.deviceContext, color(1, 2, 3))
    check g.endDrawFrame() >= 0
    releaseGpu(g)

  test "waitFrame returns within the timeout":
    var g: Gpu
    check initGpu(g, hwnd, 240, 60, palette)
    g.waitFrame(50)
    releaseGpu(g)
