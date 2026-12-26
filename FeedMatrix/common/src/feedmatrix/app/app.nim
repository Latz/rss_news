## FeedMatrix's main window: SignalGrid's dense terminal look and keys (Direct2D, j/k with counts, gg/G, `:` commands,
## mode chip, `?` help) on the FeedMatrix store (folders, OPML, FTS5 search) with reader2's full text in the READ pane.
## SOURCES | STORIES | READ, a top strip and a status line. State is module-level, like SignalGrid's app.nim.
## This folder holds the entry points for the window procedure; the parts below it, in dependency order:
##   state (shared state, helpers) -> model (lists, selection) -> readtext (READ content) -> fetching (fetcher, daemon,
##   settings) -> commands (`:` line) -> input (keys) -> draw (one frame) -> app
##
## Input:  see lifecycle (start, end, system changes), frame (drawing, timers), typing (keys), scrolling (wheel), mousemove,
##         clicking, contextmenu (right click) and hittest (what is under the mouse).
## Output: see there; this file only passes on their app... procs, the helpers stay internal.
import lifecycle, frame, typing, hittest, scrolling, mousemove, clicking, contextmenu
export lifecycle, frame, typing, clicking, contextmenu
export hittest.appOverBorder, hittest.appOverTitle, scrolling.appWheel
export mousemove.appMouseMove, mousemove.appMouseUp, mousemove.appMouseLeave
