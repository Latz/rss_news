## winshell's declarations are the same as winim's: constant values, sizes and field offsets.
import unittest2
import winshell
from winim/inc/commdlg import nil
from winim/inc/commctrl import nil
from winim/inc/shellapi import nil
from winim/inc/uxtheme import nil
from winim/inc/objbase import nil

template sameLayout(ours, theirs: typedesc): bool =
  var a: ours
  var b: theirs
  var offsetsA, offsetsB: seq[int]
  for field in a.fields: offsetsA.add cast[int](addr field) - cast[int](addr a)
  for field in b.fields: offsetsB.add cast[int](addr field) - cast[int](addr b)
  sizeof(ours) == sizeof(theirs) and offsetsA == offsetsB

suite "winshell":
  test "structs have winim's size and field offsets":
    doAssert sameLayout(winshell.OPENFILENAMEW, commdlg.OPENFILENAMEW)
    doAssert sameLayout(winshell.TCHOOSECOLORW, commdlg.TCHOOSECOLORW)
    doAssert sameLayout(winshell.TCHOOSEFONTW, commdlg.TCHOOSEFONTW)
    doAssert sameLayout(winshell.NOTIFYICONDATAW_UNION1, shellapi.NOTIFYICONDATAW_UNION1)
    doAssert sameLayout(winshell.NOTIFYICONDATAW, shellapi.NOTIFYICONDATAW)
    doAssert sameLayout(winshell.HDITEMW, commctrl.HDITEMW)
    doAssert sameLayout(winshell.LVITEMW, commctrl.LVITEMW)
    doAssert sameLayout(winshell.LVHITTESTINFO, commctrl.LVHITTESTINFO)
    doAssert sameLayout(winshell.LVCOLUMNW, commctrl.LVCOLUMNW)
    doAssert sameLayout(winshell.TNMCUSTOMDRAW, commctrl.TNMCUSTOMDRAW)
    doAssert sameLayout(winshell.NMLVCUSTOMDRAW, commctrl.NMLVCUSTOMDRAW)
    doAssert sameLayout(winshell.TINITCOMMONCONTROLSEX, commctrl.TINITCOMMONCONTROLSEX)
    doAssert sameLayout(winshell.NMLISTVIEW, commctrl.NMLISTVIEW)
    doAssert sameLayout(winshell.TCITEMW, commctrl.TCITEMW)
    doAssert sameLayout(winshell.MARGINS, uxtheme.MARGINS)

  test "constants have winim's values":
    doAssert winshell.OFN_OVERWRITEPROMPT == commdlg.OFN_OVERWRITEPROMPT
    doAssert winshell.OFN_PATHMUSTEXIST == commdlg.OFN_PATHMUSTEXIST
    doAssert winshell.OFN_FILEMUSTEXIST == commdlg.OFN_FILEMUSTEXIST
    doAssert winshell.CC_RGBINIT == commdlg.CC_RGBINIT
    doAssert winshell.CC_FULLOPEN == commdlg.CC_FULLOPEN
    doAssert winshell.CC_ENABLEHOOK == commdlg.CC_ENABLEHOOK
    doAssert winshell.CF_SCREENFONTS == commdlg.CF_SCREENFONTS
    doAssert winshell.CF_ENABLEHOOK == commdlg.CF_ENABLEHOOK
    doAssert winshell.CF_INITTOLOGFONTSTRUCT == commdlg.CF_INITTOLOGFONTSTRUCT
    doAssert winshell.CF_NOVERTFONTS == commdlg.CF_NOVERTFONTS
    doAssert winshell.LVM_FIRST == commctrl.LVM_FIRST
    doAssert winshell.HDM_FIRST == commctrl.HDM_FIRST
    doAssert winshell.NM_FIRST == commctrl.NM_FIRST
    doAssert winshell.NM_DBLCLK == commctrl.NM_DBLCLK
    doAssert winshell.NM_CUSTOMDRAW == commctrl.NM_CUSTOMDRAW
    doAssert winshell.LVN_FIRST == commctrl.LVN_FIRST
    doAssert winshell.CDRF_DODEFAULT == commctrl.CDRF_DODEFAULT
    doAssert winshell.CDRF_NEWFONT == commctrl.CDRF_NEWFONT
    doAssert winshell.CDRF_SKIPDEFAULT == commctrl.CDRF_SKIPDEFAULT
    doAssert winshell.CDRF_NOTIFYITEMDRAW == commctrl.CDRF_NOTIFYITEMDRAW
    doAssert winshell.CDDS_PREPAINT == commctrl.CDDS_PREPAINT
    doAssert winshell.CDDS_ITEM == commctrl.CDDS_ITEM
    doAssert winshell.CDDS_ITEMPREPAINT == commctrl.CDDS_ITEMPREPAINT
    doAssert winshell.HDI_TEXT == commctrl.HDI_TEXT
    doAssert winshell.HDM_GETITEMW == commctrl.HDM_GETITEMW
    doAssert winshell.LVS_REPORT == commctrl.LVS_REPORT
    doAssert winshell.LVS_SINGLESEL == commctrl.LVS_SINGLESEL
    doAssert winshell.LVS_SHOWSELALWAYS == commctrl.LVS_SHOWSELALWAYS
    doAssert winshell.LVS_NOCOLUMNHEADER == commctrl.LVS_NOCOLUMNHEADER
    doAssert winshell.LVM_GETITEMCOUNT == commctrl.LVM_GETITEMCOUNT
    doAssert winshell.LVIF_TEXT == commctrl.LVIF_TEXT
    doAssert winshell.LVIS_FOCUSED == commctrl.LVIS_FOCUSED
    doAssert winshell.LVIS_SELECTED == commctrl.LVIS_SELECTED
    doAssert winshell.LVIS_STATEIMAGEMASK == commctrl.LVIS_STATEIMAGEMASK
    doAssert winshell.LVM_INSERTITEMW == commctrl.LVM_INSERTITEMW
    doAssert winshell.LVM_DELETEALLITEMS == commctrl.LVM_DELETEALLITEMS
    doAssert winshell.LVNI_SELECTED == commctrl.LVNI_SELECTED
    doAssert winshell.LVM_GETNEXTITEM == commctrl.LVM_GETNEXTITEM
    doAssert winshell.LVIR_BOUNDS == commctrl.LVIR_BOUNDS
    doAssert winshell.LVM_ENSUREVISIBLE == commctrl.LVM_ENSUREVISIBLE
    doAssert winshell.LVCF_WIDTH == commctrl.LVCF_WIDTH
    doAssert winshell.LVCF_TEXT == commctrl.LVCF_TEXT
    doAssert winshell.LVM_INSERTCOLUMNW == commctrl.LVM_INSERTCOLUMNW
    doAssert winshell.LVM_SETITEMSTATE == commctrl.LVM_SETITEMSTATE
    doAssert winshell.LVM_GETITEMSTATE == commctrl.LVM_GETITEMSTATE
    doAssert winshell.LVM_SETITEMTEXTW == commctrl.LVM_SETITEMTEXTW
    doAssert winshell.LVM_SETEXTENDEDLISTVIEWSTYLE == commctrl.LVM_SETEXTENDEDLISTVIEWSTYLE
    doAssert winshell.LVS_EX_CHECKBOXES == commctrl.LVS_EX_CHECKBOXES
    doAssert winshell.LVS_EX_FULLROWSELECT == commctrl.LVS_EX_FULLROWSELECT
    doAssert winshell.LVS_EX_DOUBLEBUFFER == commctrl.LVS_EX_DOUBLEBUFFER
    doAssert winshell.LVM_GETBKCOLOR == commctrl.LVM_GETBKCOLOR
    doAssert winshell.LVM_GETITEMRECT == commctrl.LVM_GETITEMRECT
    doAssert winshell.LVM_HITTEST == commctrl.LVM_HITTEST
    doAssert winshell.LVM_GETTEXTCOLOR == commctrl.LVM_GETTEXTCOLOR
    doAssert winshell.LVM_GETITEMTEXTW == commctrl.LVM_GETITEMTEXTW
    doAssert winshell.LVN_ITEMCHANGED == commctrl.LVN_ITEMCHANGED
    doAssert winshell.NIM_ADD == shellapi.NIM_ADD
    doAssert winshell.NIM_DELETE == shellapi.NIM_DELETE
    doAssert winshell.NIF_MESSAGE == shellapi.NIF_MESSAGE
    doAssert winshell.NIF_ICON == shellapi.NIF_ICON
    doAssert winshell.NIF_TIP == shellapi.NIF_TIP
    doAssert winshell.LVM_DELETEITEM == commctrl.LVM_DELETEITEM
    doAssert winshell.LVM_SETITEMW == commctrl.LVM_SETITEMW
    doAssert winshell.LVM_SETCOLUMNW == commctrl.LVM_SETCOLUMNW
    doAssert winshell.LVIF_STATE == commctrl.LVIF_STATE
    doAssert winshell.LVN_COLUMNCLICK == commctrl.LVN_COLUMNCLICK
    doAssert winshell.NM_RCLICK == commctrl.NM_RCLICK
    doAssert winshell.ICC_LISTVIEW_CLASSES == commctrl.ICC_LISTVIEW_CLASSES
    doAssert winshell.ICC_TAB_CLASSES == commctrl.ICC_TAB_CLASSES
    doAssert winshell.TCM_FIRST == commctrl.TCM_FIRST
    doAssert winshell.TCM_INSERTITEMW == commctrl.TCM_INSERTITEMW
    doAssert winshell.TCM_DELETEALLITEMS == commctrl.TCM_DELETEALLITEMS
    doAssert winshell.TCM_GETCURSEL == commctrl.TCM_GETCURSEL
    doAssert winshell.TCM_SETCURSEL == commctrl.TCM_SETCURSEL
    doAssert winshell.TCN_FIRST == commctrl.TCN_FIRST
    doAssert winshell.TCN_SELCHANGE == commctrl.TCN_SELCHANGE
    doAssert winshell.TCIF_TEXT == commctrl.TCIF_TEXT
    doAssert winshell.NIM_MODIFY == shellapi.NIM_MODIFY
    doAssert winshell.NIF_INFO == shellapi.NIF_INFO
    doAssert winshell.NIIF_INFO == shellapi.NIIF_INFO
    doAssert winshell.NIIF_USER == shellapi.NIIF_USER
    doAssert winshell.NIIF_LARGE_ICON == shellapi.NIIF_LARGE_ICON
    doAssert winshell.SE_ERR_ACCESSDENIED == shellapi.SE_ERR_ACCESSDENIED
    doAssert winshell.CLSCTX_INPROC_SERVER == objbase.CLSCTX_INPROC_SERVER
    doAssert winshell.COINIT_APARTMENTTHREADED == objbase.COINIT_APARTMENTTHREADED
    doAssert winshell.COINIT_MULTITHREADED == objbase.COINIT_MULTITHREADED
