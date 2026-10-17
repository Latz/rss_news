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

proc check*(hr: int32, what: string) =
  ## Wirft `GfxError`, falls `hr` ein Fehler-HRESULT ist.
  if hr < 0:
    var e = newException(GfxError, what & " fehlgeschlagen (HRESULT 0x" &
      toHex(cast[uint32](hr).int, 8) & ")")
    e.hr = hr
    raise e

template comRelease*(o: var Com) =
  ## Gibt `o` frei und setzt den Zeiger auf nil; Gegenstueck zu jedem `Create*`.
  if not o.isNil:
    discard cast[ReleaseProc](o.vtbl[2])(o)
    o = nil

proc queryInterface*(o: Com, iid: ComGuid): Com =
  ## Fragt ein anderes Interface ab; liefert nil bei Fehler.
  var iidCopy = iid
  var res: Com
  if cast[QueryProc](o.vtbl[0])(o, addr iidCopy, addr res) < 0:
    return nil
  res
