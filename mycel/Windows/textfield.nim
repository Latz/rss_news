## Logik eines einzeiligen Texteingabefelds (UTF-8, Caret als Byte-Index). Rein.
##
## Gewaehlte Loesung statt Edit-Control-Subclass: ein Child-Fenster wuerde ueber
## der Direct2D-Swapchain nicht sauber zusammengesetzt ("Airspace"), und die UI
## ist ohnehin komplett in D2D gezeichnet. Eingabe kommt aus WM_CHAR/WM_KEYDOWN.
import std/[strutils, unicode]

type
  TextField* = object
    text*: string
    caret*: int   ## Byte-Offset, immer auf einer Zeichengrenze

func clampCaret(f: var TextField) =
  f.caret = clamp(f.caret, 0, f.text.len)
  while f.caret > 0 and f.caret < f.text.len and (f.text[f.caret].ord and 0xC0) == 0x80:
    dec f.caret

func setText*(f: var TextField, s: string) =
  f.text = s
  f.caret = s.len

func clear*(f: var TextField) =
  f.text = ""
  f.caret = 0

func insert*(f: var TextField, s: string) =
  ## Fuegt Text an der Caret-Position ein (Steuerzeichen und Zeilenumbrueche
  ## werden zu Leerzeichen bzw. verworfen).
  var clean = ""
  for c in s:
    if c in {'\n', '\r', '\t'}: clean.add ' '
    elif ord(c) >= 32 or ord(c) >= 0x80: clean.add c
  f.clampCaret()
  f.text.insert(clean, f.caret)
  f.caret += clean.len

func prevBoundary(s: string, pos: int): int =
  result = pos
  if result > 0:
    dec result
    while result > 0 and (s[result].ord and 0xC0) == 0x80: dec result

func nextBoundary(s: string, pos: int): int =
  result = pos
  if result < s.len:
    inc result
    while result < s.len and (s[result].ord and 0xC0) == 0x80: inc result

func backspace*(f: var TextField) =
  f.clampCaret()
  if f.caret == 0: return
  let start = prevBoundary(f.text, f.caret)
  f.text.delete(start .. f.caret - 1)
  f.caret = start

func deleteForward*(f: var TextField) =
  f.clampCaret()
  if f.caret >= f.text.len: return
  let stop = nextBoundary(f.text, f.caret)
  f.text.delete(f.caret .. stop - 1)

func moveLeft*(f: var TextField) =
  f.clampCaret()
  f.caret = prevBoundary(f.text, f.caret)

func moveRight*(f: var TextField) =
  f.clampCaret()
  f.caret = nextBoundary(f.text, f.caret)

func home*(f: var TextField) = f.caret = 0
func endOfLine*(f: var TextField) = f.caret = f.text.len

func beforeCaret*(f: TextField): string =
  ## Text links vom Caret (zum Vermessen der Caret-Position).
  f.text[0 ..< clamp(f.caret, 0, f.text.len)]

func runeCount*(f: TextField): int = f.text.runeLen
