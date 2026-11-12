## Stand-in for ../../../Windows/win32/com.nim on Wayland: the drawing handles (fonts, text layouts, paths, offscreen
## images) are C++ objects of mycelqt.h behind a plain pointer; `comRelease` deletes them.
from std/hashes import hash
import std/os

const glue* = currentSourcePath().parentDir / "mycelqt.h"
{.emit: "/* " & glue.extractFilename & " " & $hash(staticRead(glue)) & " */".}   # a changed header changes this file: Nim recompiles it

type
  Com* = pointer
  GfxError* = object of CatchableError
    ## Fehler beim Aufbau oder Betrieb der Grafik-Pipeline.
    hr*: int32

const
  DeviceRemoved* = 0x887A0005'i32
  DeviceReset* = 0x887A0007'i32
  RecreateTarget* = 0x8899000C'i32

proc mqRelease(handle: pointer) {.importcpp: "mq::release(@)", header: glue.}

proc check*(hresult: int32, what: string) =
  ## Wirft `GfxError`, falls `hresult` ein Fehler ist (QPainter meldet keine: nur der Vollstaendigkeit halber).
  if hresult < 0:
    var exception = newException(GfxError, what & " fehlgeschlagen (" & $hresult & ")")
    exception.hr = hresult
    raise exception

template comRelease*(comObject: var Com) =
  ## Gibt das Objekt frei und setzt den Zeiger auf nil.
  if not comObject.isNil:
    mqRelease(comObject)
    comObject = nil
