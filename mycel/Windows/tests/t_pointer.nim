import std/unittest
import ../pointer

suite "Klick oder Drag":
  test "Klick ohne Bewegung":
    var t = initTracker(8)
    t.press(100, 100)
    check t.move(100, 100) == (0, 0)
    check t.release() == peClick

  test "Klick mit Handzittern bleibt ein Klick und verschiebt nichts":
    var t = initTracker(dragThreshold(4, 96))
    t.press(200, 150)
    var sumX, sumY = 0
    for (x, y) in [(201, 150), (203, 151), (205, 149), (206, 152), (204, 150)]:
      let (dx, dy) = t.move(x, y)
      sumX += dx
      sumY += dy
    check (sumX, sumY) == (0, 0)
    check not t.isDragging
    check t.release() == peClick

  test "Schwelle ist je Achse, nicht Manhattan":
    # (6, 6) waere Manhattan 12 > 8, je Achse aber noch unter der Schwelle von 8
    var t = initTracker(8)
    t.press(0, 0)
    check t.move(6, 6) == (0, 0)
    check t.release() == peClick

  test "Echter Drag liefert die gesamte Bewegung genau einmal":
    var t = initTracker(8)
    t.press(100, 100)
    check t.move(104, 100) == (0, 0)             # noch unter der Schwelle
    check t.move(120, 105) == (20, 5)            # Schwelle ueberschritten: alles nachliefern
    check t.isDragging
    check t.move(130, 105) == (10, 0)
    check t.move(130, 95) == (0, -10)
    check t.release() == peDragEnd               # Drag erzeugt keinen Klick

  test "Zurueckwackeln nach Drag-Beginn macht keinen Klick daraus":
    var t = initTracker(8)
    t.press(0, 0)
    discard t.move(30, 0)
    discard t.move(1, 0)    # wieder nahe am Start
    check t.release() == peDragEnd

  test "Ohne Druecken passiert nichts":
    var t = initTracker(8)
    check t.move(50, 50) == (0, 0)
    check t.release() == peNone

  test "Schwelle skaliert mit der DPI":
    check dragThreshold(4, 96) == 8
    check dragThreshold(4, 144) == 12
    check dragThreshold(4, 192) == 16
    check dragThreshold(2, 96) == 8      # nie unter der Windows-Vorgabe von 4 (x2)
    check dragThreshold(4, 0) == 8       # ungueltige DPI -> 96

  test "Klick mit 10 px Zittern bei 144 DPI":
    var t = initTracker(dragThreshold(4, 144))
    t.press(500, 400)
    check t.move(510, 396) == (0, 0)
    check t.release() == peClick
