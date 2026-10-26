## "Start automatically with Windows": a per-user Run-key entry. The registry
## is the source of truth; Config.autostart only mirrors it for export/import.

import winim/lean

const
  RunKey    = r"Software\Microsoft\Windows\CurrentVersion\Run"
  ValueName = "Midashigawa"

proc exePath(): string =
  var buf: array[520, WCHAR]
  discard GetModuleFileNameW(0, cast[LPWSTR](addr buf[0]), 520)
  $cast[WideCString](addr buf[0])

proc isAutostart*(valueName = ValueName): bool =
  var size: DWORD = 0
  RegGetValueW(HKEY_CURRENT_USER, RunKey, valueName, RRF_RT_REG_SZ, nil, nil, addr size) == 0

proc setAutostart*(enabled: bool, valueName = ValueName) =
  var key: HKEY
  if RegOpenKeyExW(HKEY_CURRENT_USER, RunKey, 0, KEY_SET_VALUE, addr key) != 0: return
  if enabled:
    let cmd = newWideCString("\"" & exePath() & "\"")
    discard RegSetValueExW(key, valueName, 0, REG_SZ, cast[ptr BYTE](unsafeAddr cmd[0]),
                           DWORD((cmd.len + 1) * 2))
  else:
    discard RegDeleteValueW(key, valueName)
  discard RegCloseKey(key)
