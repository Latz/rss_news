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

func isDown*(tracker: PointerTracker): bool = tracker.down
func isDragging*(tracker: PointerTracker): bool = tracker.dragging

func press*(tracker: var PointerTracker, x, y: int) =
  ## Maustaste gedrueckt.
  tracker.down = true
  tracker.dragging = false
  tracker.downX = x
  tracker.downY = y
  tracker.lastX = x
  tracker.lastY = y

func move*(tracker: var PointerTracker, x, y: int): tuple[dx, dy: int] =
  ## Mausbewegung; liefert die Verschiebung, die die Karte mitmachen soll
  ## ((0, 0) solange die Schwelle nicht ueberschritten ist).
  if not tracker.down: return (0, 0)
  if not tracker.dragging:
    if max(abs(x - tracker.downX), abs(y - tracker.downY)) <= tracker.threshold: return (0, 0)
    tracker.dragging = true
    result = (x - tracker.downX, y - tracker.downY)   # bisherige Bewegung nachliefern
  else:
    result = (x - tracker.lastX, y - tracker.lastY)
  tracker.lastX = x
  tracker.lastY = y

func release*(tracker: var PointerTracker): PointerEvent =
  ## Maustaste losgelassen.
  if not tracker.down: return peNone
  tracker.down = false
  result = if tracker.dragging: peDragEnd else: peClick
  tracker.dragging = false
