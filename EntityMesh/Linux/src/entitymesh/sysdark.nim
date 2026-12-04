## Does the desktop want a dark theme? (same order as newsboard: the desktop's colour-scheme choice, GTK's own
## scheme, the theme name; the first one with an opinion wins)
import std/strutils
import gtk4

var desktop: pointer

proc desktopSettings(): pointer =
  if desktop == nil:
    let source = g_settings_schema_source_get_default()
    if source != nil:
      let schema = g_settings_schema_source_lookup(source, "org.gnome.desktop.interface", TrueC)
      if schema != nil:
        g_settings_schema_unref(schema)
        desktop = g_settings_new("org.gnome.desktop.interface")
  desktop

proc systemDark*(): bool =
  let deskSettings = desktopSettings()
  if deskSettings != nil:
    let value = g_settings_get_string(deskSettings, "color-scheme")
    if value != nil:
      let scheme = $value
      g_free(value)
      if scheme == "prefer-dark": return true
      if scheme == "prefer-light": return false
  let settings = gtk_settings_get_default()
  if settings == nil: return true
  var scheme: cint
  g_object_get(settings, "gtk-interface-color-scheme", addr scheme, nil)
  if scheme == GtkInterfaceColorSchemeDark: return true
  if scheme == 3: return false           # explicitly light
  var preferDark: gboolean
  g_object_get(settings, "gtk-application-prefer-dark-theme", addr preferDark, nil)
  if preferDark != 0: return true
  var themeName: cstring
  g_object_get(settings, "gtk-theme-name", addr themeName, nil)
  if themeName != nil:
    result = "dark" in ($themeName).toLowerAscii()
    g_free(themeName)
