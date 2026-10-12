## Zeigerlogik: Klick oder Drag? Rein (ohne Win32), deterministisch.
##
## Ein Klick darf zwischen Druecken und Loslassen ein wenig wackeln (Handzittern,
## Touchpad, hohe DPI). Erst wenn die Bewegung die Schwelle *pro Achse* ueberschreitet,
## wird daraus ein Drag; bis dahin wird nichts verschoben. Beim Drag-Beginn wird die
## bis dahin aufgelaufene Bewegung einmalig nachgeliefert, sodass die Karte nicht ruckt.

type
  PointerEvent* = enum
    peNone     ## nichts passiert (Loslassen ohne vorheriges Druecken)
    peClick    ## Klick (Bewegung unter der Schwelle)
    peDragEnd  ## Drag beendet

  PointerTracker* = object
    down: bool
    dragging: bool
    downX, downY: int
    lastX, lastY: int
    threshold*: int   ## Drag-Schwelle in Pixeln je Achse

func dragThreshold*(systemDragPx: int, dpi: float): int =
  ## Drag-Schwelle in physischen Pixeln: doppelt so grosszuegig wie die
  ## Windows-Vorgabe (`SM_CXDRAG`, meist 4 px) und mit der DPI skaliert.
  let base = max(systemDragPx, 4) * 2
  max(int(base.float * max(dpi, 96.0) / 96.0 + 0.5), 4)

func initTracker*(threshold: int): PointerTracker =
  PointerTracker(threshold: threshold)

func isDown*(t: PointerTracker): bool = t.down
func isDragging*(t: PointerTracker): bool = t.dragging

func press*(t: var PointerTracker, x, y: int) =
  ## Maustaste gedrueckt.
  t.down = true
  t.dragging = false
  t.downX = x
  t.downY = y
  t.lastX = x
  t.lastY = y

func move*(t: var PointerTracker, x, y: int): tuple[dx, dy: int] =
  ## Mausbewegung; liefert die Verschiebung, die die Karte mitmachen soll
  ## ((0, 0) solange die Schwelle nicht ueberschritten ist).
  if not t.down: return (0, 0)
  if not t.dragging:
    if max(abs(x - t.downX), abs(y - t.downY)) <= t.threshold: return (0, 0)
    t.dragging = true
    result = (x - t.downX, y - t.downY)   # bisherige Bewegung nachliefern
  else:
    result = (x - t.lastX, y - t.lastY)
  t.lastX = x
  t.lastY = y

func release*(t: var PointerTracker): PointerEvent =
  ## Maustaste losgelassen.
  if not t.down: return peNone
  t.down = false
  result = if t.dragging: peDragEnd else: peClick
  t.dragging = false
