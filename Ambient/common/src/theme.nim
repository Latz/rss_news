## Colours of the widget for the dark and the light system theme; shared by Windows and Linux.
## Each platform asks the OS which one is active and hands the answer to `paletteFor`.

type
  Color* = tuple[r, g, b, a: float]
  Palette* = object
    dark*: bool
    tint*: Color       ## translucent glass colour of the window (alpha: the platform adds its own)
    ink*: Color        ## headline
    meta*: Color       ## publisher and age line
    summary*: Color    ## summary text in the popover
    pillText*: Color   ## publisher pills
    glass*: Color      ## fill of the summary card and the pills
    rim*: Color        ## 1px outline of window and cards
    specular*: Color   ## light edge along the top

const
  DarkPalette* = Palette(
    dark: true,
    tint: (0.05, 0.05, 0.07, 1.0), ink: (0.97, 0.97, 0.98, 1.0), meta: (0.80, 0.82, 0.88, 0.58),
    summary: (0.92, 0.93, 0.96, 0.88), pillText: (0.95, 0.95, 0.98, 0.85),
    glass: (1.0, 1.0, 1.0, 0.09), rim: (1.0, 1.0, 1.0, 0.14), specular: (1.0, 1.0, 1.0, 0.22))
  LightPalette* = Palette(
    dark: false,
    tint: (0.96, 0.96, 0.98, 1.0), ink: (0.08, 0.08, 0.11, 1.0), meta: (0.22, 0.24, 0.30, 0.68),
    summary: (0.11, 0.12, 0.16, 0.88), pillText: (0.10, 0.10, 0.14, 0.9),
    glass: (0.0, 0.0, 0.0, 0.06), rim: (0.0, 0.0, 0.0, 0.16), specular: (1.0, 1.0, 1.0, 0.7))

proc paletteFor*(dark: bool): Palette = (if dark: DarkPalette else: LightPalette)
