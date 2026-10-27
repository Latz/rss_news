## Plain types the drawing backends (Direct2D on Windows, Cairo on Linux) and the shared board view agree on.

type
  Brush* = enum
    ## Every solid-colour brush the window draws with, recreated whenever the colour palette (light/dark
    ## theme) changes. The order is the order of `themecolors.brushSpecs`.
    brNew,       ## a headline marked as new/unread
    brOld,       ## a headline older than the "fresh" cutoff (faded)
    brNormal,    ## a regular (not new, not old, not highlighted) headline
    brAccent,    ## the window's border accent stripe
    brHamBg,     ## background of the hamburger-menu icon button
    brHamIcon,   ## the hamburger icon's bars
    brLoad,      ## the "loading..." placeholder text shown before any feed data arrived
    brHighlight, ## a headline matching one of the user's highlight keywords
    ## newsboard glass look (all carry an alpha channel):
    brTint,       ## window surface, translucent so the blur shows through
    brGlass,      ## card / pill fill
    brGlassHover, ## hovered card / pill fill
    brGlassBorder, ## 1px rim of cards and of the window
    brSpecular,   ## light edge along the top of a card
    brShadow,     ## soft drop shadow layer under cards
    brAccentSoft, ## translucent accent: the active tab pill
    brSkeleton,   ## placeholder bars while the first feeds load (stacked 1..4 times for the shimmer)
    brIconDim,    ## resting settings icon: the muted text colour, dimmed further
    brPanel       ## nearly opaque window colour: tooltips stay readable however transparent the window is

  FontRole* = enum
    ## The text styles of the board; the backend maps each to a font (Segoe UI / the system sans).
    frTab, frTitle, frTitleSmall, frBody, frSmall, frRow, frBadge, frStatus

  BrushSpec* = tuple[rgb: int, alpha: float32]   ## 0xRRGGBB and opacity

  DecodedImage* = object
    width*, height*: int32   ## 0 = nothing decoded
    pixels*: seq[byte]       ## premultiplied BGRA, width * height * 4 bytes
