## Fills the hooks of the shared code (newsboard/platform) with the Win32 implementations. Call installPlatform() first.
import winim/lean
import winsys
import newsboard/platform

proc windowsLocale(): string {.nimcall, gcsafe.} =
  ## The Windows display language as a locale name ("de-DE", "en-US"); "" = unknown.
  var name: array[LOCALE_NAME_MAX_LENGTH, WCHAR]
  let langId = GetUserDefaultUILanguage().int
  if LCIDToLocaleName(LCID(langId), addr name[0], LOCALE_NAME_MAX_LENGTH, 0) > 0:
    return $cast[WideCString](addr name[0])

proc postToWindow(target: int, msg: uint32) {.nimcall, gcsafe.} =
  discard PostMessageW(HWND(target), UINT(WM_APP) + UINT(msg), 0, 0)   # msg = ord(UiEvent)

proc windowsDark(): bool {.nimcall, gcsafe.} = systemUsesDark()

proc installPlatform*() =
  localeHook = windowsLocale
  darkHook = windowsDark
  wakeHook = postToWindow
