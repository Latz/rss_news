# Newsboard for Linux

The Linux version of the news board: a frameless GTK 4 window drawn with Cairo/Pango, settings windows from plain GTK widgets.
It runs on GNOME, XFCE and KDE Plasma, on Wayland and X11 (the toolkit picks the display server; moving and resizing are
requested from the compositor, so no X11-only calls are used). Behaviour, ranking, AI and storage are the shared code in
`../common`; see `../common/README.md` for what the program does and `../common/Anleitung.md` / `Manual.md` for the user guide.

## Build

    sudo apt install libgtk-4-dev libcairo2-dev libpango1.0-dev libgdk-pixbuf-2.0-dev libssl-dev   # Debian / Ubuntu
    nimble build          # -> ./newsboard   (Nim >= 2.0; zippy and brotli come from nimble)
    nimble test           # the shared unit tests on the Linux libraries
    nimble install_user   # ~/.local/bin/newsboard + .desktop file + icon

Other distributions: Fedora `gtk4-devel cairo-devel pango-devel gdk-pixbuf2-devel openssl-devel`, Arch `gtk4 cairo pango gdk-pixbuf2 openssl`.
At run time the program needs GTK 4.20 or newer for the automatic dark/light switch (older versions fall back to the theme name),
`libssl.so.3` for HTTPS, and GdkPixbuf loaders for article pictures (JPEG/PNG are always there; WebP/AVIF need the matching loader package).
Packaging: a Flatpak or AppImage is the way to ship it to other distributions; the `.desktop` file (`de.latz.newsboard.desktop`,
categories `Network;News;GTK;`) and the icon are ready for that. Both use the application id `de.latz.newsboard`.

## Data

`$XDG_CONFIG_HOME/newsboard` (default `~/.config/newsboard`): `settings.json`, `feeds.json`, the article store and the other state files
(the list is in `../common/README.md`). Extra translations: `*.po` files in `newsboard/lang` there, next to the program, or in
`$XDG_DATA_DIRS/newsboard/lang`.

## Feeddaemon

With the Linux feeddaemon running (`../../feeddaemon/Linux`, app id `newsboard`) the board pulls its articles over the daemon's
Unix socket (`$XDG_RUNTIME_DIR/feeddaemon.sock`) and falls back to its own fetching when the daemon is gone; an external daemon over
HTTP is configured in the settings window (tab FeedDaemon). The client is `../../common/Linux/feeddaemonclient`, the same
interface as the Windows one, but pull-only (no `feeds.db`, no push event: it asks every minute). The status line therefore shows
"last fetch none yet" because the Linux daemon does not report it.

## Differences to the Windows version

- No blurred glass: the window surface is translucent where the compositor allows it (opaque without a compositor).
- "Always on top" is not offered: a GTK 4 client cannot raise itself on Wayland; use the desktop's window menu.
- The window position is not saved (a Wayland client cannot read it); the size is.
- The dialogs follow the desktop theme (GTK widgets instead of Dear ImGui).
- Links and `feeds.json` / `settings.json` open through the desktop's default handler (`gtk_show_uri`).

## Layout of the sources

    src/newsboard.nim                 entry point: AppOps for the shared controller
    src/newsboard/platform_linux.nim  where translations are searched
    src/newsboard/ui/gtk4.nim         the GTK 4 / GLib / Cairo / Pango / GdkPixbuf calls we use (importc, pkg-config)
    src/newsboard/ui/canvas_cairo.nim the drawing primitives of the board view + picture decoding
    src/newsboard/ui/app_gtk.nim      window, pointer handling, timers, context menu, worker wake-up (g_idle_add)
    src/newsboard/ui/dialogs_gtk.nim  settings, advanced settings, debug and message windows
