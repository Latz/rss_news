## The parts of commdlg.h, commctrl.h, shellapi.h, dwmapi.h and objbase.h the programs use, under the names winim has for them.
## Use it instead of winim/shell and winim/inc/[shellapi, commdlg, commctrl, dwmapi, uxtheme, objbase]: those load winim's objbase, and with that
## anywhere in a program the compiler takes about twice as long, for unittest2's `check` over 20 times.
## tests/test_winshell.nim compares every declaration with winim's.
import winim/lean

const
  OFN_OVERWRITEPROMPT* = 0x2
  OFN_PATHMUSTEXIST* = 0x800
  OFN_FILEMUSTEXIST* = 0x1000
  CC_RGBINIT* = 0x1
  CC_FULLOPEN* = 0x2
  CC_ENABLEHOOK* = 0x10
  CF_SCREENFONTS* = 0x1
  CF_ENABLEHOOK* = 0x8
  CF_INITTOLOGFONTSTRUCT* = 0x40
  CF_NOVERTFONTS* = 0x1000000
  LVM_FIRST* = 0x1000
  HDM_FIRST* = 0x1200
  NM_FIRST* = 0-0
  NM_DBLCLK* = NM_FIRST-3
  NM_CUSTOMDRAW* = NM_FIRST-12
  LVN_FIRST* = 0-100
  CDRF_DODEFAULT* = 0x0
  CDRF_NEWFONT* = 0x2
  CDRF_SKIPDEFAULT* = 0x4
  CDRF_NOTIFYITEMDRAW* = 0x20
  CDDS_PREPAINT* = 0x1
  CDDS_ITEM* = 0x10000
  CDDS_ITEMPREPAINT* = CDDS_ITEM or CDDS_PREPAINT
  HDI_TEXT* = 0x2
  HDM_GETITEMW* = HDM_FIRST+11
  LVS_REPORT* = 0x1
  LVS_SINGLESEL* = 0x4
  LVS_SHOWSELALWAYS* = 0x8
  LVS_NOCOLUMNHEADER* = 0x4000
  LVM_GETITEMCOUNT* = LVM_FIRST+4
  LVIF_TEXT* = 0x1
  LVIS_FOCUSED* = 0x1
  LVIS_SELECTED* = 0x2
  LVIS_STATEIMAGEMASK* = 0xF000
  LVM_INSERTITEMW* = LVM_FIRST+77
  LVM_DELETEALLITEMS* = LVM_FIRST+9
  LVNI_SELECTED* = 0x2
  LVM_GETNEXTITEM* = LVM_FIRST+12
  LVIR_BOUNDS* = 0
  LVM_ENSUREVISIBLE* = LVM_FIRST+19
  LVCF_WIDTH* = 0x2
  LVCF_TEXT* = 0x4
  LVM_INSERTCOLUMNW* = LVM_FIRST+97
  LVM_SETITEMSTATE* = LVM_FIRST+43
  LVM_GETITEMSTATE* = LVM_FIRST+44
  LVM_SETITEMTEXTW* = LVM_FIRST+116
  LVM_SETEXTENDEDLISTVIEWSTYLE* = LVM_FIRST+54
  LVS_EX_CHECKBOXES* = 0x4
  LVS_EX_FULLROWSELECT* = 0x20
  LVS_EX_DOUBLEBUFFER* = 0x10000
  LVM_GETBKCOLOR* = LVM_FIRST+0
  LVM_GETITEMRECT* = LVM_FIRST+14
  LVM_HITTEST* = LVM_FIRST+18
  LVM_GETTEXTCOLOR* = LVM_FIRST+35
  LVM_GETITEMTEXTW* = LVM_FIRST+115
  LVN_ITEMCHANGED* = LVN_FIRST-1
  LVM_DELETEITEM* = LVM_FIRST+8
  LVM_SETITEMW* = LVM_FIRST+76
  LVM_SETCOLUMNW* = LVM_FIRST+96
  LVIF_STATE* = 0x8
  LVN_COLUMNCLICK* = LVN_FIRST-8
  NM_RCLICK* = NM_FIRST-5
  ICC_LISTVIEW_CLASSES* = 0x1
  ICC_TAB_CLASSES* = 0x8
  TCM_FIRST* = 0x1300
  TCM_INSERTITEMW* = TCM_FIRST+62
  TCM_DELETEALLITEMS* = TCM_FIRST+9
  TCM_GETCURSEL* = TCM_FIRST+11
  TCM_SETCURSEL* = TCM_FIRST+12
  TCN_FIRST* = 0-550
  TCN_SELCHANGE* = TCN_FIRST-1
  TCIF_TEXT* = 0x1
  NIM_ADD* = 0x00000000
  NIM_DELETE* = 0x00000002
  NIF_MESSAGE* = 0x00000001
  NIF_ICON* = 0x00000002
  NIF_TIP* = 0x00000004
  NIM_MODIFY* = 0x00000001
  NIF_INFO* = 0x00000010
  NIIF_INFO* = 0x00000001
  NIIF_USER* = 0x00000004
  NIIF_LARGE_ICON* = 0x00000020
  SE_ERR_ACCESSDENIED* = 5
  CLSCTX_INPROC_SERVER* = 0x1
  COINIT_APARTMENTTHREADED* = 0x2
  COINIT_MULTITHREADED* = 0x0

type
  LPOFNHOOKPROC* = proc (P1: HWND, P2: UINT, P3: WPARAM, P4: LPARAM): UINT_PTR {.stdcall.}
  OPENFILENAMEW* {.pure.} = object
    lStructSize*: DWORD
    hwndOwner*: HWND
    hInstance*: HINSTANCE
    lpstrFilter*: LPCWSTR
    lpstrCustomFilter*: LPWSTR
    nMaxCustFilter*: DWORD
    nFilterIndex*: DWORD
    lpstrFile*: LPWSTR
    nMaxFile*: DWORD
    lpstrFileTitle*: LPWSTR
    nMaxFileTitle*: DWORD
    lpstrInitialDir*: LPCWSTR
    lpstrTitle*: LPCWSTR
    Flags*: DWORD
    nFileOffset*: WORD
    nFileExtension*: WORD
    lpstrDefExt*: LPCWSTR
    lCustData*: LPARAM
    lpfnHook*: LPOFNHOOKPROC
    lpTemplateName*: LPCWSTR
    pvReserved*: pointer
    dwReserved*: DWORD
    FlagsEx*: DWORD
  LPCCHOOKPROC* = proc (P1: HWND, P2: UINT, P3: WPARAM, P4: LPARAM): UINT_PTR {.stdcall.}
  TCHOOSECOLORW* {.pure.} = object
    lStructSize*: DWORD
    hwndOwner*: HWND
    hInstance*: HWND
    rgbResult*: COLORREF
    lpCustColors*: ptr COLORREF
    Flags*: DWORD
    lCustData*: LPARAM
    lpfnHook*: LPCCHOOKPROC
    lpTemplateName*: LPCWSTR
  LPCFHOOKPROC* = proc (P1: HWND, P2: UINT, P3: WPARAM, P4: LPARAM): UINT_PTR {.stdcall.}
  TCHOOSEFONTW* {.pure.} = object
    lStructSize*: DWORD
    hwndOwner*: HWND
    hDC*: HDC
    lpLogFont*: LPLOGFONTW
    iPointSize*: INT
    Flags*: DWORD
    rgbColors*: COLORREF
    lCustData*: LPARAM
    lpfnHook*: LPCFHOOKPROC
    lpTemplateName*: LPCWSTR
    hInstance*: HINSTANCE
    lpszStyle*: LPWSTR
    nFontType*: WORD
    MISSING_ALIGNMENT*: WORD
    nSizeMin*: INT
    nSizeMax*: INT
  NOTIFYICONDATAW_UNION1* {.pure, union.} = object
    uTimeout*: UINT
    uVersion*: UINT
  NOTIFYICONDATAW* {.pure.} = object
    cbSize*: DWORD
    hWnd*: HWND
    uID*: UINT
    uFlags*: UINT
    uCallbackMessage*: UINT
    hIcon*: HICON
    szTip*: array[128, WCHAR]
    dwState*: DWORD
    dwStateMask*: DWORD
    szInfo*: array[256, WCHAR]
    union1*: NOTIFYICONDATAW_UNION1
    szInfoTitle*: array[64, WCHAR]
    dwInfoFlags*: DWORD
    guidItem*: GUID
    hBalloonIcon*: HICON
  HDITEMW* {.pure.} = object
    mask*: UINT
    cxy*: int32
    pszText*: LPWSTR
    hbm*: HBITMAP
    cchTextMax*: int32
    fmt*: int32
    lParam*: LPARAM
    iImage*: int32
    iOrder*: int32
    `type`*: UINT
    pvFilter*: pointer
    state*: UINT
  LVITEMW* {.pure.} = object
    mask*: UINT
    iItem*: int32
    iSubItem*: int32
    state*: UINT
    stateMask*: UINT
    pszText*: LPWSTR
    cchTextMax*: int32
    iImage*: int32
    lParam*: LPARAM
    iIndent*: int32
    iGroupId*: int32
    cColumns*: UINT
    puColumns*: PUINT
    piColFmt*: ptr int32
    iGroup*: int32
  LVHITTESTINFO* {.pure.} = object
    pt*: POINT
    flags*: UINT
    iItem*: int32
    iSubItem*: int32
    iGroup*: int32
  LVCOLUMNW* {.pure.} = object
    mask*: UINT
    fmt*: int32
    cx*: int32
    pszText*: LPWSTR
    cchTextMax*: int32
    iSubItem*: int32
    iImage*: int32
    iOrder*: int32
    cxMin*: int32
    cxDefault*: int32
    cxIdeal*: int32
  TNMCUSTOMDRAW* {.pure.} = object
    hdr*: NMHDR
    dwDrawStage*: DWORD
    hdc*: HDC
    rc*: RECT
    dwItemSpec*: DWORD_PTR
    uItemState*: UINT
    lItemlParam*: LPARAM
  LPNMCUSTOMDRAW* = ptr TNMCUSTOMDRAW
  NMLVCUSTOMDRAW* {.pure.} = object
    nmcd*: TNMCUSTOMDRAW
    clrText*: COLORREF
    clrTextBk*: COLORREF
    iSubItem*: int32
    dwItemType*: DWORD
    clrFace*: COLORREF
    iIconEffect*: int32
    iIconPhase*: int32
    iPartId*: int32
    iStateId*: int32
    rcText*: RECT
    uAlign*: UINT
  LPNMLVCUSTOMDRAW* = ptr NMLVCUSTOMDRAW
  TINITCOMMONCONTROLSEX* {.pure.} = object
    dwSize*: DWORD
    dwICC*: DWORD
  NMLISTVIEW* {.pure.} = object
    hdr*: NMHDR
    iItem*: int32
    iSubItem*: int32
    uNewState*: UINT
    uOldState*: UINT
    uChanged*: UINT
    ptAction*: POINT
    lParam*: LPARAM
  TCITEMW* {.pure.} = object
    mask*: UINT
    dwState*: DWORD
    dwStateMask*: DWORD
    pszText*: LPWSTR
    cchTextMax*: int32
    iImage*: int32
    lParam*: LPARAM
  MARGINS* {.pure.} = object
    cxLeftWidth*: int32
    cxRightWidth*: int32
    cyTopHeight*: int32
    cyBottomHeight*: int32
  SUBCLASSPROC* = proc (hWnd: HWND, uMsg: UINT, wParam: WPARAM, lParam: LPARAM, uIdSubclass: UINT_PTR, dwRefData: DWORD_PTR): LRESULT {.stdcall.}

proc GetOpenFileNameW*(P1: ptr OPENFILENAMEW): WINBOOL {.discardable, stdcall, dynlib: "comdlg32", importc.}
proc GetSaveFileNameW*(P1: ptr OPENFILENAMEW): WINBOOL {.discardable, stdcall, dynlib: "comdlg32", importc.}
proc ChooseColorW*(P1: ptr TCHOOSECOLORW): WINBOOL {.discardable, stdcall, dynlib: "comdlg32", importc.}
proc ChooseFontW*(P1: ptr TCHOOSEFONTW): WINBOOL {.discardable, stdcall, dynlib: "comdlg32", importc.}
proc ShellExecuteW*(hwnd: HWND, lpOperation: LPCWSTR, lpFile: LPCWSTR, lpParameters: LPCWSTR, lpDirectory: LPCWSTR, nShowCmd: INT): HINSTANCE {.discardable, stdcall, dynlib: "shell32", importc.}
proc Shell_NotifyIconW*(dwMessage: DWORD, lpData: ptr NOTIFYICONDATAW): WINBOOL {.discardable, stdcall, dynlib: "shell32", importc.}
proc InitCommonControls*(): void {.stdcall, dynlib: "comctl32", importc.}
proc SetWindowSubclass*(hWnd: HWND, pfnSubclass: SUBCLASSPROC, uIdSubclass: UINT_PTR, dwRefData: DWORD_PTR): WINBOOL {.discardable, stdcall, dynlib: "comctl32", importc.}
proc DefSubclassProc*(hWnd: HWND, uMsg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.discardable, stdcall, dynlib: "comctl32", importc.}
proc InitCommonControlsEx*(P1: ptr TINITCOMMONCONTROLSEX): WINBOOL {.discardable, stdcall, dynlib: "comctl32", importc.}
proc IsUserAnAdmin*(): WINBOOL {.discardable, stdcall, dynlib: "shell32", importc.}
proc DwmExtendFrameIntoClientArea*(hWnd: HWND, pMarInset: ptr MARGINS): HRESULT {.discardable, stdcall, dynlib: "dwmapi", importc.}
proc DwmSetWindowAttribute*(hwnd: HWND, dwAttribute: DWORD, pvAttribute: LPCVOID, cbAttribute: DWORD): HRESULT {.discardable, stdcall, dynlib: "dwmapi", importc.}
proc CoInitializeEx*(pvReserved: LPVOID, dwCoInit: DWORD): HRESULT {.discardable, stdcall, dynlib: "ole32", importc.}
proc CoUninitialize*(): void {.stdcall, dynlib: "ole32", importc.}
proc CoCreateInstance*(rclsid: REFCLSID, pUnkOuter: pointer, dwClsContext: DWORD, riid: REFIID, ppv: ptr LPVOID): HRESULT {.discardable, stdcall, dynlib: "ole32", importc.}

proc ListView_GetItemRect*(list: HWND, item: int32, rect: ptr RECT, part: int32): BOOL =
  rect.left = part   # in: which part of the item (LVIR_BOUNDS); out: the rectangle
  # nimqc:ignore(sink/cast) reason="Win32 takes the structure's address in lParam"
  BOOL SendMessageW(list, LVM_GETITEMRECT, WPARAM(item), cast[LPARAM](rect))

proc ListView_HitTest*(list: HWND, hit: ptr LVHITTESTINFO): int32 =
  # nimqc:ignore(sink/cast) reason="Win32 takes the structure's address in lParam"
  int32 SendMessageW(list, LVM_HITTEST, 0, cast[LPARAM](hit))
