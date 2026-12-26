"""Makes the program icon src/feedmatrix.ico (resource 1, see src/feedmatrix.rc) from ../common/icon2.png.
Run again after icon2.png changes: python tools/make_icons.py (Pillow). The colour frames shown while fetching
are computed at run time (src/feedmatrix/win.nim), so they cost nothing in the exe.

Input:  common/icon2.png.
Output: Windows/src/feedmatrix.ico with the sizes 16 to 256."""
from pathlib import Path
from PIL import Image

here = Path(__file__).resolve().parent.parent
source = Image.open(here.parent / "common" / "icon2.png").convert("RGBA")
source.save(here / "src" / "feedmatrix.ico", sizes=[(s, s) for s in (256, 64, 48, 40, 32, 24, 20, 16)])
