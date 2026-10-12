## Minimaler D3D11/DXGI-Teil: Device und Flip-Swapchain fuer Direct2D.
##
## vtable-Indizes (nach IUnknown 0..2):
##   IDXGIDevice::GetAdapter = 7, IDXGIObject::GetParent = 6,
##   IDXGIFactory2::CreateSwapChainForHwnd = 15,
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

const
  FormatB8G8R8A8 = 87'u32
  UsageRenderTargetOutput = 0x20'u32
  SwapEffectFlipSequential = 3'u32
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
  PresentProc = proc(self: Com, syncInterval, flags: uint32): int32 {.stdcall.}
  GetBufferProc = proc(self: Com, index: uint32, riid: ptr ComGuid,
    surface: ptr Com): int32 {.stdcall.}
  ResizeBuffersProc = proc(self: Com, count, width, height, format,
    flags: uint32): int32 {.stdcall.}

proc createD3d*(hwnd: pointer, width, height: int): D3d =
  ## Erzeugt Device (Hardware, sonst WARP) und Swapchain fuer `hwnd`.
  var hr = d3d11CreateDevice(nil, DriverHardware, nil, CreateBgraSupport, nil, 0,
    SdkVersion, addr result.device, nil, addr result.context)
  if hr < 0:
    hr = d3d11CreateDevice(nil, DriverWarp, nil, CreateBgraSupport, nil, 0,
      SdkVersion, addr result.device, nil, addr result.context)
  check(hr, "D3D11CreateDevice")

  result.dxgiDevice = queryInterface(result.device, IidDxgiDevice)
  if result.dxgiDevice.isNil:
    raise newException(GfxError, "IDXGIDevice nicht verfuegbar")

  var adapter, factory: Com
  check(cast[GetAdapterProc](result.dxgiDevice.vtbl[7])(result.dxgiDevice,
    addr adapter), "IDXGIDevice::GetAdapter")
  var iidFactory = IidDxgiFactory2
  hr = cast[GetParentProc](adapter.vtbl[6])(adapter, addr iidFactory, addr factory)
  comRelease(adapter)
  check(hr, "IDXGIAdapter::GetParent")

  var desc = SwapChainDesc1(
    width: max(width, 1).uint32, height: max(height, 1).uint32,
    format: FormatB8G8R8A8, sampleCount: 1,
    bufferUsage: UsageRenderTargetOutput, bufferCount: 2,
    swapEffect: SwapEffectFlipSequential)
  hr = cast[CreateSwapChainProc](factory.vtbl[15])(factory, result.device, hwnd,
    addr desc, nil, nil, addr result.swapChain)
  comRelease(factory)
  check(hr, "CreateSwapChainForHwnd")

proc destroy*(d: var D3d) =
  ## Gibt Swapchain und Device frei. Erst ClearState + Flush (ID3D11DeviceContext
  ## vtable 110/111), sonst lebt die alte Swapchain weiter und eine neue fuer dasselbe
  ## Fenster scheitert mit E_ACCESSDENIED.
  if not d.context.isNil:
    cast[proc(self: Com) {.stdcall.}](d.context.vtbl[110])(d.context)
    cast[proc(self: Com) {.stdcall.}](d.context.vtbl[111])(d.context)
  comRelease(d.swapChain)
  comRelease(d.context)
  comRelease(d.dxgiDevice)
  comRelease(d.device)

proc present*(d: D3d, syncInterval: uint32 = 1): int32 =
  ## Praesentiert den Backbuffer; liefert das HRESULT.
  cast[PresentProc](d.swapChain.vtbl[8])(d.swapChain, syncInterval, 0)

proc backBufferSurface*(d: D3d): Com =
  ## Liefert den Backbuffer als IDXGISurface (Aufrufer gibt frei).
  var iid = IidDxgiSurface
  check(cast[GetBufferProc](d.swapChain.vtbl[9])(d.swapChain, 0, addr iid,
    addr result), "IDXGISwapChain::GetBuffer")

proc resizeBuffers*(d: D3d, width, height: int): int32 =
  ## Aendert die Backbuffer-Groesse (alle Referenzen darauf muessen frei sein).
  cast[ResizeBuffersProc](d.swapChain.vtbl[13])(d.swapChain, 0,
    max(width, 1).uint32, max(height, 1).uint32, 0, 0)
