## Qt key events -> what FeedMatrix's neutral input code expects from Windows (WM_KEYDOWN key + WM_CHAR character).
##
## Input:  Qt key codes with their text.
## Output: the test results.
import nimqt   # Qt's include paths for win.nim (imported by keys.nim)
import unittest2
import ../src/feedmatrix/[keys, win]

const
  KeyReturn = 0x01000004
  KeyEscape = 0x01000000
  KeyBackspace = 0x01000003
  KeyDelete = 0x01000007
  KeyTab = 0x01000001
  KeyDown = 0x01000015

suite "keys":
  test "navigation keys":
    check keyOf(KeyDown) == kDown
    check keyOf(KeyReturn) == kEnter
    check keyOf(0x01000005) == kEnter      # keypad Enter
    check keyOf(KeyEscape) == kEsc
    check keyOf(0x01000002) == kTab        # Shift+Tab arrives as Backtab
    check keyOf(0x0100003a) == kF11
    check keyOf(KeyDelete) == kDelete
  test "letters and digits are kLetter (for Ctrl combinations)":
    check keyOf('J'.ord) == kLetter
    check keyOf('0'.ord) == kLetter
    check keyOf(0x2f) == kNone             # '/'
  test "typed characters as WM_CHAR carries them":
    check typedChar('J'.ord, "j", ctrl = false) == 'j'.ord
    check typedChar('J'.ord, "J", ctrl = false) == 'J'.ord
    check typedChar(0x3a, ":", ctrl = false) == ':'.ord
    check typedChar(KeyReturn, "\r", ctrl = false) == 13
    check typedChar(KeyEscape, "\x1b", ctrl = false) == 27
    check typedChar(KeyBackspace, "\b", ctrl = false) == 8
    check typedChar(KeyTab, "\t", ctrl = false) == 9
    check typedChar(0x20, " ", ctrl = false) == 32
    check typedChar(0xdc, "ü", ctrl = false) == 0xfc
  test "Ctrl: control codes only":
    check typedChar('C'.ord, "\x03", ctrl = true) == 3
    check typedChar('V'.ord, "v", ctrl = true) == 22      # some layouts send the letter itself
    check typedChar('0'.ord, "0", ctrl = true) == -1      # Ctrl+0: the key only
  test "keys without a character":
    check typedChar(KeyDelete, "\x7f", ctrl = false) == -1
    check typedChar(KeyDown, "", ctrl = false) == -1
