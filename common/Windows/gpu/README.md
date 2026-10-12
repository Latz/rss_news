# wingpu

Hand-written COM bindings for Direct3D 11 / Direct2D / DirectWrite / DirectComposition
(winim has none of these), shared by MidashiGawa (Windows) and Newsboard: device and
swapchain setup, solid-colour brushes, rectangles, ellipses, rounded rectangles, clips,
text formats/layouts and metrics, frame pacing.

The library knows no application colour roles. `initGpu` / `setBrushColors` take a list of
colours and `gpu.brushes` is a `seq[ComP]` in the same order. An app keeps its own enum and
makes `gpu.brushes[brNew]` work with one overload:

    type Brush = enum brNew, brOld, ...
    proc `[]`*(brushes: seq[ComP], role: Brush): ComP = brushes[ord role]

`slot`, `ComP`, `ComGuid` are exported so an app can add its own interfaces (Newsboard's WIC
image decoder does). Vtable slot numbers were checked against the mingw-w64 headers; every
`slot(...)` call is commented with the method it invokes.

Performance notes for apps:

- `createLayout` (text shaping) is by far the most expensive call here; the draw calls are
  nearly free. Cache layouts (and their `metrics`/`baseline`) per text+format+width and rebuild
  only when the text, width or font changes, not every frame.
- `resizeGpu` recreates the swapchain buffers: coalesce resizes during a window drag.
- `presentFrame` returns `Occluded` when the window is hidden; stop or slow rendering then.
- `setBrushColors` recolours in place when the count is unchanged (theme switch).
- Render-thread only; `waitFrame` before drawing paces to the display at one frame of latency.

Apps find it via `--path:"../../../common/Windows/gpu/src"`. Tests need a Windows desktop session.
