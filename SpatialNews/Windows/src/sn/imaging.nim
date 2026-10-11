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
    var nw = w
    var nh = h
    if w.int > maxW:
      nw = maxW.uint32
      nh = max(1, int(h.float * maxW.float / w.float)).uint32
      if wicScaler(tlsWic, scaler) >= 0 and scaler != nil and
         wicScalerInit(scaler, frame, nw, nh) >= 0:
        src = scaler
      else:
        nw = w
        nh = h
    if wicConverter(tlsWic, conv) < 0 or conv == nil: return
    if wicConverterInit(conv, src) < 0: return
    let stride = nw * 4
    var px = newString(int(stride * nh))
    if wicCopyPixels(conv, stride, stride * nh, addr px[0]) < 0: return
    result = ImageData(ok: true, w: nw.int, h: nh.int, px: move px)
  finally:
    comRelease(conv)
    comRelease(scaler)
    comRelease(frame)
    comRelease(dec)
    try: removeFile(path)
    except OSError: discard
