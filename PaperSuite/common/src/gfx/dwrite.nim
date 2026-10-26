## DirectWrite-Bindings (Textformat und -layout).
##
## vtable-Indizes IDWriteFactory: CreateTextFormat = 15, CreateTextLayout = 18.
import std/widestrs
import com

type
  DWrite* = object
    factory*: Com

const
  IidDWriteFactory = guid(0xb859ee5a'u32, 0xd838, 0x4b5b,
    [0xa2'u8, 0xe8, 0x1a, 0xdc, 0x7d, 0x93, 0xdb, 0x48])
  WeightNormal* = 400'u32
  WeightSemiBold* = 600'u32

proc dwriteCreateFactory(kind: uint32, iid: ptr ComGuid, factory: ptr Com): int32
  {.stdcall, dynlib: "dwrite.dll", importc: "DWriteCreateFactory".}

type
  CreateTextFormatProc = proc(self: Com, family: ptr uint16, collection: pointer,
    weight, style, stretch: uint32, size: float32, locale: ptr uint16,
    format: ptr Com): int32 {.stdcall.}
  CreateTextLayoutProc = proc(self: Com, text: ptr uint16, length: uint32,
    format: Com, maxWidth, maxHeight: float32, layout: ptr Com): int32 {.stdcall.}

proc wlen*(w: WideCString): int =
  ## Laenge in UTF-16-Code-Units ohne Terminator.
  while cast[ptr UncheckedArray[uint16]](w)[result] != 0: inc result

proc wptr*(w: WideCString): ptr uint16 {.inline.} = cast[ptr uint16](w)

proc newDWrite*(): DWrite =
  ## Erzeugt die gemeinsame (geteilte) DirectWrite-Factory.
  var iid = IidDWriteFactory
  check(dwriteCreateFactory(0, addr iid, addr result.factory), "DWriteCreateFactory")

proc destroy*(dwrite: var DWrite) =
  comRelease(dwrite.factory)

proc textFormat*(dwrite: DWrite, family: string, size: float32,
    weight = WeightNormal): Com =
  ## Erzeugt ein Textformat (Aufrufer gibt frei).
  let fam = newWideCString(family)
  let loc = newWideCString("de-DE")
  check(cast[CreateTextFormatProc](dwrite.factory.vtbl[15])(dwrite.factory, wptr(fam), nil,
    weight, 0, 5, size, wptr(loc), addr result), "CreateTextFormat")

proc textLayout*(dwrite: DWrite, text: string, format: Com,
    maxWidth, maxHeight: float32): Com =
  ## Erzeugt ein Textlayout, das ueber mehrere Frames gecacht werden kann.
  let w = newWideCString(text)
  check(cast[CreateTextLayoutProc](dwrite.factory.vtbl[18])(dwrite.factory, wptr(w),
    wlen(w).uint32, format, maxWidth, maxHeight, addr result), "CreateTextLayout")

type
  TextMetrics = object
    left, top, width, widthIncludingTrailingWhitespace, height: float32
    layoutWidth, layoutHeight: float32
    maxBidiReorderingDepth, lineCount: uint32

  GetMetricsProc = proc(self: Com, metrics: ptr TextMetrics): int32 {.stdcall.}

proc measure*(layout: Com): tuple[w, h: float32] =
  ## Breite (inkl. Leerraum am Ende) und Hoehe eines Textlayouts
  ## (IDWriteTextLayout::GetMetrics = vtable 60).
  var metrics: TextMetrics
  check(cast[GetMetricsProc](layout.vtbl[60])(layout, addr metrics), "GetMetrics")
  (metrics.widthIncludingTrailingWhitespace, metrics.height)
