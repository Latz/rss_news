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

Apps find it via `--path:"../../../common/Windows/gpu/src"`. Tests need a Windows desktop session.
