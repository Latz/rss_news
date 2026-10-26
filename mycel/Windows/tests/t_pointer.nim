import unittest2
import ../pointer

suite "Klick oder Drag":
  test "Klick ohne Bewegung":
    var tracker = initTracker(8)
    tracker.press(100, 100)
    check tracker.move(100, 100) == (0, 0)
    check tracker.release() == peClick

  test "Klick mit Handzittern bleibt ein Klick und verschiebt nichts":
    var tracker = initTracker(dragThreshold(4, 96))
    tracker.press(200, 150)
    var sumX, sumY = 0
    for (x, y) in [(201, 150), (203, 151), (205, 149), (206, 152), (204, 150)]:
      let (dx, dy) = tracker.move(x, y)
      sumX += dx
      sumY += dy
    check (sumX, sumY) == (0, 0)
    check not tracker.isDragging
    check tracker.release() == peClick

  test "Schwelle ist je Achse, nicht Manhattan":
    # (6, 6) waere Manhattan 12 > 8, je Achse aber noch unter der Schwelle von 8
    var tracker = initTracker(8)
    tracker.press(0, 0)
    check tracker.move(6, 6) == (0, 0)
    check tracker.release() == peClick

  test "Echter Drag liefert die gesamte Bewegung genau einmal":
    var tracker = initTracker(8)
    tracker.press(100, 100)
    check tracker.move(104, 100) == (0, 0)             # noch unter der Schwelle
    check tracker.move(120, 105) == (20, 5)            # Schwelle ueberschritten: alles nachliefern
    check tracker.isDragging
    check tracker.move(130, 105) == (10, 0)
    check tracker.move(130, 95) == (0, -10)
    check tracker.release() == peDragEnd               # Drag erzeugt keinen Klick

  test "Zurueckwackeln nach Drag-Beginn macht keinen Klick daraus":
    var tracker = initTracker(8)
    tracker.press(0, 0)
    discard tracker.move(30, 0)
    discard tracker.move(1, 0)    # wieder nahe am Start
    check tracker.release() == peDragEnd

  test "Ohne Druecken passiert nichts":
    var tracker = initTracker(8)
    check tracker.move(50, 50) == (0, 0)
    check tracker.release() == peNone

  test "Schwelle skaliert mit der DPI":
    check dragThreshold(4, 96) == 8
    check dragThreshold(4, 144) == 12
    check dragThreshold(4, 192) == 16
    check dragThreshold(2, 96) == 8      # nie unter der Windows-Vorgabe von 4 (x2)
    check dragThreshold(4, 0) == 8       # ungueltige DPI -> 96

  test "Klick mit 10 px Zittern bei 144 DPI":
    var tracker = initTracker(dragThreshold(4, 144))
    tracker.press(500, 400)
    check tracker.move(510, 396) == (0, 0)
    check tracker.release() == peClick
