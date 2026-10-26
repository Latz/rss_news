## WIC image decode: bytes -> scaled premultiplied BGRA pixels (worker threads).
import std/[os]
import com

type ImageData* = object
  ok*: bool
  w*, h*: int
  px*: string

proc GetCurrentThreadId(): uint32 {.stdcall, dynlib: "kernel32.dll", importc.}
proc GetCurrentProcessId(): uint32 {.stdcall, dynlib: "kernel32.dll", importc.}

var tlsWic {.threadvar.}: ComPtr
var tlsCounter {.threadvar.}: int

proc workerComInit*() =
  discard CoInitializeEx(nil, 0)    # COINIT_MULTITHREADED

proc decodeImage*(body: string, maxW = 360): ImageData =
  if body.len < 32: return
  if tlsWic == nil: tlsWic = wicCreateFactory()
  if tlsWic == nil: return
  inc tlsCounter
  let path = getTempDir() / ("sn_" & $GetCurrentProcessId() & "_" & $GetCurrentThreadId() & "_" &
                             $tlsCounter & ".img")
  try:
    writeFile(path, body)
  except IOError, OSError:
    return
  var dec, frame, scaler, conv: ComPtr
  try:
    if wicDecoderFromFile(tlsWic, toW(path), dec) < 0 or dec == nil: return
    if wicFrame(dec, frame) < 0 or frame == nil: return
    var w, h: uint32
    if wicSize(frame, w, h) < 0 or w == 0 or h == 0 or w.int * h.int > 60_000_000: return
    var src = frame
    var newWidth = w
    var newHeight = h
    if w.int > maxW:
      newWidth = maxW.uint32
      newHeight = max(1, int(h.float * maxW.float / w.float)).uint32
      if wicScaler(tlsWic, scaler) >= 0 and scaler != nil and
         wicScalerInit(scaler, frame, newWidth, newHeight) >= 0:
        src = scaler
      else:
        newWidth = w
        newHeight = h
    if wicConverter(tlsWic, conv) < 0 or conv == nil: return
    if wicConverterInit(conv, src) < 0: return
    let stride = newWidth * 4
    var px = newString(int(stride * newHeight))
    if wicCopyPixels(conv, stride, stride * newHeight, addr px[0]) < 0: return
    result = ImageData(ok: true, w: newWidth.int, h: newHeight.int, px: move px)
  finally:
    comRelease(conv)
    comRelease(scaler)
    comRelease(frame)
    comRelease(dec)
    try: removeFile(path)
    except OSError: discard
