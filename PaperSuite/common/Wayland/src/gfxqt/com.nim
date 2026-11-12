## Stand-in for ../../../src/gfx/com.nim on Wayland: text formats and layouts are C++ objects of papqt.h behind a
## plain pointer; `comRelease` deletes them.
from std/hashes import hash
import std/os

const glue* = currentSourcePath().parentDir.parentDir / "papqt.h"
{.emit: "/* " & glue.extractFilename & " " & $hash(staticRead(glue)) & " */".}   # a changed header changes this file: Nim recompiles it

type
  Com* = pointer
  GfxError* = object of CatchableError
    hr*: int32

const
  DeviceRemoved* = 0x887A0005'i32
  DeviceReset* = 0x887A0007'i32
  RecreateTarget* = 0x8899000C'i32

proc pqRelease(handle: pointer) {.importcpp: "pq::release(@)", header: glue.}

proc check*(hresult: int32, what: string) =
  if hresult < 0:
    var exception = newException(GfxError, what & " failed (" & $hresult & ")")
    exception.hr = hresult
    raise exception

template comRelease*(comObject: var Com) =
  if not comObject.isNil:
    pqRelease(comObject)
    comObject = nil
