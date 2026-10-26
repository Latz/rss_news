## Minimale COM-Grundlagen: vtable-Zugriff, Release-Helfer, GUIDs.
##
## COM-Objekte werden als `Com` (Zeiger auf ein Objekt, dessen erstes Feld die
## vtable ist) behandelt. Methoden werden ueber ihren vtable-Index aufgerufen;
## die Indizes sind in den jeweiligen Binding-Modulen dokumentiert.
import std/strutils

type
  ComObj* = object
    vtbl*: ptr UncheckedArray[pointer]
  Com* = ptr ComObj

  ComGuid* = object
    d1*: uint32
    d2*, d3*: uint16
    d4*: array[8, uint8]

  GfxError* = object of CatchableError
    ## Fehler beim Aufbau oder Betrieb der Grafik-Pipeline.
    hr*: int32

const
  DeviceRemoved* = 0x887A0005'i32
  DeviceReset* = 0x887A0007'i32
  RecreateTarget* = 0x8899000C'i32

type
  QueryProc = proc(self: Com, riid: ptr ComGuid, ppv: ptr Com): int32 {.stdcall.}
  ReleaseProc = proc(self: Com): uint32 {.stdcall.}

func guid*(d1: uint32, d2, d3: uint16, d4: array[8, uint8]): ComGuid =
  ## Baut eine GUID aus ihren Bestandteilen.
  ComGuid(d1: d1, d2: d2, d3: d3, d4: d4)

proc check*(hresult: int32, what: string) =
  ## Wirft `GfxError`, falls `hr` ein Fehler-HRESULT ist.
  if hresult < 0:
    var exception = newException(GfxError, what & " fehlgeschlagen (HRESULT 0x" &
      toHex(cast[uint32](hresult).int, 8) & ")")
    exception.hr = hresult
    raise exception

template comRelease*(comObject: var Com) =
  ## Gibt `o` frei und setzt den Zeiger auf nil; Gegenstueck zu jedem `Create*`.
  if not comObject.isNil:
    discard cast[ReleaseProc](comObject.vtbl[2])(comObject)
    comObject = nil

proc queryInterface*(comObject: Com, iid: ComGuid): Com =
  ## Fragt ein anderes Interface ab; liefert nil bei Fehler.
  var iidCopy = iid
  var res: Com
  if cast[QueryProc](comObject.vtbl[0])(comObject, addr iidCopy, addr res) < 0:
    return nil
  res
