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

func clampCaret(field: var TextField) =
  field.caret = clamp(field.caret, 0, field.text.len)
  while field.caret > 0 and field.caret < field.text.len and (field.text[field.caret].ord and 0xC0) == 0x80:
    dec field.caret

func setText*(field: var TextField, text: string) =
  field.text = text
  field.caret = text.len

func clear*(field: var TextField) =
  field.text = ""
  field.caret = 0

func insert*(field: var TextField, text: string) =
  ## Fuegt Text an der Caret-Position ein (Steuerzeichen und Zeilenumbrueche
  ## werden zu Leerzeichen bzw. verworfen).
  var clean = ""
  for character in text:
    if character in {'\n', '\r', '\t'}: clean.add ' '
    elif ord(character) >= 32 or ord(character) >= 0x80: clean.add character
  field.clampCaret()
  field.text.insert(clean, field.caret)
  field.caret += clean.len

func prevBoundary(text: string, pos: int): int =
  result = pos
  if result > 0:
    dec result
    while result > 0 and (text[result].ord and 0xC0) == 0x80: dec result

func nextBoundary(text: string, pos: int): int =
  result = pos
  if result < text.len:
    inc result
    while result < text.len and (text[result].ord and 0xC0) == 0x80: inc result

func backspace*(field: var TextField) =
  field.clampCaret()
  if field.caret == 0: return
  let start = prevBoundary(field.text, field.caret)
  field.text.delete(start .. field.caret - 1)
  field.caret = start

func deleteForward*(field: var TextField) =
  field.clampCaret()
  if field.caret >= field.text.len: return
  let stop = nextBoundary(field.text, field.caret)
  field.text.delete(field.caret .. stop - 1)

func moveLeft*(field: var TextField) =
  field.clampCaret()
  field.caret = prevBoundary(field.text, field.caret)

func moveRight*(field: var TextField) =
  field.clampCaret()
  field.caret = nextBoundary(field.text, field.caret)

func home*(field: var TextField) = field.caret = 0
func endOfLine*(field: var TextField) = field.caret = field.text.len

func beforeCaret*(field: TextField): string =
  ## Text links vom Caret (zum Vermessen der Caret-Position).
  field.text[0 ..< clamp(field.caret, 0, field.text.len)]

func runeCount*(field: TextField): int = field.text.runeLen
