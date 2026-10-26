## Geometry of the widget that does not depend on the toolkit: sizes, expanding upwards near the bottom of the
## screen, and where the window sits. Used by Windows and Linux (and tested in ../tests).
## Sizes are in DIPs / logical units; "px" values are device pixels (DIPs times the monitor scale).
import anim

const
  WinW* = 380      ## window width
  H0* = 66         ## collapsed height (the header)
  H1* = 158        ## expanded height (header + popover)

type Box* = tuple[left, top, right, bottom: float]

proc heightAt*(expand: float): float =
  ## Current height for an expansion progress of 0..1 (eased).
  H0.float + (H1 - H0).float * easeOutCubic(expand.float32).float

proc flipsUp*(baseY, fullPx, headerPx, areaTop, areaBottom: int): bool =
  ## Expanded, the widget would leave the work area at the bottom and there is room above: it grows upwards
  ## (header stays put). `baseY` is the top of the collapsed widget.
  baseY + fullPx > areaBottom and baseY + headerPx - fullPx >= areaTop

proc popoverOffset*(flipUp: bool): float =
  ## Flipped, the popover (everything below the header) is drawn above it.
  if flipUp: -H0.float else: 0.0

proc buttonBox*(flipUp: bool): Box =
  ## The "Read More" button in content coordinates.
  let offset = popoverOffset(flipUp)
  (WinW.float - 96, 122.0 + offset, WinW.float - 12, 146.0 + offset)

proc contentTop*(flipUp: bool, h: float): float =
  ## Tall window (Linux with a compositor: it never changes its geometry): where the content starts inside it.
  ## The header slot is always at the same place (H1 - H0); the content grows down from it, or up when flipped.
  if flipUp: (H1.float - h) else: (H1 - H0).float

proc headerOffset*(flipUp: bool, h: float): float =
  ## Where the header sits inside content of height `h` (at its bottom edge when flipped).
  if flipUp: h - H0.float else: 0.0

proc tallWindow*(baseY, scale: int): tuple[y, height: int] =
  ## Position and size of the tall window (device pixels) for a collapsed widget whose top is at `baseY`.
  (baseY - ((H1 - H0) * scale), (2 * H1 - H0) * scale)

proc baseFromTall*(windowY, scale: int): int =
  windowY + (H1 - H0) * scale

proc windowTop*(baseY, heightPx, headerPx: int, flipUp: bool, areaTop, areaBottom: int): int =
  ## Top of a window that is resized to the current height: it grows upwards when flipped (the bottom edge stays),
  ## else downwards, and is pushed up when it still would not fit at the bottom.
  if flipUp: return baseY + headerPx - heightPx
  result = baseY
  if result + heightPx > areaBottom: result = max(areaTop, areaBottom - heightPx)

proc baseFromWindow*(windowY, heightPx, headerPx: int, flipUp: bool): int =
  ## Inverse of `windowTop` (without the push-up): the collapsed top, e.g. after the user dragged the window.
  if flipUp: windowY + heightPx - headerPx else: windowY
