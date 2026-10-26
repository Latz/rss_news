## System tray icon for DesktopTicker.

import nimqt
import nimqt/[qicon, qpixmap, qcolor, qbrush, qpainter]

nimqt.init

proc makeTrayIcon*(): QIcon =
  ## Draws a simple filled dot as the tray icon, rather than loading an
  ## asset file -- keeps the app to a single binary with no data files to
  ## ship or locate at runtime.
  let pixmap = newQPixmap(32.cint, 32.cint)
  pixmap.fill(newQColor(0, 0, 0, 0))
  var painter = newQPainter()
  discard painter.begin(cast[ptr QPaintDevice](pixmap))
  painter.setRenderHint(Antialiasing, true)
  painter.setBrush(newQBrush(newQColor(235, 100, 40)))
  painter.setPen(Qt_PenStyle.NoPen)
  painter.drawEllipse(2.cint, 2.cint, 28.cint, 28.cint)
  discard painter.`end`()
  newQIcon(pixmap[])
