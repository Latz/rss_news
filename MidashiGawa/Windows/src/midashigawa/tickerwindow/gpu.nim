## The Direct2D drawing layer of the ticker window: the shared COM bindings
## (wingpu) plus the brush roles this program draws with.

import wingpu
export wingpu

type
  Brush* = enum
    ## Every solid-colour brush the ticker draws with, recreated whenever the
    ## colour palette (light/dark theme) changes; see `setBrushColors`. The
    ## order is the order of the colours passed to initGpu (render.paletteColors).
    brNew,       ## a headline marked as new/unread
    brOld,       ## a headline older than the "fresh" cutoff (faded)
    brNormal,    ## a regular (not new, not old, not highlighted) headline
    brAccent,    ## the window's border accent stripe
    brHamBg,     ## background of the hamburger-menu icon button
    brHamIcon,   ## the hamburger icon's bars
    brLoad,      ## the "loading..." placeholder text shown before any feed data arrives
    brHighlight  ## a headline matching one of the user's highlight keywords

proc `[]`*(brushes: seq[ComP], role: Brush): ComP =
  ## `gpu.brushes[brNew]`: the brush of a role.
  brushes[ord role]
