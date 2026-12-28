## Binding to the thin C layer over Dear ImGui (vendor/bridge.cpp). ImGui, its Win32 / DirectX 11
## backends and the bridge are compiled statically into the exe (C++ files inside a C-backend build);
## nothing is loaded at run time except the system's d3dcompiler_47.dll (shader compiler of the backend).
## One `Bridge` per dialog window: its own ImGui context, drawing into that window's swapchain.
## All widget calls act on the context of the last `begin`.

import std/os

const
  vendorDir = currentSourcePath().parentDir() / ".." / ".." / "vendor"
  imguiDir = vendorDir / "imgui"

{.passC: "-I" & imguiDir & " -I" & imguiDir / "backends" & " -DIMGUI_DISABLE_OBSOLETE_FUNCTIONS -fno-exceptions -fno-rtti".}
{.compile: imguiDir / "imgui.cpp".}
{.compile: imguiDir / "imgui_draw.cpp".}
{.compile: imguiDir / "imgui_tables.cpp".}
{.compile: imguiDir / "imgui_widgets.cpp".}
{.compile: imguiDir / "backends" / "imgui_impl_dx11.cpp".}
{.compile: imguiDir / "backends" / "imgui_impl_win32.cpp".}
{.compile: vendorDir / "bridge.cpp".}
# -flto-partition=none: with the release build's -flto -Os, gcc 11 hits an internal compiler error in imgui.cpp when
# the link-time optimiser splits the program into partitions; as a single unit it links fine (no effect without -flto).
{.passL: "-static-libstdc++ -static-libgcc -flto-partition=none -ld3d11 -ldxgi -ldwmapi -ld3dcompiler -lole32 -lwindowscodecs -lgdi32".}

type Bridge* = distinct pointer

proc br_create(hwnd, device, swapchain: pointer, fontPath: cstring, sizeNormal, sizeSmall: cfloat): pointer {.importc, cdecl.}
proc br_destroy(handle: pointer) {.importc, cdecl.}
proc br_wndproc(handle, hwnd: pointer, msg: cuint, wParam: culonglong, lParam: clonglong): clonglong {.importc, cdecl.}
proc br_set_style(handle: pointer, background, text, muted, accent, hot, dark: cint, tintAlpha: cfloat) {.importc, cdecl.}
proc br_begin(handle: pointer, width, height: cint) {.importc, cdecl.}
proc br_end(handle: pointer, radius: cfloat) {.importc, cdecl.}
proc br_cursor(x, y: cfloat) {.importc, cdecl.}
proc br_same_line(x: cfloat) {.importc, cdecl.}
proc br_item_width(w: cfloat) {.importc, cdecl.}
proc br_text_width(content: cstring): cfloat {.importc, cdecl.}
proc br_card_begin(id: cstring, x, y, w, h: cfloat): cint {.importc, cdecl.}
proc br_card_end() {.importc, cdecl.}
proc br_list_begin(id: cstring, x, y, w, h: cfloat): cint {.importc, cdecl.}
proc br_tab_bar_begin(id: cstring, x, y: cfloat): cint {.importc, cdecl.}
proc br_tab_bar_end() {.importc, cdecl.}
proc br_tab_item_begin(label: cstring): cint {.importc, cdecl.}
proc br_tab_item_end() {.importc, cdecl.}
proc br_text(content: cstring) {.importc, cdecl.}
proc br_text_muted(content: cstring) {.importc, cdecl.}
proc br_text_status(content: cstring, ok: cint, wrap: cfloat) {.importc, cdecl.}
proc br_text_wrapped(content: cstring, wrap: cfloat) {.importc, cdecl.}
proc br_headline(content: cstring, wrap: cfloat, muted: cint) {.importc, cdecl.}
proc br_headline_height(content: cstring, wrap: cfloat): cfloat {.importc, cdecl.}
proc br_selectable(id: cstring, w, h: cfloat): cint {.importc, cdecl.}
proc br_item_mouse_x(): cfloat {.importc, cdecl.}
proc br_item_right_clicked(): cint {.importc, cdecl.}
proc br_title_button(label: cstring, slot: cint): cint {.importc, cdecl.}
proc br_font(path: cstring): pointer {.importc, cdecl.}
proc br_text_flow(s: cstring, wrap: cfloat, font: pointer, size, spacing: cfloat, muted: cint) {.importc, cdecl.}
proc br_text_flow_height(s: cstring, wrap: cfloat, font: pointer, size, spacing: cfloat): cfloat {.importc, cdecl.}
proc br_image_cover(texture: pointer, w, h, texW, texH: cfloat) {.importc, cdecl.}
proc br_item_visible(): cint {.importc, cdecl.}
proc br_push_font(font: pointer, size: cfloat) {.importc, cdecl.}
proc br_pop_font() {.importc, cdecl.}
proc br_item_link(): cint {.importc, cdecl.}
proc br_decode_image(data: pointer, len, maxW: cint, w, h: ptr cint, hash: ptr uint64): pointer {.importc, cdecl, gcsafe.}
proc br_pixels_free(pixels: pointer) {.importc, cdecl, gcsafe.}
proc br_texture_from_pixels(pixels: pointer, w, h: cint): pointer {.importc, cdecl.}
proc br_texture_free(texture: pointer) {.importc, cdecl.}
proc br_image(texture: pointer, w, h: cfloat) {.importc, cdecl.}
proc br_item_double_clicked(): cint {.importc, cdecl.}
proc br_text_muted_wrapped(s: cstring, wrap: cfloat) {.importc, cdecl.}
proc br_text_height(s: cstring, wrap: cfloat): cfloat {.importc, cdecl.}
proc br_popup_open(id: cstring) {.importc, cdecl.}
proc br_popup_begin(id: cstring): cint {.importc, cdecl.}
proc br_popup_item(label: cstring): cint {.importc, cdecl.}
proc br_popup_end() {.importc, cdecl.}
proc br_text_scaled(content: cstring, scale: cfloat, bold: cint) {.importc, cdecl.}
proc br_icon(content: cstring, scale: cfloat) {.importc, cdecl.}
proc br_text_colored(content: cstring, rgb: cint) {.importc, cdecl.}
proc br_rect(w, h: cfloat, rgb: cint, alpha: cfloat) {.importc, cdecl.}
proc br_typed(buf: ptr char, cap: cint): cint {.importc, cdecl.}
proc br_ensure_visible() {.importc, cdecl.}
proc br_scroll(y: cfloat, relative: cint) {.importc, cdecl.}
proc br_focus_next() {.importc, cdecl.}
proc br_splitter(id: cstring, x, y, w, h: cfloat): cfloat {.importc, cdecl.}
proc br_help(content: cstring, wrap: cfloat) {.importc, cdecl.}
proc br_title_bar(title: cstring): cint {.importc, cdecl.}
proc br_input(id: cstring, buf: ptr char, cap: cint, password: cint): cint {.importc, cdecl.}
proc br_input_multiline(id: cstring, buf: ptr char, cap: cint, w, h: cfloat): cint {.importc, cdecl.}
proc br_combo(id: cstring, items: ptr cstring, count: cint, current: ptr cint): cint {.importc, cdecl.}
proc br_input_combo(id: cstring, buf: ptr char, cap: cint, items: ptr cstring, count: cint, w: cfloat): cint {.importc, cdecl.}
proc br_checkbox(label: cstring, value: ptr cint): cint {.importc, cdecl.}
proc br_spin(id: cstring, value: ptr cint, minValue, maxValue: cint): cint {.importc, cdecl.}
proc br_radio(label: cstring, current: ptr cint, value: cint): cint {.importc, cdecl.}
proc br_slider_int(id: cstring, value: ptr cint, minValue, maxValue: cint): cint {.importc, cdecl.}
proc br_button(label: cstring, w, h: cfloat): cint {.importc, cdecl.}
proc br_begin_disabled(disabled: cint) {.importc, cdecl.}
proc br_end_disabled() {.importc, cdecl.}
proc br_escape_pressed(): cint {.importc, cdecl.}
proc br_ctrl_enter_pressed(): cint {.importc, cdecl.}
proc br_wants_frames(): cint {.importc, cdecl.}

const TextCapacity* = 4096   ## bytes of an edit buffer (UTF-8, incl. the terminating NUL)

proc createBridge*(hwnd, device, swapchain: pointer, fontPath: string, sizeNormal, sizeSmall: float32): Bridge =
  Bridge(br_create(hwnd, device, swapchain, fontPath.cstring, sizeNormal, sizeSmall))

proc destroy*(bridge: Bridge) = br_destroy(pointer(bridge))

proc br_set_nav_keyboard(bridge: pointer, on: cint) {.importc, cdecl.}
proc setNavKeyboard*(bridge: Bridge, on: bool) = br_set_nav_keyboard(pointer(bridge), cint(on))
  ## Tab / arrows reach every item, Space / Enter press it (ImGui keyboard navigation).

proc handleMessage*(bridge: Bridge, hwnd: pointer, msg: uint32, wParam: uint64, lParam: int64): bool =
  ## Feeds a window message to ImGui; true if ImGui consumed it.
  br_wndproc(pointer(bridge), hwnd, msg, wParam, lParam) != 0

# nimqc:ignore(param-count) reason="mirrors br_set_style of the C++ bridge"
proc setStyle*(bridge: Bridge, background, text, muted, accent, hot: int, dark: bool, tintAlpha: float32) =
  br_set_style(pointer(bridge), background.cint, text.cint, muted.cint, accent.cint, hot.cint, cint(dark), tintAlpha)

proc br_set_flat(handle: pointer) {.importc, cdecl.}
proc setFlat*(bridge: Bridge) = br_set_flat(pointer(bridge))
  ## After setStyle: square corners and an accent frame instead of the glass rim.

proc beginFrame*(bridge: Bridge, width, height: int) = br_begin(pointer(bridge), width.cint, height.cint)
proc endFrame*(bridge: Bridge, cornerRadius: float32) = br_end(pointer(bridge), cornerRadius)

proc cursor*(x, y: float32) = br_cursor(x, y)
proc sameLine*(x: float32 = 0) = br_same_line(x)
proc itemWidth*(w: float32) = br_item_width(w)
proc textWidth*(content: string): float32 = br_text_width(content.cstring)

proc beginCard*(id: string, x, y, w, h: float32): bool = br_card_begin(id.cstring, x, y, w, h) != 0
proc endCard*() = br_card_end()

proc beginList*(id: string, x, y, w, h: float32): bool = br_list_begin(id.cstring, x, y, w, h) != 0
  ## A scrolling area; close it with `endCard`.

proc beginTabBar*(id: string, x, y: float32): bool = br_tab_bar_begin(id.cstring, x, y) != 0
proc endTabBar*() = br_tab_bar_end()
proc beginTab*(label: string): bool = br_tab_item_begin(label.cstring) != 0   ## close with `endTab` when true
proc endTab*() = br_tab_item_end()

proc text*(content: string) = br_text(content.cstring)
proc textMuted*(content: string) = br_text_muted(content.cstring)
proc textStatus*(content: string, ok: bool, wrapWidth: float32) = br_text_status(content.cstring, cint(ok), wrapWidth)
  ## A result line: green when `ok`, red otherwise.
proc textWrapped*(content: string, wrapWidth: float32) = br_text_wrapped(content.cstring, wrapWidth)
proc textMutedWrapped*(content: string, wrapWidth: float32) = br_text_muted_wrapped(content.cstring, wrapWidth)
proc textHeight*(content: string, wrapWidth: float32): float32 = br_text_height(content.cstring, wrapWidth)   ## of `textWrapped`
proc headline*(content: string, wrapWidth: float32, muted = false) = br_headline(content.cstring, wrapWidth, cint(muted))
  ## Bold, larger text (read items: muted).
proc headlineHeight*(content: string, wrapWidth: float32): float32 = br_headline_height(content.cstring, wrapWidth)
proc selectable*(id: string, w, h: float32): bool = br_selectable(id.cstring, w, h) != 0
proc itemMouseX*(): float32 = br_item_mouse_x()   ## mouse x from the left edge of the last item
proc itemRightClicked*(): bool = br_item_right_clicked() != 0   ## the last item got a right click (context menu)
proc itemVisible*(): bool = br_item_visible() != 0   ## the last item is (partly) in view
proc titleButton*(label: string, slot: int): bool = br_title_button(label.cstring, cint(slot)) != 0
  ## A title-bar button `slot` places left of the close button (see glassdialog.setTitleButtons); true when clicked.
proc pushFont*(font: pointer, size: float32) = br_push_font(font, size)
  ## Another font (nil = the current one) and size for everything until `popFont`; help texts, headlines and scaled text follow.
proc popFont*() = br_pop_font()
proc font*(path: string): pointer = br_font(path.cstring)   ## a font file of this dialog, loaded on first use; nil if missing
proc textFlow*(content: string, wrapWidth: float32, font: pointer, size, spacing: float32, muted = false) =
  ## Body text in `font` (nil = normal) at `size` px, wrapped, each line `spacing` x size high.
  br_text_flow(content.cstring, wrapWidth, font, size, spacing, cint(muted))
proc textFlowHeight*(content: string, wrapWidth: float32, font: pointer, size, spacing: float32): float32 =
  br_text_flow_height(content.cstring, wrapWidth, font, size, spacing)
proc itemLink*(): bool = br_item_link() != 0   ## the last item acts as a link: hand cursor on hover, true when clicked

type Texture* = object
  ## A picture on the GPU of one dialog (ImGui::Image). `handle` nil = none.
  handle*: pointer
  width*, height*: int
  hash*: uint64            ## average hash (8 x 8 grey): copies of one picture in other sizes differ in a few bits

type Pixels* = object
  ## A decoded picture: `width` x `height` BGRA bytes in `data` ("" = the bytes were no readable image).
  width*, height*: int
  hash*: uint64            ## average hash, see Texture.hash
  data*: string

proc decodeImage*(bytes: string, maxWidth: int): Pixels {.gcsafe.} =
  ## Decodes an image file's bytes (WIC: JPEG, PNG, GIF, BMP, ...), scaled down to at most `maxWidth`. Any thread:
  ## decode on a download thread, then only `createTexture(pixels)` on the UI thread.
  if bytes.len == 0: return
  var w, h: cint
  var hash: uint64
  let pixels = br_decode_image(unsafeAddr bytes[0], cint(bytes.len), cint(maxWidth), addr w, addr h, addr hash)
  if pixels == nil: return
  result = Pixels(width: int(w), height: int(h), hash: hash, data: newString(int(w) * int(h) * 4))
  copyMem(addr result.data[0], pixels, result.data.len)
  br_pixels_free(pixels)

proc createTexture*(pixels: Pixels): Texture =
  ## A texture of the dialog whose frame is being built (call inside its draw proc); handle = nil for empty pixels.
  if pixels.data.len == 0: return
  result.handle = br_texture_from_pixels(unsafeAddr pixels.data[0], cint(pixels.width), cint(pixels.height))
  if result.handle != nil: (result.width = pixels.width; result.height = pixels.height; result.hash = pixels.hash)

proc createTexture*(bytes: string, maxWidth: int): Texture =
  ## Decode and upload in one step, on the UI thread (inside the draw proc).
  createTexture(decodeImage(bytes, maxWidth))

proc samePicture*(a, b: Texture): bool =
  ## The two textures show the same picture (possibly scaled or recompressed): at most 6 of 64 hash bits differ.
  if a.hash == 0 or b.hash == 0: return false   # no hash (or a blank picture): nothing to compare
  var diff = a.hash xor b.hash
  var bits = 0
  while diff != 0:
    diff = diff and (diff - 1); inc bits
  bits <= 6

proc free*(texture: var Texture) =
  br_texture_free(texture.handle); texture.handle = nil

proc image*(texture: Texture, w, h: float32) = br_image(texture.handle, w, h)   ## at the cursor, rounded corners
proc imageCover*(texture: Texture, w, h: float32) =
  ## Fills w x h at the cursor, cropped around the centre to that shape (thumbnails).
  br_image_cover(texture.handle, w, h, texture.width.float32, texture.height.float32)
proc itemDoubleClicked*(): bool = br_item_double_clicked() != 0   ## the last item got a left double click
proc openPopup*(id: string) = br_popup_open(id.cstring)   ## opens the context menu `id` at the mouse (same ID level as beginPopup)
proc beginPopup*(id: string): bool = br_popup_begin(id.cstring) != 0   ## draw its items and call `endPopup` when true
proc popupItem*(label: string): bool = br_popup_item(label.cstring) != 0   ## true when clicked (the menu closes)
proc endPopup*() = br_popup_end()
proc textScaled*(content: string, scale: float32, bold = false) = br_text_scaled(content.cstring, scale, cint(bold))   ## normal text, `scale` x normal size; `bold` fakes bold without changing the width
proc icon*(glyph: string, scale: float32 = 1) = br_icon(glyph.cstring, scale)   ## segmdl2 glyph at the visual size of text of that scale
proc textColored*(content: string, rgb: int) = br_text_colored(content.cstring, rgb.cint)   ## normal text in 0xRRGGBB
proc rect*(w, h: float32, rgb: int, alpha: float32 = 1) = br_rect(w, h, rgb.cint, alpha)   ## filled box at the cursor, cursor stays
proc typedKeys*(): string =
  ## ASCII characters typed this frame while no text field has the keyboard.
  var buf: array[64, char]
  let n = br_typed(addr buf[0], buf.len.cint)
  for i in 0 ..< n: result.add buf[i]
proc ensureVisible*() = br_ensure_visible()   ## scroll the current list to the last item if it is out of view
proc scrollTo*(y: float32) = br_scroll(y, 0)
proc scrollBy*(dy: float32) = br_scroll(dy, 1)
proc focusNext*() = br_focus_next()   ## the next text field gets the keyboard
proc splitter*(id: string, x, y, w, h: float32): float32 = br_splitter(id.cstring, x, y, w, h)   ## drag handle: mouse movement in x while dragged
  ## A frameless clickable area; draw text over it with `cursor`.
proc help*(content: string, wrapWidth: float32 = 0) = br_help(content.cstring, wrapWidth)
proc titleBar*(title: string): bool = br_title_bar(title.cstring) != 0   ## true: the close button was clicked

# -- text buffers: a Nim string kept at a fixed capacity, edited in place by ImGui ----------------

proc toBuffer*(value: string, capacity = TextCapacity): string =
  ## A buffer of `capacity` bytes holding `value` (cut to fit), NUL-terminated.
  result = newString(capacity)
  let count = min(value.len, capacity - 1)
  if count > 0: copyMem(addr result[0], unsafeAddr value[0], count)

proc fromBuffer*(buffer: string): string =
  ## The text up to the first NUL.
  let terminator = buffer.find('\0')
  if terminator < 0: buffer else: buffer[0 ..< terminator]

proc input*(id: string, buffer: var string, password = false): bool =
  br_input(id.cstring, addr buffer[0], cint(buffer.len), cint(password)) != 0

proc br_item_entered(): cint {.importc, cdecl.}
proc itemEntered*(): bool = br_item_entered() != 0   ## the last text field was just left with Enter (a one-field dialog: OK)

proc inputMultiline*(id: string, buffer: var string, w, h: float32): bool =
  br_input_multiline(id.cstring, addr buffer[0], cint(buffer.len), w, h) != 0

proc combo*(id: string, items: openArray[string], current: var int): bool =
  var pointers = newSeq[cstring](items.len)
  for i, item in items: pointers[i] = item.cstring
  var chosen = cint(current)
  result = br_combo(id.cstring, addr pointers[0], cint(items.len), addr chosen) != 0
  current = chosen

proc inputCombo*(id: string, buffer: var string, items: openArray[string], w: float32): bool =
  ## An editable field with a drop-down list of suggestions.
  var pointers = newSeq[cstring](items.len)
  for i, item in items: pointers[i] = item.cstring
  br_input_combo(id.cstring, addr buffer[0], cint(buffer.len), addr pointers[0], cint(items.len), w) != 0

proc checkbox*(label: string, value: var bool): bool =
  var flag = cint(value)
  result = br_checkbox(label.cstring, addr flag) != 0
  value = flag != 0

proc spin*(id: string, value: var int, minValue, maxValue: int): bool =
  var number = cint(value)
  result = br_spin(id.cstring, addr number, cint(minValue), cint(maxValue)) != 0
  value = number

proc radio*(label: string, current: var int, value: int): bool =
  ## A radio button of a group sharing `current`; true when it was clicked (and `current` is now `value`).
  var selected = cint(current)
  result = br_radio(label.cstring, addr selected, cint(value)) != 0
  current = selected

proc slider*(id: string, value: var int, minValue, maxValue: int): bool =
  ## A horizontal slider over whole percent values (shown as "74 %"); true while the value changes.
  var number = cint(value)
  result = br_slider_int(id.cstring, addr number, cint(minValue), cint(maxValue)) != 0
  value = number

proc button*(label: string, w: float32 = 0, h: float32 = 0): bool = br_button(label.cstring, w, h) != 0
proc beginDisabled*(disabled: bool) = br_begin_disabled(disabled.cint)   ## greys out and locks what follows; pair with endDisabled
proc endDisabled*() = br_end_disabled()
proc escapePressed*(): bool = br_escape_pressed() != 0
proc ctrlEnterPressed*(): bool = br_ctrl_enter_pressed() != 0   ## Ctrl-Enter, no popup open: a dialog's OK from anywhere in it
proc wantsFrames*(): bool = br_wants_frames() != 0
