## Secrets at rest: DPAPI (CryptProtectData) bound to the current Windows user, stored as hex. An empty string means
## "nothing" or "could not be (de)crypted" - callers never fall back to plaintext.
import std/strutils
import winim/lean
import winim/inc/wincrypt

proc protect*(s: string): string =
  if s.len == 0: return ""
  var inp = DATA_BLOB(cbData: DWORD(s.len), pbData: cast[ptr BYTE](unsafeAddr s[0]))
  var outp: DATA_BLOB
  if CryptProtectData(addr inp, nil, nil, nil, nil, 0, addr outp) == 0: return ""
  let p = cast[ptr UncheckedArray[byte]](outp.pbData)
  for i in 0 ..< int(outp.cbData): result.add toHex(int(p[i]), 2)
  discard LocalFree(cast[HANDLE](outp.pbData))

proc unprotect*(hex: string): string =
  if hex.len == 0 or hex.len mod 2 != 0: return ""
  var raw = newString(hex.len div 2)
  try:
    for i in 0 ..< raw.len: raw[i] = char(parseHexInt(hex[2 * i .. 2 * i + 1]))
  except ValueError: return ""
  var inp = DATA_BLOB(cbData: DWORD(raw.len), pbData: cast[ptr BYTE](addr raw[0]))
  var outp: DATA_BLOB
  if CryptUnprotectData(addr inp, nil, nil, nil, nil, 0, addr outp) == 0: return ""
  result = newString(int(outp.cbData))
  if result.len > 0: copyMem(addr result[0], outp.pbData, result.len)
  discard LocalFree(cast[HANDLE](outp.pbData))
