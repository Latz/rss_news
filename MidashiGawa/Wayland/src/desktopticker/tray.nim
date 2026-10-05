## System tray icon for DesktopTicker.

import nimqt
import nimqt/[qicon, qpixmap, qcolor, qbrush, qpainter]

nimqt.init

proc makeTrayIcon*(): QIcon =
  ## Draws a simple filled dot as the tray icon, rather than loading an
  ## asset file -- keeps the app to a single binary with no data files to
  ## ship or locate at runtime.
  let pm = newQPixmap(32.cint, 32.cint)
  pm.fill(newQColor(0, 0, 0, 0))
  var p = newQPainter()
  discard p.begin(cast[ptr QPaintDevice](pm))
  p.setRenderHint(Antialiasing, true)
  p.setBrush(newQBrush(newQColor(235, 100, 40)))
  p.setPen(Qt_PenStyle.NoPen)
  p.drawEllipse(2.cint, 2.cint, 28.cint, 28.cint)
  discard p.`end`()
  newQIcon(pm[])
