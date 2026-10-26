## Minimaler D3D11/DXGI-Teil: Device und Flip-Swapchain fuer Direct2D.
##
## vtable-Indizes (nach IUnknown 0..2):
##   IDXGIDevice::GetAdapter = 7, IDXGIObject::GetParent = 6,
##   IDXGIFactory2::CreateSwapChainForHwnd = 15, CreateSwapChainForComposition = 24,
##   IDCompositionDevice::Commit = 3, CreateTargetForHwnd = 6, CreateVisual = 7,
##   IDCompositionTarget::SetRoot = 3, IDCompositionVisual::SetContent = 15,
##   IDXGISwapChain::Present = 8, GetBuffer = 9, ResizeBuffers = 13.
import com

type
  SwapChainDesc1 = object
    width, height: uint32
    format: uint32
    stereo: int32
    sampleCount, sampleQuality: uint32
    bufferUsage, bufferCount: uint32
    scaling, swapEffect, alphaMode, flags: uint32

  D3d* = object
    ## D3D11-Device samt DXGI-Swapchain.
    device*: Com       ## ID3D11Device
    dxgiDevice*: Com   ## IDXGIDevice (fuer D2D)
    swapChain*: Com    ## IDXGISwapChain1
    context: Com       ## ID3D11DeviceContext (fuer ClearState/Flush beim Abbau)
    dcomp, dcompTarget, dcompVisual: Com  ## DirectComposition: Swapchain mit Pixel-Alpha (Glas)

const
  FormatB8G8R8A8 = 87'u32
  UsageRenderTargetOutput = 0x20'u32
  SwapEffectFlipSequential = 3'u32
  AlphaPremultiplied = 1'u32
  DriverHardware = 1'i32
  DriverWarp = 5'i32
  CreateBgraSupport = 0x20'u32
  SdkVersion = 7'u32
  IidDxgiDevice = guid(0x54ec77fa'u32, 0x1377, 0x44e6,
    [0x8c'u8, 0x32, 0x88, 0xfd, 0x5f, 0x44, 0xc8, 0x4c])
  IidDxgiFactory2 = guid(0x50c83a1c'u32, 0xe072, 0x4c48,
    [0x87'u8, 0xb0, 0x36, 0x30, 0xfa, 0x36, 0xa6, 0xd0])
  IidDxgiSurface* = guid(0xcafcb56c'u32, 0x6ac3, 0x4889,
    [0xbf'u8, 0x47, 0x9e, 0x23, 0xbb, 0xd2, 0x60, 0xec])

  IidDcompDevice = guid(0xC37EA93A'u32, 0xE7AA, 0x450D,
    [0xB1'u8, 0x6F, 0x97, 0x46, 0xCB, 0x04, 0x07, 0xF3])

proc dcompCreateDevice(dxgiDevice: Com, iid: ptr ComGuid, device: ptr Com): int32
  {.stdcall, dynlib: "dcomp.dll", importc: "DCompositionCreateDevice".}

proc d3d11CreateDevice(adapter: Com, driverType: int32, software: pointer,
    flags: uint32, featureLevels: pointer, count: uint32, sdkVersion: uint32,
    device: ptr Com, featureLevel: pointer, context: ptr Com): int32
    {.stdcall, dynlib: "d3d11.dll", importc: "D3D11CreateDevice".}

type
  GetAdapterProc = proc(self: Com, adapter: ptr Com): int32 {.stdcall.}
  GetParentProc = proc(self: Com, riid: ptr ComGuid, parent: ptr Com): int32 {.stdcall.}
  CreateSwapChainProc = proc(self: Com, device: Com, hwnd: pointer,
    desc: ptr SwapChainDesc1, fullscreen: pointer, output: pointer,
    swapChain: ptr Com): int32 {.stdcall.}
  CreateCompSwapChainProc = proc(self: Com, device: Com, desc: ptr SwapChainDesc1,
    output: pointer, swapChain: ptr Com): int32 {.stdcall.}
  CreateTargetProc = proc(self: Com, hwnd: pointer, topmost: int32, target: ptr Com): int32 {.stdcall.}
  CreateVisualProc = proc(self: Com, visual: ptr Com): int32 {.stdcall.}
  SetRootProc = proc(self: Com, visual: Com): int32 {.stdcall.}
  SetContentProc = proc(self: Com, content: Com): int32 {.stdcall.}
  CommitProc = proc(self: Com): int32 {.stdcall.}
  PresentProc = proc(self: Com, syncInterval, flags: uint32): int32 {.stdcall.}
  GetBufferProc = proc(self: Com, index: uint32, riid: ptr ComGuid,
    surface: ptr Com): int32 {.stdcall.}
  ResizeBuffersProc = proc(self: Com, count, width, height, format,
    flags: uint32): int32 {.stdcall.}

proc createD3d*(hwnd: pointer, width, height: int): D3d =
  ## Erzeugt Device (Hardware, sonst WARP) und Swapchain fuer `hwnd`.
  var status = d3d11CreateDevice(nil, DriverHardware, nil, CreateBgraSupport, nil, 0,
    SdkVersion, addr result.device, nil, addr result.context)
  if status < 0:
    status = d3d11CreateDevice(nil, DriverWarp, nil, CreateBgraSupport, nil, 0,
      SdkVersion, addr result.device, nil, addr result.context)
  check(status, "D3D11CreateDevice")

  result.dxgiDevice = queryInterface(result.device, IidDxgiDevice)
  if result.dxgiDevice.isNil:
    raise newException(GfxError, "IDXGIDevice nicht verfuegbar")

  var adapter, factory: Com
  check(cast[GetAdapterProc](result.dxgiDevice.vtbl[7])(result.dxgiDevice,
    addr adapter), "IDXGIDevice::GetAdapter")
  var iidFactory = IidDxgiFactory2
  status = cast[GetParentProc](adapter.vtbl[6])(adapter, addr iidFactory, addr factory)
  comRelease(adapter)
  check(status, "IDXGIAdapter::GetParent")

  var desc = SwapChainDesc1(
    width: max(width, 1).uint32, height: max(height, 1).uint32,
    format: FormatB8G8R8A8, sampleCount: 1,
    bufferUsage: UsageRenderTargetOutput, bufferCount: 2,
    swapEffect: SwapEffectFlipSequential)
  # Swapchain fuer DirectComposition: nur sie traegt Pixel-Alpha (Glas). Faellt
  # DirectComposition aus, bleibt der deckende HWND-Swapchain.
  desc.alphaMode = AlphaPremultiplied
  status = cast[CreateCompSwapChainProc](factory.vtbl[24])(factory, result.device,
    addr desc, nil, addr result.swapChain)
  if status >= 0:
    var iid = IidDcompDevice
    if dcompCreateDevice(result.dxgiDevice, addr iid, addr result.dcomp) >= 0 and
        cast[CreateTargetProc](result.dcomp.vtbl[6])(result.dcomp, hwnd, 1,
          addr result.dcompTarget) >= 0 and
        cast[CreateVisualProc](result.dcomp.vtbl[7])(result.dcomp,
          addr result.dcompVisual) >= 0 and
        cast[SetContentProc](result.dcompVisual.vtbl[15])(result.dcompVisual,
          result.swapChain) >= 0 and
        cast[SetRootProc](result.dcompTarget.vtbl[3])(result.dcompTarget,
          result.dcompVisual) >= 0 and
        cast[CommitProc](result.dcomp.vtbl[3])(result.dcomp) >= 0:
      comRelease(factory)
      return
    comRelease(result.dcompVisual)
    comRelease(result.dcompTarget)
    comRelease(result.dcomp)
    comRelease(result.swapChain)
  desc.alphaMode = 0
  status = cast[CreateSwapChainProc](factory.vtbl[15])(factory, result.device, hwnd,
    addr desc, nil, nil, addr result.swapChain)
  comRelease(factory)
  check(status, "CreateSwapChainForHwnd")

proc destroy*(d3d: var D3d) =
  ## Gibt Swapchain und Device frei. Erst ClearState + Flush (ID3D11DeviceContext
  ## vtable 110/111), sonst lebt die alte Swapchain weiter und eine neue fuer dasselbe
  ## Fenster scheitert mit E_ACCESSDENIED.
  if not d3d.context.isNil:
    cast[proc(self: Com) {.stdcall.}](d3d.context.vtbl[110])(d3d.context)
    cast[proc(self: Com) {.stdcall.}](d3d.context.vtbl[111])(d3d.context)
  comRelease(d3d.dcompVisual)
  comRelease(d3d.dcompTarget)
  comRelease(d3d.dcomp)
  comRelease(d3d.swapChain)
  comRelease(d3d.context)
  comRelease(d3d.dxgiDevice)
  comRelease(d3d.device)

proc present*(d3d: D3d, syncInterval: uint32 = 1): int32 =
  ## Praesentiert den Backbuffer; liefert das HRESULT.
  cast[PresentProc](d3d.swapChain.vtbl[8])(d3d.swapChain, syncInterval, 0)

proc backBufferSurface*(d3d: D3d): Com =
  ## Liefert den Backbuffer als IDXGISurface (Aufrufer gibt frei).
  var iid = IidDxgiSurface
  check(cast[GetBufferProc](d3d.swapChain.vtbl[9])(d3d.swapChain, 0, addr iid,
    addr result), "IDXGISwapChain::GetBuffer")

proc resizeBuffers*(d3d: D3d, width, height: int): int32 =
  ## Aendert die Backbuffer-Groesse (alle Referenzen darauf muessen frei sein).
  cast[ResizeBuffersProc](d3d.swapChain.vtbl[13])(d3d.swapChain, 0,
    max(width, 1).uint32, max(height, 1).uint32, 0, 0)
