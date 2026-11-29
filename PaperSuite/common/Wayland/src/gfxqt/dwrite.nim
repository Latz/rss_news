## Stand-in for ../../../src/gfx/dwrite.nim on Wayland: a text format is a QFont plus the alignment DirectWrite keeps
## in the format (`setTextAlign`, called by the renderers' `align`), a text layout a QTextLayout.
from std/hashes import hash
import std/os
import com
{.emit: "/* " & glue.extractFilename & " " & $hash(staticRead(glue)) & " */".}   # a changed header changes this file: Nim recompiles it

type
  DWrite* = object

const
  WeightNormal* = 400'u32
  WeightSemiBold* = 600'u32

{.push header: glue.}
proc pqTextFormat(family: cstring, size: cdouble, weight: cint): pointer {.importcpp: "pq::textFormat(@)".}
proc pqSetTextAlign(format: pointer, horizontal, vertical: cint, wrap: bool) {.importcpp: "pq::setTextAlign(@)".}
proc pqTextLayout(text: cstring, len: cint, format: pointer, maxWidth: cdouble): pointer {.importcpp: "pq::textLayout(@)".}
proc pqLayoutWidth(layout: pointer): cdouble {.importcpp: "pq::layoutWidth(@)".}
proc pqLayoutHeight(layout: pointer): cdouble {.importcpp: "pq::layoutHeight(@)".}
{.pop.}

proc newDWrite*(): DWrite = DWrite()
proc destroy*(dwrite: var DWrite) =
  discard dwrite

proc textFormat*(dwrite: DWrite, family: string, size: float32, weight = WeightNormal): Com =
  ## `family` (Consolas / Segoe UI: an installed stand-in) at `size` DIPs; left / top / wrapping like DirectWrite.
  discard dwrite
  pqTextFormat(family.cstring, size, cint(weight))

proc setTextAlign*(format: Com, horizontal, vertical: uint32, wrap: bool) =
  ## DirectWrite's SetTextAlignment (0 leading, 1 trailing, 2 center), SetParagraphAlignment (0 top, 1 bottom,
  ## 2 center) and SetWordWrapping in one call.
  pqSetTextAlign(format, cint(horizontal), cint(vertical), wrap)

proc textLayout*(dwrite: DWrite, text: string, format: Com, maxWidth, maxHeight: float32): Com =
  discard dwrite; discard maxHeight
  pqTextLayout(text.cstring, cint(text.len), format, maxWidth)

proc measure*(layout: Com): tuple[w, h: float32] =
  (pqLayoutWidth(layout).float32, pqLayoutHeight(layout).float32)
