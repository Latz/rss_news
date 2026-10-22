# EntityMesh (Linux)

The news as a knowledge graph: entities (organisations, people, places, technologies, laws) are the nodes, their
relations (co-occurrence, cooperation, acquisition, criticism) the edges, laid out by a force-directed simulation.
Nim + GTK 4 + Cairo/Pango. The application is shared with the Windows version (`../common`); see `../Windows/README.md`
for the data flow, the maths and the performance notes. This folder only holds the Linux window and platform code.

Build: `nimble build_release` (or `nim c -o:build/entitymesh src/entitymesh.nim`). Tests: `nimble test`.
Install: `nimble install_user` (program, `.desktop` file, icon into `~/.local`).
Build requirements (pkg-config): `libgtk-4-dev libcairo2-dev libpango1.0-dev libssl-dev`; at run time also
`libsqlite3.so.0` (loaded dynamically).

## Using it

* Data folder `~/.local/share/entitymesh` (`$XDG_DATA_HOME`; `ENTITYMESH_DATA` moves it): `entitymesh.db`, `feeds.json`,
  `settings.json`, `feedstate.json`, `entitymesh.layout`. The first start copies EchoChamber's `feeds.json` when there is
  one, else a few defaults. EchoChamber's `matrix.db` (`~/.local/share/echochamber`) is read as an additional source of
  articles (`ENTITYMESH_MATRIX` points elsewhere, `""` switches it off) and watched with inotify.
* Articles: through the feeddaemon when it runs, otherwise through feedcore (`ENTITYMESH_FEEDDAEMON=never` or
  `"feedDaemon": "never"` in `settings.json` keeps it off the daemon). The Linux daemon has no `feeds.db`; its articles
  arrive with the call.
* Mouse: wheel zooms, dragging the background pans, dragging a node moves it, click selects, double click on the
  background fits the view, the mouse's back button goes back. Keys: `1`-`6` entity types (`6` authors), `Home` fit,
  `Space` freeze the layout, `R`/`F5` refresh, `N` node count, `C` topic clusters on/off, `K` collapse topics when zoomed out, `D` show the rest, `L` label density, `E` minimum edge weight, `M` minimum mentions,
  `Backspace`/`Esc`/`Alt+Left` back / overview, `+`/`-` zoom, `/` search the list, `Up`/`Down`/`PgUp`/`PgDn` walk through it, `V` list view / full graph, `T` theme (auto/light/dark), `A` list order strongest / rising, `W` watch the selected entity, `F1`/`H` help.
* Watch list, "new since last time", the rising order, the author layer, new links (✦), duplicates (⇄), the media
  spectrum, the kept chips, the corrections (type, not an entity), the ticker weight and the new analysis work as on
  Windows (`../Windows/README.md`);
  GTK 4 has no urgency hint, so a new event of a watched entity only shows in the header badge.
* Bridge search: select an entity, `Ctrl`+click a second one to see the strongest chain between them with the article
  behind every hop; `Esc` leaves it (see `../Windows/README.md`).
* Topic clusters (`common/src/entitymesh/clustering.nim`, label propagation on the worker thread whenever a snapshot is
  built): a soft bubble behind each cluster, a coloured rim on its nodes, tinted co-occurrence edges inside it. Selecting
  a node or clicking a bubble dims the other clusters (`Esc` leaves the focus); hovering a bubble lists the topic's three
  strongest entities. Details in `../Windows/README.md`.
* Gear button (bottom right): the optional AI rating (provider, endpoint, model, key, "Test connection"). The key is
  stored in plain text in `settings.json`, which is created readable by the user only (Windows seals it with DPAPI).
* The window is opaque: there is no blur-behind on Wayland/X11 in general (`G` and Ctrl+wheel only exist on Windows).
  Light/dark follows the desktop's colour scheme.
* `ENTITYMESH_MAX_NODES`, `ENTITYMESH_SIM_NODES`, `ENTITYMESH_MIN_MENTIONS` as on Windows; `ENTITYMESH_TRACE=1`
  appends stage times and a frame-time breakdown to `$TMPDIR/entitymesh_trace.txt`.

## Layout of the code

    src/entitymesh.nim             GTK window, input controllers -> app*, light/dark polling
    src/entitymesh/platform.nim    UI-thread messages (GLib), timers, worker wake-up pipe, inotify watch
    src/entitymesh/gfx.nim         Cairo + Pango primitives (the Linux half of gfx)
    src/entitymesh/settingsdlg.nim the AI settings dialog (GTK)
    src/entitymesh/sqlite.nim      libsqlite3.so.0 binding
    src/entitymesh/secret.nim      API key at rest (plain text, file mode 0600)
    src/entitymesh/gtkextra.nim, sysdark.nim   extra GTK/Pango bindings, desktop colour scheme

GTK 4 draws one `GtkDrawingArea`; a frame is only produced when something changed or moves. A frame that asks for the
next one (the layout is still moving) must not queue the draw from inside the draw callback (GTK ignores that): it
waits for the next tick of the frame clock (`requestRedraw` in `src/entitymesh.nim`).
