import winim/lean

proc toW*(text: string): seq[uint16] =
  ## UTF-8 -> UTF-16 (no terminator)
  if text.len == 0: return @[]
  let n = MultiByteToWideChar(CP_UTF8, 0, text.cstring, text.len.int32, nil, 0)
  result = newSeq[uint16](n)
  discard MultiByteToWideChar(CP_UTF8, 0, text.cstring, text.len.int32,
                              cast[LPWSTR](addr result[0]), n)

proc toWz*(text: string): seq[uint16] =
  ## UTF-16 with NUL terminator
  result = toW(text)
  result.add 0'u16

template wp*(z: seq[uint16]): LPCWSTR = cast[LPCWSTR](unsafeAddr z[0])
