## Stand-in for ../../../Windows/win32/dwrite.nim on Wayland: text formats are QFonts, text layouts QTextLayouts
## (word-wrapped into the layout width, as IDWriteTextLayout), both C++ objects of mycelqt.h.
from std/hashes import hash
import std/os
import com
{.emit: "/* " & glue.extractFilename & " " & $hash(staticRead(glue)) & " */".}   # a changed header changes this file: Nim recompiles it

type
  DWrite* = object

const
  WeightNormal* = 400'u32
  WeightSemiBold* = 600'u32

proc mqTextFormat(family: cstring, size: cdouble, weight: cint): pointer {.importcpp: "mq::textFormat(@)", header: glue.}
proc mqTextLayout(text: cstring, len: cint, format: pointer, maxWidth: cdouble): pointer {.importcpp: "mq::textLayout(@)", header: glue.}
proc mqLayoutWidth(layout: pointer): cdouble {.importcpp: "mq::layoutWidth(@)", header: glue.}
proc mqLayoutHeight(layout: pointer): cdouble {.importcpp: "mq::layoutHeight(@)", header: glue.}

proc newDWrite*(): DWrite = DWrite()
proc destroy*(dwrite: var DWrite) =
  discard dwrite

proc textFormat*(dwrite: DWrite, family: string, size: float32, weight = WeightNormal): Com =
  ## Schrift `family` (oder die erste installierte Ersatzschrift) in `size` DIPs (Aufrufer gibt frei).
  discard dwrite
  mqTextFormat(family.cstring, size, cint(weight))

proc textLayout*(dwrite: DWrite, text: string, format: Com, maxWidth, maxHeight: float32): Com =
  ## Umbrochenes Textlayout, das ueber mehrere Frames gecacht werden kann (Aufrufer gibt frei).
  discard dwrite; discard maxHeight
  mqTextLayout(text.cstring, cint(text.len), format, max(maxWidth, 1))

proc measure*(layout: Com): tuple[w, h: float32] =
  ## Breite und Hoehe eines Textlayouts in DIPs.
  (mqLayoutWidth(layout).float32, mqLayoutHeight(layout).float32)
