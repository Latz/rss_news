// Thin extern "C" layer over Dear ImGui (Win32 + DirectX 11 backends) for the glass dialogs (glassui).
// One Bridge per dialog window: its own ImGui context, own backends, drawing into the window's
// DirectComposition swapchain (created in Nim by wingpu). All widget functions act on the
// *current* context, selected by br_begin.
#include <string>
#include "imgui.h"
#include "imgui_impl_win32.h"
#include "imgui_impl_dx11.h"
#include <d3d11.h>
#include <dxgi1_2.h>
#include <string.h>
#include <math.h>

extern IMGUI_IMPL_API LRESULT ImGui_ImplWin32_WndProcHandler(HWND hWnd, UINT msg, WPARAM wParam, LPARAM lParam);

namespace {

struct Bridge {
  ImGuiContext* ctx = nullptr;
  ID3D11Device* dev = nullptr;
  ID3D11DeviceContext* devCtx = nullptr;
  IDXGISwapChain1* sc = nullptr;
  HWND hwnd = nullptr;
  ImFont* fontNormal = nullptr;
  ImFont* fontSmall = nullptr;
  float sizeNormal = 0, sizeSmall = 0;
  float tint[4] = {0.08f, 0.09f, 0.12f, 0.74f};   // premultiplied in br_end
  bool dark = true;
  int width = 0, height = 0;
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

long long br_wndproc(void* handle, void* hwnd, unsigned msg, unsigned long long w, long long l) {
  Bridge* b = (Bridge*)handle;
  if (!b) return 0;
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
  ImVec4 rim(k, k, k, 0.55f);   // edges of fields, buttons and checkboxes: at least 3:1 against the surface (WCAG 1.4.11)
  s.FrameBorderSize = 1;
  ImVec4* c = s.Colors;
  c[ImGuiCol_Text] = rgb(text);
  c[ImGuiCol_TextDisabled] = rgb(muted);
  c[ImGuiCol_WindowBg] = ImVec4(0, 0, 0, 0);
  c[ImGuiCol_ChildBg] = glass;
  c[ImGuiCol_Border] = rim;
  c[ImGuiCol_PopupBg] = rgb(bg, 0.97f);
  c[ImGuiCol_FrameBg] = ImVec4(1, 1, 1, b->dark ? 0.12f : 0.80f);
  c[ImGuiCol_FrameBgHovered] = glassHover;
  c[ImGuiCol_FrameBgActive] = glassHover;
  c[ImGuiCol_Button] = ImVec4(1, 1, 1, b->dark ? 0.14f : 0.75f);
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
  c[ImGuiCol_ScrollbarGrab] = ImVec4(k, k, k, 0.55f);
  c[ImGuiCol_ScrollbarGrabHovered] = ImVec4(k, k, k, 0.70f);
  c[ImGuiCol_ScrollbarGrabActive] = ImVec4(k, k, k, 0.85f);
  c[ImGuiCol_NavCursor] = ImVec4(0, 0, 0, 0);
  (void)hot;
}

// ---- frame -----------------------------------------------------------------------------------

void br_begin(void* handle, int width, int height) {
  Bridge* b = (Bridge*)handle;
  g_current = b;
  ImGui::SetCurrentContext(b->ctx);
  b->width = width; b->height = height;
  ImGui_ImplDX11_NewFrame();
  ImGui_ImplWin32_NewFrame();
  ImGui::NewFrame();
  ImGui::PushFont(b->fontNormal, b->sizeNormal);
  ImGui::SetNextWindowPos(ImVec2(0, 0));
  ImGui::SetNextWindowSize(ImVec2((float)width, (float)height));
  ImGui::Begin("##root", nullptr, ImGuiWindowFlags_NoDecoration | ImGuiWindowFlags_NoMove | ImGuiWindowFlags_NoSavedSettings |
                                  ImGuiWindowFlags_NoBringToFrontOnFocus | ImGuiWindowFlags_NoNav);
}

// Ends the frame, draws the window rim, renders into the swapchain's back buffer over a premultiplied tint, presents.
void br_end(void* handle, float radius) {
  Bridge* b = (Bridge*)handle;
  ImGui::SetCurrentContext(b->ctx);
  ImGui::End();
  ImGui::PopFont();
  ImDrawList* fg = ImGui::GetForegroundDrawList();
  const float k = b->dark ? 1.0f : 0.0f;
  fg->AddRect(ImVec2(0.5f, 0.5f), ImVec2(b->width - 0.5f, b->height - 0.5f), ImGui::GetColorU32(ImVec4(k, k, k, 0.15f)), radius, 1.0f, 0);   // 1.92.8 swapped thickness and flags
  fg->AddLine(ImVec2(radius, 1.5f), ImVec2(b->width - radius, 1.5f), ImGui::GetColorU32(ImVec4(1, 1, 1, b->dark ? 0.30f : 0.95f)), 1.0f);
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

int br_card_begin(const char* id, float x, float y, float w, float h) {
  ImGui::SetCursorPos(ImVec2(x, y));
  ImGui::PushStyleVar(ImGuiStyleVar_WindowPadding, ImVec2(14, 12));
  ImGui::PushStyleColor(ImGuiCol_Border, ImVec4(g_current->dark ? 1.0f : 0.0f, g_current->dark ? 1.0f : 0.0f, g_current->dark ? 1.0f : 0.0f, 0.22f));   // containers keep a subtle edge
  int open = ImGui::BeginChild(id, ImVec2(w, h), ImGuiChildFlags_Borders, ImGuiWindowFlags_NoScrollbar | ImGuiWindowFlags_NoScrollWithMouse);
  ImGui::PopStyleColor();
  ImGui::PopStyleVar();
  return open;
}
void br_card_end() { ImGui::EndChild(); }

// A scrolling list area in the card look (rows are placed by the caller with br_cursor, child-local).
int br_list_begin(const char* id, float x, float y, float w, float h) {
  ImGui::SetCursorPos(ImVec2(x, y));
  ImGui::PushStyleVar(ImGuiStyleVar_WindowPadding, ImVec2(6, 6));
  ImGui::PushStyleColor(ImGuiCol_Border, ImVec4(g_current->dark ? 1.0f : 0.0f, g_current->dark ? 1.0f : 0.0f, g_current->dark ? 1.0f : 0.0f, 0.35f));
  int open = ImGui::BeginChild(id, ImVec2(w, h), ImGuiChildFlags_Borders, 0);
  ImGui::PopStyleColor();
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
  ImGui::PushStyleColor(ImGuiCol_Text, g_current->dark ? (ok ? ImVec4(0.45f, 0.90f, 0.55f, 1.0f) : ImVec4(1.00f, 0.55f, 0.52f, 1.0f))
                                                 : (ok ? ImVec4(0.04f, 0.42f, 0.12f, 1.0f) : ImVec4(0.70f, 0.08f, 0.08f, 1.0f)));   // >= 4.5:1 on both surfaces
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

// Small grey help text, wrapped to `wrap` pixels (0 = to the end of the line).
void br_help(const char* s, float wrap) {
  ImGui::PushFont(g_current->fontSmall, g_current->sizeSmall);
  ImGui::PushStyleColor(ImGuiCol_Text, ImGui::GetStyleColorVec4(ImGuiCol_TextDisabled));
  ImGui::PushTextWrapPos(wrap > 0 ? ImGui::GetCursorPosX() + wrap : 0.0f);
  ImGui::TextUnformatted(s);
  ImGui::PopTextWrapPos();
  ImGui::PopStyleColor();
  ImGui::PopFont();
}

// Title bar: title on the left, round close button on the right. Returns 1 when the close button was clicked.
int br_title_bar(const char* title) {
  ImGui::SetCursorPos(ImVec2(22, 14));
  ImGui::PushStyleColor(ImGuiCol_Text, ImGui::GetStyleColorVec4(ImGuiCol_Text));
  ImGui::TextUnformatted(title);
  ImGui::PopStyleColor();
  const float size = 28.0f;
  ImGui::SetCursorPos(ImVec2(g_current->width - size - 14, 8));
  ImGui::PushStyleColor(ImGuiCol_Button, ImVec4(0, 0, 0, 0));
  ImGui::PushStyleVar(ImGuiStyleVar_FrameRounding, size / 2);
  ImGui::PushStyleVar(ImGuiStyleVar_FrameBorderSize, 0);   // no ring in the light scheme either
  int clicked = ImGui::Button("x##close", ImVec2(size, size));
  ImGui::PopStyleVar(2);
  ImGui::PopStyleColor();
  return clicked;
}

// ---- inputs ----------------------------------------------------------------------------------

int br_input(const char* id, char* buf, int cap, int password) {
  ImGuiInputTextFlags flags = password ? ImGuiInputTextFlags_Password : 0;
  return ImGui::InputText(id, buf, (size_t)cap, flags);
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

// Scrolls the current scrolling area (list) so that its last item is in view.
void br_scroll_to_end() { ImGui::SetScrollHereY(1.0f); }

// A full-row hit area for list rows (other widgets may be placed over it); returns 1 when clicked.
int br_selectable(const char* id, int selected, float w, float h) {
  return ImGui::Selectable(id, selected != 0, ImGuiSelectableFlags_AllowOverlap, ImVec2(w, h));
}

// A colour swatch (0xRRGGBB) that works as a button; returns 1 when clicked.
int br_color_button(const char* id, int rgb, float w, float h) {
  ImVec4 c(((rgb >> 16) & 0xFF) / 255.0f, ((rgb >> 8) & 0xFF) / 255.0f, (rgb & 0xFF) / 255.0f, 1.0f);
  return ImGui::ColorButton(id, c, ImGuiColorEditFlags_NoTooltip | ImGuiColorEditFlags_NoAlpha, ImVec2(w, h));
}

// Escape closes an open drop-down first; only without one it counts as "cancel the dialog".
int br_escape_pressed() {
  if (ImGui::IsPopupOpen(nullptr, ImGuiPopupFlags_AnyPopupId | ImGuiPopupFlags_AnyPopupLevel)) return 0;
  return ImGui::IsKeyPressed(ImGuiKey_Escape, false) ? 1 : 0;
}

// True while the UI changes by itself (text caret blink, an item being dragged / held): the host keeps drawing.
int br_wants_frames() {
  ImGuiIO& io = ImGui::GetIO();
  return (io.WantTextInput || ImGui::IsAnyItemActive()) ? 1 : 0;
}

}  // extern "C"
