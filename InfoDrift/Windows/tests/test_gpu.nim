## Headless tests of the hand-written COM bindings (gpu.nim): DirectWrite text
## measuring, and the whole D3D11 / Direct2D / DirectComposition pipeline on a
## hidden window (falls back to the WARP software device without a GPU).
## Needs a Windows desktop session, not a GUI you look at.

import std/unittest
import winim/lean
import infodrift/tickerlayout
import infodrift/tickerwindow/gpu

proc width(fmt: ComP, text: string): float32 =
  var lay = createLayout(fmt, toUtf16Z(text), 100000, 200)
  result = metrics(lay).width
  release(lay)

proc widthWithSpace(fmt: ComP, text: string): float32 =
  var lay = createLayout(fmt, toUtf16Z(text), 100000, 200)
  result = metrics(lay).widthIncludingTrailingWhitespace
  release(lay)

suite "gpu: DirectWrite":
  test "a layout has a positive size and its baseline lies inside the line":
    var fmt = createFormat("Segoe UI", false, 16, false)
    check fmt != nil
    var lay = createLayout(fmt, toUtf16Z("Hello world"), 100000, 200)
    check lay != nil
    let measured = metrics(lay)
    check measured.width > 20 and measured.height > 10
    check measured.lineCount == 1
    let baselineOffset = baseline(lay)
    check baselineOffset > 0 and baselineOffset < measured.height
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

  test "release is safe on a nil pointer":
    var comPtr: ComP = nil
    release(comPtr)
    check comPtr == nil

proc testWindow(w, h: int32): HWND =
  # WS_EX_NOREDIRECTIONBITMAP (0x00200000) like the ticker; never shown
  CreateWindowExW(DWORD(0x00200000), "STATIC", "gpu-test", DWORD(WS_POPUP),
                  0, 0, w, h, 0, 0, GetModuleHandleW(nil), nil)

let palette = [brNew: color(255, 100, 100), brOld: color(130, 130, 130),
               brNormal: color(240, 240, 240), brAccent: color(64, 156, 255),
               brHamBg: color(30, 30, 30), brHamIcon: color(220, 220, 220),
               brLoad: color(200, 200, 200), brHighlight: color(255, 220, 80),
               brGlow: color(255, 160, 40)]

suite "gpu: device, swapchain and composition":
  setup:
    let hwnd = testWindow(240, 60)
  teardown:
    discard DestroyWindow(hwnd)

  test "initGpu builds every object and releaseGpu tears them down":
    var gpu: Gpu
    check hwnd != 0
    check initGpu(gpu, hwnd, 240, 60, palette)
    check gpu.deviceContext != nil and gpu.width == 240 and gpu.height == 60
    for brush in Brush: check gpu.brushes[brush] != nil
    releaseGpu(gpu)
    check gpu.deviceContext == nil and gpu.width == 0
    for brush in Brush: check gpu.brushes[brush] == nil

  test "a frame with every drawing call presents":
    var gpu: Gpu
    check initGpu(gpu, hwnd, 240, 60, palette)
    var fmt = createFormat("Segoe UI", false, 16, false)
    var lay = createLayout(fmt, toUtf16Z("Headline text"), 100000, 60)
    gpu.beginFrame()
    clear(gpu.deviceContext, color(20, 20, 20, 0.5))
    pushClip(gpu.deviceContext, 12, 0, 228, 60)
    drawLayout(gpu.deviceContext, 12.5, 0, lay, gpu.brushes[brNormal])
    fillEllipse(gpu.deviceContext, 100, 30, 4, 4, gpu.brushes[brOld])
    popClip(gpu.deviceContext)
    fillRect(gpu.deviceContext, 0, 0, 60, 60, gpu.brushes[brHamBg])
    check gpu.endDrawFrame() >= 0
    check gpu.presentFrame() >= 0          # S_OK, or DXGI_STATUS_OCCLUDED for the hidden window
    release(lay); release(fmt)
    releaseGpu(gpu)

  test "resizeGpu changes the swapchain and drawing still works":
    var gpu: Gpu
    check initGpu(gpu, hwnd, 240, 60, palette)
    check resizeGpu(gpu, 240, 60)                 # same size: nothing to do
    check resizeGpu(gpu, 400, 80)
    check gpu.width == 400 and gpu.height == 80
    gpu.beginFrame()
    clear(gpu.deviceContext, color(0, 0, 0))
    check gpu.endDrawFrame() >= 0
    check gpu.presentFrame() >= 0
    check resizeGpu(gpu, 0, 0)                    # clamped to 1x1, never invalid
    check gpu.width == 1 and gpu.height == 1
    releaseGpu(gpu)

  test "headlines drawn offscreen composite with the edge blur, also after a resize":
    var gpu: Gpu
    check initGpu(gpu, hwnd, 240, 60, palette)
    var fmt = createFormat("Segoe UI", false, 16, false)
    var lay = createLayout(fmt, toUtf16Z("Headline text"), 100000, 60)
    for size in [(240'i32, 60'i32), (400'i32, 80'i32), (20'i32, 60'i32)]:
      check resizeGpu(gpu, size[0], size[1])
      for frame in 0 .. 1:   # second frame reuses the cached masks
        gpu.beginFrame()
        clear(gpu.deviceContext, color(20, 20, 20, 0.5))
        gpu.beginText()
        drawLayout(gpu.deviceContext, 5, 0, lay, gpu.brushes[brNormal])
        gpu.endText()
        gpu.drawEdgeBlur(12, size[0].float32 - 12, 80)   # 20 px wide: right < left, must be a no-op
        check gpu.endDrawFrame() >= 0
        check gpu.presentFrame() >= 0
    release(lay); release(fmt)
    releaseGpu(gpu)

  test "setBrushColors replaces the brushes":
    var gpu: Gpu
    check initGpu(gpu, hwnd, 240, 60, palette)
    var other = palette
    other[brNormal] = color(0, 0, 0)
    check setBrushColors(gpu, other)
    check gpu.brushes[brNormal] != nil
    releaseGpu(gpu)

  test "the GPU can be rebuilt after a release (device-lost recovery path)":
    var gpu: Gpu
    check initGpu(gpu, hwnd, 240, 60, palette)
    releaseGpu(gpu)
    check initGpu(gpu, hwnd, 240, 60, palette)
    gpu.beginFrame()
    clear(gpu.deviceContext, color(1, 2, 3))
    check gpu.endDrawFrame() >= 0
    releaseGpu(gpu)

  test "waitFrame returns within the timeout":
    var gpu: Gpu
    check initGpu(gpu, hwnd, 240, 60, palette)
    gpu.waitFrame(50)
    releaseGpu(gpu)
