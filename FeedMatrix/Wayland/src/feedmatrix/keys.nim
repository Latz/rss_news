## Qt key events in the shape FeedMatrix's neutral input code expects from Windows: a Key for WM_KEYDOWN (onKeyDown) and
## the character WM_CHAR would carry (appChar) -- Windows sends both for one key press, so the neutral code is built
## for both. Pure (Qt key codes as numbers), unit-tested in tests/test_keys.nim.
##
## Input:  a Qt key code, the event's text, whether Ctrl is held.
## Output: the Key, or the character code Windows would send for it.
from std/unicode import runeAt
import win

proc keyOf*(code: int): Key =
  ## The key of a key event as the application knows it.
  ## Input:  code: Qt's key code
  ## Output: the key, kNone = not used
  case code
  of 0x01000015: kDown
  of 0x01000013: kUp
  of 0x01000017: kPageDown
  of 0x01000016: kPageUp
  of 0x01000010: kHome
  of 0x01000011: kEnd
  of 0x01000004, 0x01000005: kEnter    # Return, keypad Enter
  of 0x01000000: kEsc
  of 0x01000001: kTab
  of 0x01000002: kBackTab   # Shift-Tab
  of 0x01000030: kF1
  of 0x01000031: kF2
  of 0x01000034: kF5
  of 0x01000038: kF9
  of 0x0100003a: kF11
  of 0x01000007: kDelete
  of 0x01000012: kLeft
  of 0x01000014: kRight
  of 0x20: kSpace
  of '0'.ord .. '9'.ord, 'A'.ord .. 'Z'.ord: kLetter   # Ctrl+letter, Ctrl+0; plain ones still come as characters
  else: kNone

proc typedChar*(code: int, text: string, ctrl: bool): int =
  ## What Windows' WM_CHAR would carry for this key (-1: none): control codes for Ctrl+letter, Backspace 8,
  ## Tab 9, Enter 13, Esc 27, else the first character typed (its code point).
  ## Input:  code: Qt's key code; text: the text the key types; ctrl: Ctrl is down
  ## Output: the character code, -1 = none
  if ctrl:
    if code in 'A'.ord .. 'Z'.ord: return code - 'A'.ord + 1
    if text.len == 1 and text[0].ord < 32: return text[0].ord
    return -1
  case code
  of 0x01000003: return 8
  of 0x01000001: return 9
  of 0x01000004, 0x01000005: return 13
  of 0x01000000: return 27
  of 0x01000007: return -1                     # Delete: kDelete only
  else: discard
  if text.len == 0 or text[0].ord == 127: return -1
  let rune = text.runeAt(0)
  int(rune)

