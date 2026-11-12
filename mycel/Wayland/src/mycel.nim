## Myzel-Reader (Linux / Wayland): the Windows program (../../Windows/myzel.nim) unchanged in its logic, built against
## the Qt stand-ins in src/qt (Direct2D/DirectWrite/Win32 -> QPainter, a frameless Qt window, KWin's blur as the glass).
## The neutral modules (graph, layout, similarity, poller, render, ...) come from ../../Windows through the search path.
include "../../Windows/myzel.nim"
