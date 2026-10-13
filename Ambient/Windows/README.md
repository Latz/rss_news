# GlanceNews

Tiny ambient desktop widget that shows one RSS headline at a time (Nim, Direct2D, DirectWrite, DWM backdrop).

Build: `nimble release` (or `nim c -o:glancenews.exe src/glancenews.nim`). Tests (shared, in `../common/tests`): `nimble test`. Shared code lives in `../common/src`.

- `feeds.txt` next to the exe (created on first run): one `Name | URL` per line.
- Hover: pause + expand to 140px (summary, publisher pills, Read More). Leave: collapse, rotation resumes after 2s.
- Drag anywhere to move; click opens the article; right-click: pin on top, next, open, refresh, quit.
- Theme: follows the system light/dark choice (Settings > Personalization > Colors; polled every 2 s).
- Accent bar: grey = standard, blue = multi-source cluster, orange = breaking.
- Backdrop: Windows 11 22H2+ uses `DWMWA_SYSTEMBACKDROP_TYPE` (acrylic); older Windows uses accent-policy acrylic.

Rendering uses the shared `wingpu` layer (`../../common/Windows/gpu`, found via `src/glancenews.nims`): Direct3D 11 + Direct2D + DirectWrite + DirectComposition.
