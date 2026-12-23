// Thin extern "C" layer over Dear ImGui (Win32 + DirectX 11 backends) for the glass dialogs (glassui).
// One Bridge per dialog window: its own ImGui context, own backends, drawing into the window's
// DirectComposition swapchain (created in Nim by wingpu). All widget functions act on the
// *current* context, selected by br_begin.
#include <string>
#include <map>
#include "imgui.h"
#include "imgui_impl_win32.h"
#include "imgui_impl_dx11.h"
#include <d3d11.h>
#include <dxgi1_2.h>
#include <wincodec.h>
#include <string.h>
#include <stdlib.h>
#include <math.h>

extern IMGUI_IMPL_API LRESULT ImGui_ImplWin32_WndProcHandler(HWND hWnd, UINT msg, WPARAM wParam, LPARAM lParam);

namespace {

struct Bridge {
  ImGuiContext* ctx = nullptr;
  ID3D11Device* dev = nullptr;
  std::map<std::string, ImFont*> fonts;   // br_font: other font files by path
  ID3D11DeviceContext* devCtx = nullptr;
  IDXGISwapChain1* sc = nullptr;
  HWND hwnd = nullptr;
  ImFont* fontNormal = nullptr;
  ImFont* fontSmall = nullptr;
  ImFont* fontBold = nullptr;   // headlines; the normal font when the bold file is missing
  float sizeNormal = 0, sizeSmall = 0;
  float tint[4] = {0.08f, 0.09f, 0.12f, 0.74f};   // premultiplied in br_end
  bool dark = true;
  bool flat = false;           // br_set_flat
  int width = 0, height = 0;
  bool navKeyboard = false;    // br_set_nav_keyboard on
  bool ctrlEnter = false;      // Ctrl-Enter came (kept from ImGui, which would also press the focused item): the dialog's OK
  bool popupWasOpen = false;   // before this frame's NewFrame: keyboard navigation closes a drop-down on Escape inside it
};

const GUID kTexture2D = {0x6f15aaf2, 0xd208, 0x4e89, {0x9a, 0xb4, 0x48, 0x95, 0x35, 0xd3, 0x4f, 0x9c}};

ImVec4 rgb(int c, float a = 1.0f) {
  return ImVec4(((c >> 16) & 0xFF) / 255.0f, ((c >> 8) & 0xFF) / 255.0f, (c & 0xFF) / 255.0f, a);
}

Bridge* g_current = nullptr;

bool fileExists(const char* path) {
  DWORD attributes = GetFileAttributesA(path);
  return attributes != INVALID_FILE_ATTRIBUTES && !(attributes & FILE_ATTRIBUTE_DIRECTORY);
}

}  // namespace

extern "C" {

void* br_create(void* hwnd, void* device, void* swapchain, const char* fontPath, float sizeNormal, float sizeSmall) {
  IMGUI_CHECKVERSION();
  Bridge* b = new Bridge();
  b->hwnd = (HWND)hwnd;
  b->dev = (ID3D11Device*)device;
  b->sc = (IDXGISwapChain1*)swapchain;
  b->dev->GetImmediateContext(&b->devCtx);
  b->ctx = ImGui::CreateContext();
  ImGui::SetCurrentContext(b->ctx);
  ImGuiIO& io = ImGui::GetIO();
  io.IniFilename = nullptr;
  io.LogFilename = nullptr;
  // Dear ImGui 1.92 rasterises glyphs on demand, so there is no list of characters to maintain: Segoe UI covers Latin,
  // Greek, Cyrillic and Vietnamese, and the fonts below are merged in as fall-backs for what it lacks (Chinese and
  // Japanese kanji, kana, Hangul; segmdl2.ttf: the icon glyphs of the UI, e.g. U+E7B3 / U+ED1A for show / hide). They are only read when a text really uses such a character. A missing file is skipped.
  b->sizeNormal = sizeNormal;
  b->sizeSmall = sizeSmall;
  b->fontNormal = fileExists(fontPath) ? io.Fonts->AddFontFromFileTTF(fontPath, sizeNormal) : nullptr;
  if (!b->fontNormal) {
    b->fontNormal = io.Fonts->AddFontDefault();
  } else {
    std::string folder(fontPath);
    folder = folder.substr(0, folder.find_last_of("\\/") + 1);
    static const char* const fallbacks[] = {"msyh.ttc", "malgun.ttf", "YuGothR.ttc", "segmdl2.ttf"};
    for (const char* name : fallbacks) {
      std::string path = folder + name;
      if (!fileExists(path.c_str())) continue;
      ImFontConfig config;
      config.MergeMode = true;
      io.Fonts->AddFontFromFileTTF(path.c_str(), sizeNormal, &config);
    }
  }
  b->fontSmall = b->fontNormal;   // one font, two sizes (PushFont below)
  b->fontBold = b->fontNormal;
  {
    std::string folder(fontPath);
    std::string bold = folder.substr(0, folder.find_last_of("\\/") + 1) + "segoeuib.ttf";
    if (fileExists(bold.c_str())) b->fontBold = io.Fonts->AddFontFromFileTTF(bold.c_str(), sizeNormal);
  }
  if (!ImGui_ImplWin32_Init(hwnd) || !ImGui_ImplDX11_Init(b->dev, b->devCtx)) {
    ImGui::DestroyContext(b->ctx);
    delete b;
    return nullptr;
  }
  return b;
}

void br_destroy(void* handle) {
  Bridge* b = (Bridge*)handle;
  if (!b) return;
  ImGui::SetCurrentContext(b->ctx);
  ImGui_ImplDX11_Shutdown();
  ImGui_ImplWin32_Shutdown();
  ImGui::DestroyContext(b->ctx);
  if (b->devCtx) b->devCtx->Release();
  if (g_current == b) g_current = nullptr;
  delete b;
}

// Tab / arrows move between all items, Space / Enter press the one with the keyboard (off by default: opt-in per program).
void br_set_nav_keyboard(void* handle, int on) {
  Bridge* b = (Bridge*)handle;
  if (!b) return;
  ImGuiContext* previous = ImGui::GetCurrentContext();
  ImGui::SetCurrentContext(b->ctx);
  ImGuiIO& io = ImGui::GetIO();
  b->navKeyboard = on != 0;
  if (on) io.ConfigFlags |= ImGuiConfigFlags_NavEnableKeyboard;
  else io.ConfigFlags &= ~ImGuiConfigFlags_NavEnableKeyboard;
  ImGui::SetCurrentContext(previous);
}

long long br_wndproc(void* handle, void* hwnd, unsigned msg, unsigned long long w, long long l) {
  Bridge* b = (Bridge*)handle;
  if (!b) return 0;
  bool enterKey = (msg == WM_KEYDOWN || msg == WM_KEYUP) && w == VK_RETURN;
  bool enterChar = msg == WM_CHAR && (w == 10 || w == 13);   // Ctrl-Enter types LF
  if (b->navKeyboard && (enterKey || enterChar) && GetKeyState(VK_CONTROL) < 0) {
    if (msg == WM_KEYDOWN) b->ctrlEnter = true;
    return 0;
  }
  // Messages can arrive while another dialog's frame is being built (Present pumps messages): switch
  // to this window's context for the handler only, and give the frame in progress its context back.
  ImGuiContext* previous = ImGui::GetCurrentContext();
  ImGui::SetCurrentContext(b->ctx);
  LRESULT result = ImGui_ImplWin32_WndProcHandler((HWND)hwnd, msg, (WPARAM)w, (LPARAM)l);
  ImGui::SetCurrentContext(previous);
  return result;
}

// Colours (0xRRGGBB) of the window palette -> ImGui style: dark glass cards, accent controls.
void br_set_style(void* handle, int bg, int text, int muted, int accent, int hot, int dark, float tintAlpha) {
  Bridge* b = (Bridge*)handle;
  ImGui::SetCurrentContext(b->ctx);
  b->dark = dark != 0;
  b->tint[0] = ((bg >> 16) & 0xFF) / 255.0f; b->tint[1] = ((bg >> 8) & 0xFF) / 255.0f; b->tint[2] = (bg & 0xFF) / 255.0f;
  b->tint[3] = tintAlpha;
  ImGuiStyle& s = ImGui::GetStyle();
  ImGui::StyleColorsDark();
  s.WindowRounding = 14; s.ChildRounding = 14; s.FrameRounding = 8; s.PopupRounding = 10; s.GrabRounding = 8;
  s.ScrollbarRounding = 8; s.ScrollbarSize = 12;
  s.FramePadding = ImVec2(10, 5); s.ItemSpacing = ImVec2(8, 8); s.WindowPadding = ImVec2(0, 0);
  s.FrameBorderSize = 0; s.ChildBorderSize = 1; s.PopupBorderSize = 1; s.WindowBorderSize = 0;
  // The glass is white in both schemes (a faint veil on dark, a milky one on light, like the main window's brushes);
  // only the rim and the scrollbar follow the text side: white on dark, black on light.
  const float k = b->dark ? 1.0f : 0.0f;
  ImVec4 glass(1, 1, 1, b->dark ? 0.07f : 0.55f);
  ImVec4 glassHover(1, 1, 1, b->dark ? 0.13f : 0.85f);
  ImVec4 rim(k, k, k, b->dark ? 0.15f : 0.16f);
  s.FrameBorderSize = b->dark ? 0 : 1;   // light: white fields, radio buttons and sliders need an edge to show on the white cards
  ImVec4* c = s.Colors;
  c[ImGuiCol_Text] = rgb(text);
  c[ImGuiCol_TextDisabled] = rgb(muted);
  c[ImGuiCol_WindowBg] = ImVec4(0, 0, 0, 0);
  c[ImGuiCol_ChildBg] = glass;
  c[ImGuiCol_Border] = rim;
  c[ImGuiCol_PopupBg] = rgb(bg, 0.97f);
  c[ImGuiCol_FrameBg] = ImVec4(1, 1, 1, b->dark ? 0.09f : 0.70f);
  c[ImGuiCol_FrameBgHovered] = glassHover;
  c[ImGuiCol_FrameBgActive] = glassHover;
  c[ImGuiCol_Button] = ImVec4(1, 1, 1, b->dark ? 0.10f : 0.60f);
  c[ImGuiCol_ButtonHovered] = glassHover;
  c[ImGuiCol_ButtonActive] = rgb(accent, 0.45f);
  c[ImGuiCol_CheckMark] = rgb(accent);
  c[ImGuiCol_SliderGrab] = rgb(accent);
  c[ImGuiCol_Header] = rgb(accent, 0.30f);
  c[ImGuiCol_HeaderHovered] = rgb(accent, 0.45f);
  c[ImGuiCol_HeaderActive] = rgb(accent, 0.55f);
  c[ImGuiCol_TextSelectedBg] = rgb(accent, 0.40f);
  c[ImGuiCol_Tab] = ImVec4(1, 1, 1, b->dark ? 0.06f : 0.40f);
  c[ImGuiCol_TabHovered] = rgb(accent, 0.45f);
  c[ImGuiCol_TabSelected] = rgb(accent, 0.35f);
  c[ImGuiCol_TabSelectedOverline] = rgb(accent);
  c[ImGuiCol_TabDimmed] = ImVec4(1, 1, 1, b->dark ? 0.06f : 0.40f);
  c[ImGuiCol_TabDimmedSelected] = rgb(accent, 0.35f);
  s.TabRounding = 8; s.TabBarBorderSize = 0;
  c[ImGuiCol_ScrollbarBg] = ImVec4(0, 0, 0, 0);
  c[ImGuiCol_ScrollbarGrab] = ImVec4(k, k, k, 0.25f);
  c[ImGuiCol_ScrollbarGrabHovered] = ImVec4(k, k, k, 0.40f);
  c[ImGuiCol_ScrollbarGrabActive] = ImVec4(k, k, k, 0.55f);
  // keyboard navigation (br_set_nav_keyboard): the item with the keyboard gets an accent frame; off: none
  c[ImGuiCol_NavCursor] = (ImGui::GetIO().ConfigFlags & ImGuiConfigFlags_NavEnableKeyboard) ? rgb(accent) : ImVec4(0, 0, 0, 0);
  (void)hot;
}

// After br_set_style: square corners everywhere, the window frame in the accent colour (GlassPalette.flat).
void br_set_flat(void* handle) {
  Bridge* b = (Bridge*)handle;
  ImGui::SetCurrentContext(b->ctx);
  b->flat = true;
  ImGuiStyle& s = ImGui::GetStyle();
  s.WindowRounding = s.ChildRounding = s.FrameRounding = s.PopupRounding = s.GrabRounding = s.ScrollbarRounding = s.TabRounding = 0;
  s.FrameBorderSize = 1;
}

// ---- frame -----------------------------------------------------------------------------------

void br_begin(void* handle, int width, int height) {
  Bridge* b = (Bridge*)handle;
  g_current = b;
  ImGui::SetCurrentContext(b->ctx);
  b->width = width; b->height = height;
  b->popupWasOpen = ImGui::IsPopupOpen(nullptr, ImGuiPopupFlags_AnyPopupId | ImGuiPopupFlags_AnyPopupLevel);
  ImGui_ImplDX11_NewFrame();
  ImGui_ImplWin32_NewFrame();
  ImGui::NewFrame();
  ImGui::PushFont(b->fontNormal, b->sizeNormal);
  ImGui::SetNextWindowPos(ImVec2(0, 0));
  ImGui::SetNextWindowSize(ImVec2((float)width, (float)height));
  const bool keyboardNav = (ImGui::GetIO().ConfigFlags & ImGuiConfigFlags_NavEnableKeyboard) != 0;   // br_set_nav_keyboard
  ImGui::Begin("##root", nullptr, ImGuiWindowFlags_NoDecoration | ImGuiWindowFlags_NoMove | ImGuiWindowFlags_NoSavedSettings |
                                  ImGuiWindowFlags_NoBringToFrontOnFocus | (keyboardNav ? 0 : ImGuiWindowFlags_NoNav));
}

// Ends the frame, draws the window rim, renders into the swapchain's back buffer over a premultiplied tint, presents.
void br_end(void* handle, float radius) {
  Bridge* b = (Bridge*)handle;
  ImGui::SetCurrentContext(b->ctx);
  ImGui::End();
  ImGui::PopFont();
  ImDrawList* fg = ImGui::GetForegroundDrawList();
  const float k = b->dark ? 1.0f : 0.0f;
  if (b->flat) fg->AddRect(ImVec2(1, 1), ImVec2(b->width - 1.0f, b->height - 1.0f), ImGui::GetColorU32(ImGuiCol_CheckMark), 0, 2.0f, 0);   // CheckMark = accent
  else {
    fg->AddRect(ImVec2(0.5f, 0.5f), ImVec2(b->width - 0.5f, b->height - 0.5f), ImGui::GetColorU32(ImVec4(k, k, k, 0.15f)), radius, 1.0f, 0);   // 1.92.8 swapped thickness and flags
    fg->AddLine(ImVec2(radius, 1.5f), ImVec2(b->width - radius, 1.5f), ImGui::GetColorU32(ImVec4(1, 1, 1, b->dark ? 0.30f : 0.95f)), 1.0f);
  }
  ImGui::Render();

  ID3D11Texture2D* back = nullptr;
  if (SUCCEEDED(b->sc->GetBuffer(0, kTexture2D, (void**)&back))) {
    ID3D11RenderTargetView* rtv = nullptr;
    b->dev->CreateRenderTargetView(back, nullptr, &rtv);
    back->Release();
    if (rtv) {
      const float a = b->tint[3];
      const float clear[4] = {b->tint[0] * a, b->tint[1] * a, b->tint[2] * a, a};
      b->devCtx->OMSetRenderTargets(1, &rtv, nullptr);
      b->devCtx->ClearRenderTargetView(rtv, clear);
      ImGui_ImplDX11_RenderDrawData(ImGui::GetDrawData());
      rtv->Release();
    }
  }
  b->sc->Present(1, 0);
}

// ---- layout ----------------------------------------------------------------------------------

void br_cursor(float x, float y) { ImGui::SetCursorPos(ImVec2(x, y)); }
void br_same_line(float x) { ImGui::SameLine(x); }
void br_item_width(float w) { ImGui::SetNextItemWidth(w); }
float br_text_width(const char* s) { return ImGui::CalcTextSize(s).x; }

// With keyboard navigation (br_set_nav_keyboard) Tab goes through a card's or list's items as if they were outside it;
// else ImGui stops at the box itself and wants Enter to step in.
static ImGuiChildFlags childNav() {
  return (ImGui::GetIO().ConfigFlags & ImGuiConfigFlags_NavEnableKeyboard) ? ImGuiChildFlags_NavFlattened : 0;
}

int br_card_begin(const char* id, float x, float y, float w, float h) {
  ImGui::SetCursorPos(ImVec2(x, y));
  ImGui::PushStyleVar(ImGuiStyleVar_WindowPadding, ImVec2(14, 12));
  int open = ImGui::BeginChild(id, ImVec2(w, h), ImGuiChildFlags_Borders | childNav(), ImGuiWindowFlags_NoScrollbar | ImGuiWindowFlags_NoScrollWithMouse);
  ImGui::PopStyleVar();
  return open;
}
void br_card_end() { ImGui::EndChild(); }

// A scrolling list area in the card look (rows are placed by the caller with br_cursor, child-local).
int br_list_begin(const char* id, float x, float y, float w, float h) {
  ImGui::SetCursorPos(ImVec2(x, y));
  ImGui::PushStyleVar(ImGuiStyleVar_WindowPadding, ImVec2(6, 6));
  int open = ImGui::BeginChild(id, ImVec2(w, h), ImGuiChildFlags_Borders | childNav(), 0);
  ImGui::PopStyleVar();
  return open;
}

// ---- tabs ------------------------------------------------------------------------------------

int br_tab_bar_begin(const char* id, float x, float y) {
  ImGui::SetCursorPos(ImVec2(x, y));
  return ImGui::BeginTabBar(id, ImGuiTabBarFlags_None);
}
void br_tab_bar_end() { ImGui::EndTabBar(); }
int br_tab_item_begin(const char* label) { return ImGui::BeginTabItem(label); }
void br_tab_item_end() { ImGui::EndTabItem(); }

// ---- text ------------------------------------------------------------------------------------

void br_text(const char* s) { ImGui::TextUnformatted(s); }

void br_text_status(const char* s, int ok, float wrap) {
  // a result line in green (ok) or red, wrapped; dark enough to read on the light glass as well
  ImGui::PushStyleColor(ImGuiCol_Text, ok ? ImVec4(0.10f, 0.62f, 0.25f, 1.0f) : ImVec4(0.88f, 0.18f, 0.16f, 1.0f));
  ImGui::PushTextWrapPos(ImGui::GetCursorPosX() + wrap);
  ImGui::TextUnformatted(s);
  ImGui::PopTextWrapPos();
  ImGui::PopStyleColor();
}

void br_text_muted(const char* s) {
  ImGui::PushStyleColor(ImGuiCol_Text, ImGui::GetStyleColorVec4(ImGuiCol_TextDisabled));
  ImGui::TextUnformatted(s);
  ImGui::PopStyleColor();
}

// Normal text wrapped to `wrap` pixels from the cursor.
void br_text_wrapped(const char* s, float wrap) {
  ImGui::PushTextWrapPos(ImGui::GetCursorPosX() + wrap);
  ImGui::TextUnformatted(s);
  ImGui::PopTextWrapPos();
}

// Muted text wrapped to `wrap` pixels from the cursor (read items in a list).
void br_text_muted_wrapped(const char* s, float wrap) {
  ImGui::PushStyleColor(ImGuiCol_Text, ImGui::GetStyleColorVec4(ImGuiCol_TextDisabled));
  br_text_wrapped(s, wrap);
  ImGui::PopStyleColor();
}

// Height in pixels of normal text wrapped to `wrap` pixels (rows of different height in a list).
float br_text_height(const char* s, float wrap) { return ImGui::CalcTextSize(s, nullptr, false, wrap).y; }

// The bold face for the current font: the bold file for the normal font, else the current font itself.
static ImFont* boldFace() { return ImGui::GetFont() == g_current->fontNormal ? g_current->fontBold : ImGui::GetFont(); }

// Headline: bold, 20% larger than the current text, wrapped to `wrap` pixels; muted for read items.
void br_headline(const char* s, float wrap, int muted) {
  ImGui::PushFont(boldFace(), ImGui::GetFontSize() * 1.2f);
  if (muted) ImGui::PushStyleColor(ImGuiCol_Text, ImGui::GetStyleColorVec4(ImGuiCol_TextDisabled));
  br_text_wrapped(s, wrap);
  if (muted) ImGui::PopStyleColor();
  ImGui::PopFont();
}

// Height in pixels of a headline wrapped to `wrap` pixels.
float br_headline_height(const char* s, float wrap) {
  ImGui::PushFont(boldFace(), ImGui::GetFontSize() * 1.2f);
  float h = ImGui::CalcTextSize(s, nullptr, false, wrap).y;
  ImGui::PopFont();
  return h;
}

// A frameless clickable row of the given size (highlighted on hover); draw its texts over it with the cursor.
int br_selectable(const char* id, float w, float h) { return ImGui::Selectable(id, false, 0, ImVec2(w, h)); }

// Mouse x relative to the left edge of the last item (where in a row a click landed).
float br_item_mouse_x() { return ImGui::GetMousePos().x - ImGui::GetItemRectMin().x; }

// The last item was clicked with the right mouse button (context menus).
int br_item_right_clicked() { return ImGui::IsItemClicked(ImGuiMouseButton_Right); }

// The last item as a link: the hand cursor while the mouse is over it; 1 when it was clicked.
int br_item_link() {
  if (ImGui::GetIO().ConfigFlags & ImGuiConfigFlags_NavEnableKeyboard) {
    // keyboard navigation: an invisible button over the text, so Tab reaches the link and Space / Enter open it
    const ImVec2 min = ImGui::GetItemRectMin(), size = ImGui::GetItemRectSize(), after = ImGui::GetCursorScreenPos();
    if (size.x <= 0 || size.y <= 0) return 0;
    ImGui::SetCursorScreenPos(min);
    ImGui::PushID((int)(min.y * 4096 + min.x));
    const bool pressed = ImGui::InvisibleButton("##link", size, ImGuiButtonFlags_EnableNav);
    ImGui::PopID();
    if (ImGui::IsItemHovered()) ImGui::SetMouseCursor(ImGuiMouseCursor_Hand);
    if (ImGui::IsItemFocused() && ImGui::GetIO().NavVisible)   // an invisible button draws no keyboard frame of its own
      ImGui::GetWindowDrawList()->AddRect(ImVec2(min.x - 4, min.y - 2), ImVec2(min.x + size.x + 4, min.y + size.y + 2),
                                          ImGui::GetColorU32(ImGuiCol_NavCursor), 4.0f, 2.0f);
    ImGui::SetCursorScreenPos(after);
    return pressed ? 1 : 0;
  }
  if (!ImGui::IsItemHovered()) return 0;
  ImGui::SetMouseCursor(ImGuiMouseCursor_Hand);
  return ImGui::IsMouseClicked(ImGuiMouseButton_Left);
}

// The last item was double-clicked with the left mouse button.
int br_item_double_clicked() { return ImGui::IsItemHovered() && ImGui::IsMouseDoubleClicked(ImGuiMouseButton_Left); }

// A context menu in the glass style: open it (at the mouse) in one frame, then draw it with begin/item/end every frame
// while begin returns 1. Open and begin must be called at the same ID level (e.g. both outside any card or list).
void br_popup_open(const char* id) { ImGui::OpenPopup(id); }
int br_popup_begin(const char* id) {
  ImGui::PushStyleVar(ImGuiStyleVar_WindowPadding, ImVec2(8, 8));
  ImGui::PushStyleVar(ImGuiStyleVar_ItemSpacing, ImVec2(8, 6));
  int open = ImGui::BeginPopup(id);
  ImGui::PopStyleVar(2);
  return open;
}
int br_popup_item(const char* label) { return ImGui::MenuItem(label); }
void br_popup_end() { ImGui::EndPopup(); }

// Text at `scale` times the current size; `bold` draws a copy 1px to the right, so it looks bold
// with exactly the metrics of the normal text (a real bold face is wider and makes the text jump).
void br_text_scaled(const char* s, float scale, int bold) {
  ImGui::PushFont(nullptr, ImGui::GetFontSize() * scale);
  if (bold) {
    ImVec2 p = ImGui::GetCursorScreenPos();
    ImGui::GetWindowDrawList()->AddText(ImVec2(p.x + 1, p.y), ImGui::GetColorU32(ImGuiCol_Text), s);
  }
  ImGui::TextUnformatted(s);
  ImGui::PopFont();
}

// An icon glyph (segmdl2.ttf) at the visual height of text of `scale` times the normal size.
// Always from the normal font: the icon font is merged into it only.
void br_icon(const char* s, float scale) {
  ImGui::PushFont(g_current->fontNormal, ImGui::GetFontSize() * 0.8f * scale);
  ImGui::TextUnformatted(s);
  ImGui::PopFont();
}

// Another font / size for what follows (until br_pop_font): a program's own text settings for a whole window.
// nullptr keeps the current font.
void br_push_font(void* font, float size) { ImGui::PushFont((ImFont*)font, size); }
void br_pop_font() { ImGui::PopFont(); }

static ImVec4 rgbVec(int rgb, float alpha) {
  return ImVec4(((rgb >> 16) & 255) / 255.0f, ((rgb >> 8) & 255) / 255.0f, (rgb & 255) / 255.0f, alpha);
}

// Normal text in the colour 0xRRGGBB.
void br_text_colored(const char* s, int rgb) { ImGui::TextColored(rgbVec(rgb, 1), "%s", s); }

// A filled rectangle at the cursor (colour 0xRRGGBB); the cursor does not move.
void br_rect(float w, float h, int rgb, float alpha) {
  ImVec2 p = ImGui::GetCursorScreenPos();
  ImGui::GetWindowDrawList()->AddRectFilled(p, ImVec2(p.x + w, p.y + h), ImGui::ColorConvertFloat4ToU32(rgbVec(rgb, alpha)));
}

// Characters typed this frame (ASCII only) while no text field has the keyboard: single-key commands.
int br_typed(char* buf, int cap) {
  ImGuiIO& io = ImGui::GetIO();
  if (io.WantTextInput) return 0;
  int n = 0;
  for (int i = 0; i < io.InputQueueCharacters.Size && n < cap; i++)
    if (io.InputQueueCharacters[i] < 128) buf[n++] = (char)io.InputQueueCharacters[i];
  return n;
}

// Scrolls the current list so the last item is visible (centred when it was out of view).
void br_ensure_visible() { if (!ImGui::IsItemVisible()) ImGui::SetScrollHereY(0.5f); }

// Sets the scroll position of the current list: `relative` adds `y` to it, else it goes to `y`.
void br_scroll(float y, int relative) { ImGui::SetScrollY(relative ? ImGui::GetScrollY() + y : y); }

// The next widget (a text field) gets the keyboard.
void br_focus_next() { ImGui::SetKeyboardFocusHere(); }

// A vertical drag handle at (x, y), window-local, w x h; returns how far the mouse moved in x while it is dragged.
float br_splitter(const char* id, float x, float y, float w, float h) {
  ImGui::SetCursorPos(ImVec2(x, y));
  ImGui::InvisibleButton(id, ImVec2(w, h));
  if (ImGui::IsItemHovered() || ImGui::IsItemActive()) ImGui::SetMouseCursor(ImGuiMouseCursor_ResizeEW);
  return ImGui::IsItemActive() ? ImGui::GetIO().MouseDelta.x : 0.0f;
}

// Small grey help text, wrapped to `wrap` pixels (0 = to the end of the line).
void br_help(const char* s, float wrap) {
  // small in proportion to the current text (sizeSmall when no other size is pushed)
  ImGui::PushFont(ImGui::GetFont() == g_current->fontNormal ? g_current->fontSmall : ImGui::GetFont(),
                  g_current->sizeSmall * ImGui::GetFontSize() / g_current->sizeNormal);
  ImGui::PushStyleColor(ImGuiCol_Text, ImGui::GetStyleColorVec4(ImGuiCol_TextDisabled));
  ImGui::PushTextWrapPos(wrap > 0 ? ImGui::GetCursorPosX() + wrap : 0.0f);
  ImGui::TextUnformatted(s);
  ImGui::PopTextWrapPos();
  ImGui::PopStyleColor();
  ImGui::PopFont();
}

int br_title_button(const char* label, int slot);

// Title bar: title on the left, round close button on the right. Returns 1 when the close button was clicked.
int br_title_bar(const char* title) {
  ImGui::SetCursorPos(ImVec2(22, 14));
  ImGui::PushStyleColor(ImGuiCol_Text, ImGui::GetStyleColorVec4(ImGuiCol_Text));
  ImGui::TextUnformatted(title);
  ImGui::PopStyleColor();
  return br_title_button("\xEE\xA2\xBB##close", 0);   // segmdl2 U+E8BB ChromeClose: same glyph size as maximize
}

// A button in the title bar in the style of the close button, `slot` places left of it (1 = next to it). The dialog
// keeps that area clickable when the program calls setTitleButtons. `label` is usually an icon glyph (segmdl2).
int br_title_button(const char* label, int slot) {
  const float size = 28.0f;
  ImGui::SetCursorPos(ImVec2(g_current->width - size - 14 - slot * (size + 4), 8));
  ImGui::PushStyleColor(ImGuiCol_Button, ImVec4(0, 0, 0, 0));
  ImGui::PushStyleVar(ImGuiStyleVar_FrameRounding, g_current->flat ? 0 : size / 2);
  ImGui::PushStyleVar(ImGuiStyleVar_FrameBorderSize, 0);
  ImGui::PushFont(g_current->fontNormal, g_current->sizeNormal * 0.75f);   // icon glyphs: from the normal font only
  int clicked = ImGui::Button(label, ImVec2(size, size));
  ImGui::PopFont();
  ImGui::PopStyleVar(2);
  ImGui::PopStyleColor();
  return clicked;
}

// ---- inputs ----------------------------------------------------------------------------------

int br_input(const char* id, char* buf, int cap, int password) {
  ImGuiInputTextFlags flags = password ? ImGuiInputTextFlags_Password : 0;
  return ImGui::InputText(id, buf, (size_t)cap, flags);
}

// The last item (a text field) was just left with Enter: a one-field dialog takes that as OK.
int br_item_entered() {
  return ImGui::IsItemDeactivated() && (ImGui::IsKeyPressed(ImGuiKey_Enter, false) || ImGui::IsKeyPressed(ImGuiKey_KeypadEnter, false)) ? 1 : 0;
}

int br_input_multiline(const char* id, char* buf, int cap, float w, float h) {
  return ImGui::InputTextMultiline(id, buf, (size_t)cap, ImVec2(w, h));
}

int br_combo(const char* id, const char** items, int count, int* current) {
  int changed = 0;
  const char* preview = (*current >= 0 && *current < count) ? items[*current] : "";
  if (ImGui::BeginCombo(id, preview)) {
    for (int i = 0; i < count; i++) {
      const bool selected = (i == *current);
      if (ImGui::Selectable(items[i], selected)) { *current = i; changed = 1; }
      if (selected) ImGui::SetItemDefaultFocus();
    }
    ImGui::EndCombo();
  }
  return changed;
}

// Editable combo: a text field plus a drop-down list of suggestions; picking one copies it into the field.
int br_input_combo(const char* id, char* buf, int cap, const char** items, int count, float w) {
  int changed = 0;
  ImGui::PushID(id);
  const float arrow = ImGui::GetFrameHeight();
  ImGui::SetNextItemWidth(w - arrow - ImGui::GetStyle().ItemInnerSpacing.x);
  if (ImGui::InputText("##text", buf, (size_t)cap)) changed = 1;
  const ImVec2 fieldMin = ImGui::GetItemRectMin();
  const float fieldBottom = ImGui::GetItemRectMax().y;
  ImGui::SameLine(0, ImGui::GetStyle().ItemInnerSpacing.x);
  if (ImGui::ArrowButton("##open", ImGuiDir_Down)) ImGui::OpenPopup("##list");
  ImGui::SetNextWindowPos(ImVec2(fieldMin.x, fieldBottom + 2));
  ImGui::SetNextWindowSize(ImVec2(w, 0));
  if (ImGui::BeginPopup("##list")) {
    for (int i = 0; i < count; i++) {
      if (ImGui::Selectable(items[i])) {
        strncpy(buf, items[i], (size_t)cap - 1);
        buf[cap - 1] = 0;
        changed = 1;
      }
    }
    ImGui::EndPopup();
  }
  ImGui::PopID();
  return changed;
}

int br_checkbox(const char* label, int* value) {
  bool v = *value != 0;
  ImGui::PushStyleVar(ImGuiStyleVar_FramePadding, ImVec2(10, 2));   // the box is font size + 2 * padding.y: smaller than for fields
  int changed = ImGui::Checkbox(label, &v);
  ImGui::PopStyleVar();
  *value = v ? 1 : 0;
  return changed;
}

// A radio button: selected while *current == value; clicking it stores `value`.
int br_radio(const char* label, int* current, int value) {
  return ImGui::RadioButton(label, current, value);
}

int br_spin(const char* id, int* value, int minV, int maxV) {
  int changed = ImGui::InputInt(id, value, 1, 1);
  if (*value < minV) *value = minV;
  if (*value > maxV) *value = maxV;
  return changed;
}

// A percent slider: the value is shown as "74 %". `w` = 0 keeps the item width set by br_item_width.
int br_slider_int(const char* id, int* value, int minV, int maxV) {
  return ImGui::SliderInt(id, value, minV, maxV, "%d %%");
}

int br_button(const char* label, float w, float h) { return ImGui::Button(label, ImVec2(w, h)); }

// Everything between the two is greyed out and ignores input when `disabled` is set.
void br_begin_disabled(int disabled) { ImGui::BeginDisabled(disabled != 0); }
void br_end_disabled() { ImGui::EndDisabled(); }

// Escape closes an open drop-down first; only without one it counts as "cancel the dialog".
int br_escape_pressed() {
  if (ImGui::IsPopupOpen(nullptr, ImGuiPopupFlags_AnyPopupId | ImGuiPopupFlags_AnyPopupLevel)) return 0;
  if (g_current && g_current->popupWasOpen) return 0;   // this Escape already closed it (keyboard navigation, in NewFrame)
  return ImGui::IsKeyPressed(ImGuiKey_Escape, false) ? 1 : 0;
}

int br_ctrl_enter_pressed() {
  if (!g_current || !g_current->ctrlEnter) return 0;
  g_current->ctrlEnter = false;
  return ImGui::IsPopupOpen(nullptr, ImGuiPopupFlags_AnyPopupId | ImGuiPopupFlags_AnyPopupLevel) ? 0 : 1;
}

// True while the UI changes by itself (text caret blink, an item being dragged / held): the host keeps drawing.
int br_wants_frames() {
  ImGuiIO& io = ImGui::GetIO();
  return (io.WantTextInput || ImGui::IsAnyItemActive()) ? 1 : 0;
}

// ---- images: encoded bytes (JPEG/PNG/GIF/BMP/...) -> WIC -> D3D11 texture of the current dialog -> ImGui::Image ----

// Average hash of a picture: 8 x 8 grey, one bit per pixel brighter than the mean. Scaled copies of one picture
// differ in a few bits at most, so callers can drop the same picture fetched in two sizes.
static unsigned long long averageHash(IWICImagingFactory* factory, IWICBitmapSource* source) {
  static const GUID formatGray = {0x6fddc32c, 0x4e03, 0x4bfe, {0xb1, 0x85, 0x3d, 0x77, 0x76, 0x8d, 0xc9, 0x08}};
  unsigned long long hash = 0;
  IWICBitmapScaler* small = nullptr;
  IWICFormatConverter* grey = nullptr;
  BYTE px[64];
  if (SUCCEEDED(factory->CreateBitmapScaler(&small)) &&
      SUCCEEDED(small->Initialize(source, 8, 8, WICBitmapInterpolationModeFant)) &&
      SUCCEEDED(factory->CreateFormatConverter(&grey)) &&
      SUCCEEDED(grey->Initialize(small, formatGray, WICBitmapDitherTypeNone, nullptr, 0.0, WICBitmapPaletteTypeCustom)) &&
      SUCCEEDED(grey->CopyPixels(nullptr, 8, 64, px))) {
    unsigned sum = 0;
    for (int i = 0; i < 64; i++) sum += px[i];
    for (int i = 0; i < 64; i++) if (px[i] * 64u > sum) hash |= 1ull << i;
  }
  if (grey) grey->Release();
  if (small) small->Release();
  return hash;
}

// Decodes an image file's bytes (WIC: JPEG, PNG, GIF, BMP, ...) into BGRA pixels, scaled down to at most `maxW` wide.
// Any thread (one WIC factory per thread, no dialog needed), so programs can decode on their download threads and
// only upload on the UI thread (br_texture_from_pixels). Returns the pixels (malloc, free with br_pixels_free) or
// nullptr when the bytes are not a readable image; `outHash` = averageHash of the picture.
unsigned char* br_decode_image(const unsigned char* data, int len, int maxW, int* outW, int* outH,
                               unsigned long long* outHash) {
  static const GUID clsidWic = {0xcacaf262, 0x9370, 0x4615, {0xa1, 0x3b, 0x9f, 0x55, 0x39, 0xda, 0x4c, 0x0a}};
  static const GUID iidWic = {0xec5ec8a9, 0xc395, 0x4314, {0x9c, 0x77, 0x54, 0xd7, 0xa9, 0x35, 0xff, 0x70}};
  static const GUID formatBgra = {0x6fddc324, 0x4e03, 0x4bfe, {0xb1, 0x85, 0x3d, 0x77, 0x76, 0x8d, 0xc9, 0x0f}};
  static thread_local IWICImagingFactory* factory = nullptr;
  if (!data || len < 16) return nullptr;
  if (!factory) {
    CoInitializeEx(nullptr, COINIT_MULTITHREADED);   // S_FALSE / RPC_E_CHANGED_MODE: COM is already up, fine
    if (FAILED(CoCreateInstance(clsidWic, nullptr, CLSCTX_INPROC_SERVER, iidWic, (void**)&factory))) return nullptr;
  }
  unsigned char* result = nullptr;
  IWICStream* stream = nullptr;
  IWICBitmapDecoder* decoder = nullptr;
  IWICBitmapFrameDecode* frame = nullptr;
  IWICBitmapScaler* scaler = nullptr;
  IWICFormatConverter* converter = nullptr;
  UINT w = 0, h = 0;
  do {
    if (FAILED(factory->CreateStream(&stream)) || FAILED(stream->InitializeFromMemory((BYTE*)data, (DWORD)len))) break;
    if (FAILED(factory->CreateDecoderFromStream(stream, nullptr, WICDecodeMetadataCacheOnDemand, &decoder))) break;
    if (FAILED(decoder->GetFrame(0, &frame)) || FAILED(frame->GetSize(&w, &h)) || w == 0 || h == 0) break;
    if ((unsigned long long)w * h > 60000000ull) break;
    IWICBitmapSource* source = frame;
    if (maxW > 0 && w > (UINT)maxW) {
      UINT nh = (UINT)((double)h * maxW / w); if (nh == 0) nh = 1;
      if (FAILED(factory->CreateBitmapScaler(&scaler)) ||
          FAILED(scaler->Initialize(frame, (UINT)maxW, nh, WICBitmapInterpolationModeFant))) break;
      source = scaler; w = (UINT)maxW; h = nh;
    }
    if (FAILED(factory->CreateFormatConverter(&converter)) ||
        FAILED(converter->Initialize(source, formatBgra, WICBitmapDitherTypeNone, nullptr, 0.0, WICBitmapPaletteTypeCustom))) break;
    unsigned char* pixels = (unsigned char*)malloc((size_t)w * h * 4);
    if (!pixels) break;
    if (FAILED(converter->CopyPixels(nullptr, w * 4, w * h * 4, pixels))) { free(pixels); break; }
    result = pixels;
    *outW = (int)w; *outH = (int)h;
    *outHash = averageHash(factory, frame);
  } while (false);
  if (converter) converter->Release();
  if (scaler) scaler->Release();
  if (frame) frame->Release();
  if (decoder) decoder->Release();
  if (stream) stream->Release();
  return result;
}

void br_pixels_free(unsigned char* pixels) { free(pixels); }

// A texture of the dialog whose frame is being built (call between begin and end, e.g. in the draw proc) from
// `w` x `h` BGRA pixels; nullptr on failure.
void* br_texture_from_pixels(const unsigned char* pixels, int w, int h) {
  if (!g_current || !pixels || w <= 0 || h <= 0) return nullptr;
  D3D11_TEXTURE2D_DESC desc = {};
  desc.Width = (UINT)w; desc.Height = (UINT)h; desc.MipLevels = 1; desc.ArraySize = 1;
  desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM; desc.SampleDesc.Count = 1;
  desc.Usage = D3D11_USAGE_DEFAULT; desc.BindFlags = D3D11_BIND_SHADER_RESOURCE;
  D3D11_SUBRESOURCE_DATA init = {};
  init.pSysMem = pixels; init.SysMemPitch = (UINT)w * 4;
  ID3D11Texture2D* texture = nullptr;
  if (FAILED(g_current->dev->CreateTexture2D(&desc, &init, &texture))) return nullptr;
  ID3D11ShaderResourceView* view = nullptr;
  D3D11_SHADER_RESOURCE_VIEW_DESC viewDesc = {};
  viewDesc.Format = desc.Format; viewDesc.ViewDimension = D3D11_SRV_DIMENSION_TEXTURE2D; viewDesc.Texture2D.MipLevels = 1;
  HRESULT made = g_current->dev->CreateShaderResourceView(texture, &viewDesc, &view);
  texture->Release();   // the view keeps the texture alive
  return SUCCEEDED(made) ? view : nullptr;
}

void br_texture_free(void* texture) { if (texture) ((ID3D11ShaderResourceView*)texture)->Release(); }

// The texture at the cursor, drawn `w` x `h` pixels, with rounded corners like the cards.
void br_image(void* texture, float w, float h) {
  ImVec2 p = ImGui::GetCursorScreenPos();
  ImGui::Dummy(ImVec2(w, h));
  ImGui::GetWindowDrawList()->AddImageRounded((ImTextureID)(uintptr_t)texture, p, ImVec2(p.x + w, p.y + h),
                                              ImVec2(0, 0), ImVec2(1, 1), IM_COL32_WHITE, 8.0f);
}

// ---- typography: other fonts, body text with line spacing ----

// A font file for this dialog, loaded on first use (the 1.92 atlas grows at any time with RendererHasTextures);
// nullptr when the file is missing. Glyphs the font lacks fall back to nothing (shown as '?').
void* br_font(const char* path) {
  if (!g_current || !path || !*path) return nullptr;
  auto known = g_current->fonts.find(path);
  if (known != g_current->fonts.end()) return known->second;
  ImFont* font = fileExists(path) ? ImGui::GetIO().Fonts->AddFontFromFileTTF(path, g_current->sizeNormal) : nullptr;
  g_current->fonts[path] = font;
  return font;
}

// Body text in `font` (nullptr = the normal font) at `size` pixels, wrapped at `wrap` pixels, each line `spacing`
// times the font size high (1 = as tight as ImGui sets it). "\n" ends a line, an empty line is a blank line.
void br_text_flow(const char* s, float wrap, void* font, float size, float spacing, int muted) {
  ImFont* f = font ? (ImFont*)font : g_current->fontNormal;
  ImGui::PushFont(f, size);
  ImU32 color = ImGui::GetColorU32(muted ? ImGuiCol_TextDisabled : ImGuiCol_Text);
  ImDrawList* draw = ImGui::GetWindowDrawList();
  float lineH = size * (spacing < 1.0f ? 1.0f : spacing);
  float lift = (lineH - size) * 0.5f;
  ImVec2 origin = ImGui::GetCursorScreenPos();
  float clipTop = draw->GetClipRectMin().y, clipBottom = draw->GetClipRectMax().y;
  const char* end = s + strlen(s);
  const char* p = s;
  float y = 0;
  while (p < end) {
    const char* lineEnd = (const char*)memchr(p, '\n', end - p);
    if (!lineEnd) lineEnd = end;
    if (lineEnd == p) y += lineH;   // empty line
    const char* q = p;
    while (q < lineEnd) {
      const char* cut = f->CalcWordWrapPosition(size, q, lineEnd, wrap);
      if (cut <= q) { cut = q + 1; while (cut < lineEnd && (*cut & 0xC0) == 0x80) cut++; }   // never stall on one glyph
      float top = origin.y + y;
      if (top + lineH >= clipTop && top <= clipBottom)   // lines out of view are measured, not drawn
        draw->AddText(f, size, ImVec2(origin.x, top + lift), color, q, cut);
      y += lineH;
      q = cut;
      while (q < lineEnd && *q == ' ') q++;
    }
    p = lineEnd + 1;
  }
  ImGui::Dummy(ImVec2(wrap, y));
  ImGui::PopFont();
}

// Height of br_text_flow for the same arguments (rows of different height in a list).
float br_text_flow_height(const char* s, float wrap, void* font, float size, float spacing) {
  ImFont* f = font ? (ImFont*)font : g_current->fontNormal;
  float lineH = size * (spacing < 1.0f ? 1.0f : spacing);
  const char* end = s + strlen(s);
  const char* p = s;
  float y = 0;
  while (p < end) {
    const char* lineEnd = (const char*)memchr(p, '\n', end - p);
    if (!lineEnd) lineEnd = end;
    if (lineEnd == p) y += lineH;
    const char* q = p;
    while (q < lineEnd) {
      const char* cut = f->CalcWordWrapPosition(size, q, lineEnd, wrap);
      if (cut <= q) { cut = q + 1; while (cut < lineEnd && (*cut & 0xC0) == 0x80) cut++; }
      y += lineH;
      q = cut;
      while (q < lineEnd && *q == ' ') q++;
    }
    p = lineEnd + 1;
  }
  return y;
}

// The texture filling `w` x `h` at the cursor, cropped around its centre to that shape (thumbnails), rounded corners.
void br_image_cover(void* texture, float w, float h, float texW, float texH) {
  ImVec2 p = ImGui::GetCursorScreenPos();
  ImGui::Dummy(ImVec2(w, h));
  ImVec2 uv0(0, 0), uv1(1, 1);
  if (texW > 0 && texH > 0) {
    float boxAspect = w / h, picAspect = texW / texH;
    if (picAspect > boxAspect) { float keep = boxAspect / picAspect; uv0.x = (1 - keep) * 0.5f; uv1.x = 1 - uv0.x; }
    else { float keep = picAspect / boxAspect; uv0.y = (1 - keep) * 0.5f; uv1.y = 1 - uv0.y; }
  }
  ImGui::GetWindowDrawList()->AddImageRounded((ImTextureID)(uintptr_t)texture, p, ImVec2(p.x + w, p.y + h), uv0, uv1,
                                              IM_COL32_WHITE, 6.0f);
}

// The last item is (partly) inside the visible part of its list.
int br_item_visible() { return ImGui::IsItemVisible(); }

}  // extern "C"
