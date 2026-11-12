// Myzel-Reader (Wayland): the Qt side of the Direct2D/DirectWrite/Win32 stand-ins in this folder (d2d.nim, dwrite.nim,
// com.nim, window.nim, glass.nim). The program's own loop stays as on Windows (pump events, animate, draw, present):
// it draws with QPainter into a backbuffer image, `present` copies that onto the window. The window is frameless and
// translucent like the Windows one (own title bar, rounded corners, KWin's blur behind it as the glass); dragging the
// title bar and the borders hands move / resize to the compositor. Events are queued here and taken by window.nim.
#pragma once
#include <QApplication>
#include <QClipboard>
#include <QCloseEvent>
#include <QDesktopServices>
#include <QElapsedTimer>
#include <QFont>
#include <QFontDatabase>
#include <QGuiApplication>
#include <QImage>
#include <QKeyEvent>
#include <QMessageBox>
#include <QMouseEvent>
#include <QPainter>
#include <QPainterPath>
#include <QRadialGradient>
#include <QStaticText>
#include <QTextLayout>
#include <QUrl>
#include <QWheelEvent>
#include <QWidget>
#include <QWindow>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <deque>
#include <vector>
#ifndef QK_NO_KF6
#include <KWindowEffects>
#endif

namespace mq {

// ---------------------------------------------------------------- handles ("COM objects")
struct Obj { virtual ~Obj() {} };
struct Font : Obj { QFont font; };
struct Layout : Obj { QTextLayout layout; double w = 0, h = 0; };
struct Path : Obj { QPainterPath path; };
struct Image : Obj { QImage image; };
inline void release(void *handle) { delete (Obj *)handle; }

// ---------------------------------------------------------------- the window
const double TitleBarDip = 32, CaptionButtonDip = 46, ResizeBorderDip = 6, CornerRadiusDip = 12;

struct Event { int kind, x, y, key, ctrl, shift, buttons; double delta; QString text; };
enum { EvMove = 1, EvPress, EvRelease, EvWheel, EvKey, EvResize, EvClose };

// The loop's pace: 60 frames a second while something is being done, 30 when the window only breathes.
inline qint64 &lastInput() { static qint64 at = 0; return at; }
inline QElapsedTimer &uptime() { static QElapsedTimer t; if (!t.isValid()) t.start(); return t; }
inline void noteInput() { lastInput() = uptime().elapsed(); }
inline int frameMs() { return uptime().elapsed() - lastInput() < 2000 ? 16 : 33; }

class Window;
inline Window *&window() { static Window *w = nullptr; return w; }
inline std::deque<Event> &events() { static std::deque<Event> q; return q; }
inline QImage *&backbuffer() { static QImage *b = nullptr; return b; }
inline bool &blurOn() { static bool on = false; return on; }
inline bool setBlur(bool on);

class Window : public QWidget {
 public:
  bool closing = false;
  Window() {
    setWindowFlag(Qt::FramelessWindowHint, true);
    setAttribute(Qt::WA_TranslucentBackground, true);
    setAttribute(Qt::WA_OpaquePaintEvent, false);
    setMouseTracking(true);
    setFocusPolicy(Qt::StrongFocus);
    setMinimumSize(640, 400);
  }

  Qt::Edges edgesAt(QPointF p) const {
    Qt::Edges edges;
    if (isMaximized() || isFullScreen()) return edges;
    if (p.x() < ResizeBorderDip) edges |= Qt::LeftEdge;
    if (p.x() >= width() - ResizeBorderDip) edges |= Qt::RightEdge;
    if (p.y() < ResizeBorderDip) edges |= Qt::TopEdge;
    if (p.y() >= height() - ResizeBorderDip) edges |= Qt::BottomEdge;
    return edges;
  }
  bool onCaption(QPointF p) const { return p.y() < TitleBarDip && p.x() < width() - 3 * CaptionButtonDip; }

  void push(int kind, QPointF p, Qt::KeyboardModifiers mods, Qt::MouseButtons buttons = {}) {
    noteInput();
    events().push_back(Event{kind, int(std::lround(p.x())), int(std::lround(p.y())), 0, bool(mods & Qt::ControlModifier),
                             bool(mods & Qt::ShiftModifier), int(buttons), 0, QString()});
  }

 protected:
  void paintEvent(QPaintEvent *) override {
    QPainter p(this);
    p.setCompositionMode(QPainter::CompositionMode_Source);
    if (!isMaximized() && !isFullScreen()) {   // rounded window corners (Windows: a window region)
      p.setRenderHint(QPainter::Antialiasing, true);
      QPainterPath clip;
      clip.addRoundedRect(QRectF(rect()), CornerRadiusDip, CornerRadiusDip);
      p.fillRect(rect(), Qt::transparent);
      p.setClipPath(clip);
    }
    if (backbuffer()) p.drawImage(QRectF(rect()), *backbuffer());
    else p.fillRect(rect(), QColor(20, 23, 15));
  }
  void resizeEvent(QResizeEvent *) override {
    push(EvResize, QPointF(), {});
    if (blurOn()) setBlur(true);   // the blur region follows the window's shape
  }
  void mouseMoveEvent(QMouseEvent *e) override {
    Qt::Edges edges = edgesAt(e->position());
    Qt::CursorShape shape = Qt::ArrowCursor;
    if ((edges & Qt::LeftEdge && edges & Qt::TopEdge) || (edges & Qt::RightEdge && edges & Qt::BottomEdge)) shape = Qt::SizeFDiagCursor;
    else if ((edges & Qt::RightEdge && edges & Qt::TopEdge) || (edges & Qt::LeftEdge && edges & Qt::BottomEdge)) shape = Qt::SizeBDiagCursor;
    else if (edges & (Qt::LeftEdge | Qt::RightEdge)) shape = Qt::SizeHorCursor;
    else if (edges & (Qt::TopEdge | Qt::BottomEdge)) shape = Qt::SizeVerCursor;
    else if (e->buttons() & Qt::LeftButton) shape = Qt::SizeAllCursor;
    if (cursor().shape() != shape) setCursor(shape);
    push(EvMove, e->position(), e->modifiers(), e->buttons());
  }
  void mousePressEvent(QMouseEvent *e) override {
    if (e->button() != Qt::LeftButton) return;
    Qt::Edges edges = edgesAt(e->position());
    if (edges && windowHandle()) { windowHandle()->startSystemResize(edges); return; }   // Windows: HT* borders
    if (onCaption(e->position()) && windowHandle()) { windowHandle()->startSystemMove(); return; }   // HTCAPTION
    push(EvPress, e->position(), e->modifiers());
  }
  void mouseDoubleClickEvent(QMouseEvent *e) override {
    if (e->button() != Qt::LeftButton) return;
    if (onCaption(e->position())) { if (isMaximized()) showNormal(); else showMaximized(); return; }
    push(EvPress, e->position(), e->modifiers());
  }
  void mouseReleaseEvent(QMouseEvent *e) override {
    if (e->button() == Qt::LeftButton) push(EvRelease, e->position(), e->modifiers());
  }
  void wheelEvent(QWheelEvent *e) override {
    Event ev{EvWheel, int(std::lround(e->position().x())), int(std::lround(e->position().y())), 0,
             bool(e->modifiers() & Qt::ControlModifier), false, 0, e->angleDelta().y() / 120.0, QString()};
    if (ev.delta != 0) { events().push_back(ev); noteInput(); }
  }
  void keyPressEvent(QKeyEvent *e) override {
    noteInput();
    events().push_back(Event{EvKey, 0, 0, e->key(), bool(e->modifiers() & Qt::ControlModifier),
                             bool(e->modifiers() & Qt::ShiftModifier), 0, 0, e->text()});
  }
  void closeEvent(QCloseEvent *e) override { closing = true; push(EvClose, QPointF(), {}); e->accept(); }
};

inline void createWindow(const char *title, int width, int height) {
  if (!QApplication::instance()) {
    static int argc = 1;
    static char name[] = "myzel";
    static char *argv[] = {name, nullptr};
    new QApplication(argc, argv);
    QGuiApplication::setDesktopFileName(QStringLiteral("de.latz.myzel"));   // Wayland app id: taskbar entry, icon
    QCoreApplication::setApplicationName(QStringLiteral("myzel"));
    QGuiApplication::setApplicationDisplayName(QStringLiteral("Myzel-Reader"));
    QGuiApplication::setWindowIcon(QIcon::fromTheme(QStringLiteral("de.latz.myzel")));
  }
  window() = new Window();
  window()->setWindowTitle(QString::fromUtf8(title));
  window()->resize(width, height);
  window()->show();
}

inline void processEvents() { QCoreApplication::processEvents(QEventLoop::AllEvents); }
inline bool nextEvent(Event *out) {
  if (events().empty()) return false;
  *out = events().front();
  events().pop_front();
  return true;
}
inline int eventKind(Event *e) { return e->kind; }
inline char *eventText(Event *e) { return strdup(e->text.toUtf8().constData()); }

inline double logicalWidth() { return window() ? window()->width() : 1; }
inline double logicalHeight() { return window() ? window()->height() : 1; }
inline double pixelRatio() { return window() ? window()->devicePixelRatioF() : 1; }
inline bool isMaximized() { return window() && window()->isMaximized(); }
inline bool isMinimized() { return window() && window()->isMinimized(); }
inline void minimize() { if (window()) window()->showMinimized(); }
inline void toggleMaximize() { if (window()) { if (window()->isMaximized()) window()->showNormal(); else window()->showMaximized(); } }
inline void close() { if (window()) window()->close(); }
inline bool ctrlDown() { return QGuiApplication::queryKeyboardModifiers() & Qt::ControlModifier; }
inline char *clipboardText() { return strdup(QGuiApplication::clipboard()->text().left(4096).toUtf8().constData()); }
inline void openUrl(const char *url) { QDesktopServices::openUrl(QUrl(QString::fromUtf8(url))); }

inline void errorBox(const char *text) {
  if (QApplication::instance()) QMessageBox::critical(nullptr, QStringLiteral("Myzel-Reader"), QString::fromUtf8(text));
  else fprintf(stderr, "%s\n", text);
}

// KWin's blur behind the window in its rounded shape (the Windows version's frosted glass).
inline bool setBlur(bool on) {
  blurOn() = on;
#ifndef QK_NO_KF6
  if (!window() || !window()->windowHandle()) return false;
  QPainterPath path;
  double radius = window()->isMaximized() ? 0 : CornerRadiusDip;
  path.addRoundedRect(QRectF(0, 0, window()->width(), window()->height()), radius, radius);
  KWindowEffects::enableBlurBehind(window()->windowHandle(), on, QRegion(path.toFillPolygon().toPolygon()));
  return true;
#else
  (void)on;
  return false;
#endif
}

// ---------------------------------------------------------------- drawing
struct Gfx {
  QImage *target = nullptr;     // the backbuffer or an offscreen image
  QPainter *painter = nullptr;
  QColor color = Qt::white;
  QTransform transform;
  std::vector<QGradientStops> glow;
  bool spriteMode = false;      // the world transform is switched off for the dot sprites (restored by flushDots)
  QHash<quint64, QImage> sprites;
};
inline Gfx &gfx() { static Gfx g; return g; }
inline void flushDots();

inline QColor rgba(double r, double g, double b, double a) {
  QColor c;
  c.setRgbF(float(std::clamp(r, 0.0, 1.0)), float(std::clamp(g, 0.0, 1.0)), float(std::clamp(b, 0.0, 1.0)),
            float(std::clamp(a, 0.0, 1.0)));
  return c;
}

// The backbuffer in physical pixels; painters on it work in DIPs (device pixel ratio).
inline void resizeBackbuffer(int widthPx, int heightPx, double ratio) {
  delete backbuffer();
  backbuffer() = new QImage(std::max(widthPx, 1), std::max(heightPx, 1), QImage::Format_ARGB32_Premultiplied);
  backbuffer()->setDevicePixelRatio(ratio);
  backbuffer()->fill(Qt::transparent);
}

inline void begin(QImage *image) {
  Gfx &g = gfx();
  delete g.painter;
  g.target = image;
  g.painter = new QPainter(image);
  g.painter->setRenderHint(QPainter::Antialiasing, true);
  g.painter->setRenderHint(QPainter::TextAntialiasing, true);
  g.painter->setRenderHint(QPainter::SmoothPixmapTransform, true);
  g.transform = QTransform();
}
inline void beginDraw() { if (backbuffer()) begin(backbuffer()); }
inline void endDraw() { flushDots(); Gfx &g = gfx(); delete g.painter; g.painter = nullptr; g.target = nullptr; }
inline bool drawing() { return gfx().painter != nullptr; }

// tests: $MYZEL_SCREENSHOT=<file.png> saves a frame after $MYZEL_SCREENSHOT_MS (default 8000) and closes the window
inline void screenshotCheck() {
  static QElapsedTimer clock;
  static bool done = false;
  const char *path = getenv("MYZEL_SCREENSHOT");
  if (!path || done || !backbuffer()) return;
  if (!clock.isValid()) clock.start();
  const char *ms = getenv("MYZEL_SCREENSHOT_MS");
  if (clock.elapsed() < (ms ? atoi(ms) : 8000)) return;
  done = true;
  backbuffer()->save(QString::fromUtf8(path));
  if (window()) window()->close();
}

inline void present() {
  if (window()) window()->repaint();
  screenshotCheck();
}

inline void clear(double r, double g, double b, double a) {
  flushDots();
  QPainter *p = gfx().painter;
  if (!p) return;
  p->save();
  p->resetTransform();
  p->setCompositionMode(QPainter::CompositionMode_Source);
  p->fillRect(QRectF(0, 0, p->device()->width() * 2.0, p->device()->height() * 2.0), rgba(r, g, b, a));
  p->restore();
}

inline void setColor(double r, double g, double b, double a) { gfx().color = rgba(r, g, b, a); }
inline void setTransform(double m11, double m12, double m21, double m22, double dx, double dy) {
  flushDots();
  gfx().transform = QTransform(m11, m12, m21, m22, dx, dy);
  if (gfx().painter) gfx().painter->setWorldTransform(gfx().transform);
}

inline void fillRect(double l, double t, double r, double b) {
  flushDots();
  if (gfx().painter) gfx().painter->fillRect(QRectF(l, t, r - l, b - t), gfx().color);
}
inline void flushDots() {
  Gfx &g = gfx();
  if (!g.spriteMode || !g.painter) { g.spriteMode = false; return; }
  g.painter->setWorldTransform(g.transform);
  g.spriteMode = false;
}

// Small filled circles (the nodes, 1500 and more a frame) as pre-rendered sprites: rasterising every circle with
// antialiasing would cost most of the frame. One sprite per colour (5 bits a channel) and radius (quarter pixels),
// drawn at whole device pixels; large or squeezed ellipses are drawn directly.
inline void fillEllipse(double x, double y, double rx, double ry) {
  Gfx &g = gfx();
  QPainter *p = g.painter;
  if (!p) return;
  double scale = std::sqrt(std::abs(g.transform.determinant()));
  double radius = rx * scale;
  if (std::abs(rx - ry) > 1e-3 || radius > 24 || radius <= 0 || g.transform.isRotating()) {
    flushDots();
    p->setPen(Qt::NoPen);
    p->setBrush(g.color);
    p->drawEllipse(QPointF(x, y), rx, ry);
    return;
  }
  QPointF center = g.transform.map(QPointF(x, y));
  int quarter = std::max(1, int(std::lround(radius * 4)));
  QRgb rgba = g.color.rgba();
  quint64 key = (quint64(quarter) << 32) | (quint64(qRed(rgba) >> 3) << 15) | (quint64(qGreen(rgba) >> 3) << 10) |
                (quint64(qBlue(rgba) >> 3) << 5) | quint64(qAlpha(rgba) >> 3);
  auto it = g.sprites.find(key);
  if (it == g.sprites.end()) {
    if (g.sprites.size() > 3000) g.sprites.clear();
    double ratio = g.target ? g.target->devicePixelRatio() : 1.0;
    double r = quarter / 4.0;
    int side = int(std::ceil((2 * r + 2) * ratio));
    QImage sprite(side, side, QImage::Format_ARGB32_Premultiplied);
    sprite.fill(Qt::transparent);
    sprite.setDevicePixelRatio(ratio);
    QPainter sp(&sprite);
    sp.setRenderHint(QPainter::Antialiasing, true);
    sp.setPen(Qt::NoPen);
    sp.setBrush(g.color);
    sp.drawEllipse(QPointF(side / ratio / 2, side / ratio / 2), r, r);
    sp.end();
    it = g.sprites.insert(key, sprite);
  }
  if (!g.spriteMode) {
    p->setWorldTransform(QTransform());
    g.spriteMode = true;
  }
  double half = it->width() / it->devicePixelRatio() / 2;
  double ratio = it->devicePixelRatio();
  // whole device pixels: an unscaled, aligned blit (no filtering)
  p->drawImage(QPointF(std::round((center.x() - half) * ratio) / ratio, std::round((center.y() - half) * ratio) / ratio), *it);
}

inline void strokeRect(double l, double t, double r, double b, double width) {
  flushDots();
  QPainter *p = gfx().painter;
  if (!p) return;
  p->setPen(QPen(gfx().color, width, Qt::SolidLine, Qt::FlatCap, Qt::MiterJoin));
  p->setBrush(Qt::NoBrush);
  p->drawRect(QRectF(l, t, r - l, b - t));
}

// ---------------------------------------------------------------- text (DirectWrite stand-in)
inline void *textFormat(const char *family, double size, int weight) {
  auto *font = new Font();
  QString name = QString::fromUtf8(family);
  double scale = 1.0;
  if (!QFontDatabase::hasFamily(name)) {   // usually "Segoe UI": its stand-ins run wider, the layouts are made for it
    scale = 0.92;
    name = QStringLiteral("Sans Serif");
    for (const char *candidate : {"Noto Sans", "Cantarell", "Inter", "DejaVu Sans", "Liberation Sans"})
      if (QFontDatabase::hasFamily(QString::fromLatin1(candidate))) { name = QString::fromLatin1(candidate); break; }
  }
  font->font = QFont(name);
  font->font.setPointSizeF(size * scale * 72.0 / 96.0);   // DIPs; Qt's logical DPI is 96
  font->font.setWeight(weight >= 600 ? QFont::DemiBold : QFont::Normal);
  return font;
}

// Word-wrapped into maxWidth (as IDWriteTextLayout); the height is not a limit (DirectWrite draws past it too).
inline void *textLayout(const char *text, int len, void *format, double maxWidth) {
  auto *layout = new Layout();
  layout->layout.setText(QString::fromUtf8(text, len));
  layout->layout.setFont(((Font *)format)->font);
  QTextOption option;
  option.setWrapMode(QTextOption::WrapAtWordBoundaryOrAnywhere);
  layout->layout.setTextOption(option);
  layout->layout.setCacheEnabled(true);
  layout->layout.beginLayout();
  double y = 0;
  while (true) {
    QTextLine line = layout->layout.createLine();
    if (!line.isValid()) break;
    line.setLineWidth(maxWidth);
    line.setPosition(QPointF(0, y));
    y += line.height();
    layout->w = std::max(layout->w, line.naturalTextWidth());
  }
  layout->layout.endLayout();
  layout->h = y;
  return layout;
}
inline double layoutWidth(void *layout) { return ((Layout *)layout)->w; }
inline double layoutHeight(void *layout) { return ((Layout *)layout)->h; }

inline void drawLayout(double x, double y, void *layout) {
  flushDots();
  QPainter *p = gfx().painter;
  if (!p) return;
  p->setPen(gfx().color);
  ((Layout *)layout)->layout.draw(p, QPointF(x, y));
}

// Uncached in Direct2D (HUD, help, status); here prepared once per text, font and width (QStaticText wraps too).
inline void drawText(const char *text, int len, void *format, double l, double t, double r, double b) {
  flushDots();
  QPainter *p = gfx().painter;
  if (!p) return;
  static QHash<QString, QStaticText> cache;
  QFont &font = ((Font *)format)->font;
  double width = std::max(r - l, 1.0);
  QString content = QString::fromUtf8(text, len);
  QString key = QString::number(quintptr(format)) + QLatin1Char('|') + QString::number(int(width)) + QLatin1Char('|') + content;
  auto it = cache.find(key);
  if (it == cache.end()) {
    if (cache.size() > 400) cache.clear();
    QStaticText prepared(content);
    prepared.setTextFormat(Qt::PlainText);
    prepared.setTextWidth(width);
    prepared.setPerformanceHint(QStaticText::AggressiveCaching);
    prepared.prepare(QTransform(), font);
    it = cache.insert(key, prepared);
  }
  p->setFont(font);
  p->setPen(gfx().color);
  p->drawStaticText(QPointF(l, t), *it);
}


// ---------------------------------------------------------------- paths, glow, clips, offscreen images
inline void *newPath() { return new Path(); }
inline void moveTo(void *path, double x, double y) { ((Path *)path)->path.moveTo(x, y); }
inline void cubicTo(void *path, double c1x, double c1y, double c2x, double c2y, double x, double y) {
  ((Path *)path)->path.cubicTo(c1x, c1y, c2x, c2y, x, y);
}
inline void strokePath(void *path, double width) {
  flushDots();
  QPainter *p = gfx().painter;
  if (!p || !path) return;
  p->strokePath(((Path *)path)->path, QPen(gfx().color, width, Qt::SolidLine, Qt::FlatCap, Qt::MiterJoin));
}

inline void addGlowStops(const double *rgbaStops, int n) {   // 4 numbers per colour at positions 0, .30, .65, 1
  static const double at[] = {0.0, 0.30, 0.65, 1.0};
  QGradientStops stops;
  for (int i = 0; i < n && i < 4; i++)
    stops.append({at[i], rgba(rgbaStops[4 * i], rgbaStops[4 * i + 1], rgbaStops[4 * i + 2], rgbaStops[4 * i + 3])});
  gfx().glow.push_back(stops);
}
// The glow of a fruit body: its radial gradient rendered once per hue bucket, drawn scaled (a gradient rasterised
// per frame for every fruit body costs several milliseconds).
inline void fillGlow(int bucket, double cx, double cy, double radius, double opacity) {
  flushDots();
  QPainter *p = gfx().painter;
  Gfx &g = gfx();
  if (!p || g.glow.empty() || radius <= 0) return;
  static std::vector<QImage> images;
  if (images.size() != g.glow.size()) {
    images.clear();
    const int side = 160;
    for (auto &stops : g.glow) {
      QImage image(side, side, QImage::Format_ARGB32_Premultiplied);
      image.fill(Qt::transparent);
      QPainter ip(&image);
      ip.setRenderHint(QPainter::Antialiasing, true);
      QRadialGradient gradient(QPointF(side / 2.0, side / 2.0), side / 2.0);
      gradient.setStops(stops);
      ip.setPen(Qt::NoPen);
      ip.setBrush(gradient);
      ip.drawEllipse(QPointF(side / 2.0, side / 2.0), side / 2.0, side / 2.0);
      ip.end();
      images.push_back(image);
    }
  }
  p->setOpacity(std::clamp(opacity, 0.0, 1.0));
  p->drawImage(QRectF(cx - radius, cy - radius, 2 * radius, 2 * radius), images[bucket % images.size()]);
  p->setOpacity(1.0);
}

// D2D's axis-aligned clips: save / restore, but the transform set inside stays in effect afterwards (as in D2D).
inline void pushClip(double l, double t, double r, double b) {
  flushDots();
  QPainter *p = gfx().painter;
  if (!p) return;
  p->save();
  p->setClipRect(QRectF(l, t, r - l, b - t), Qt::IntersectClip);
}
inline void popClip() {
  flushDots();
  QPainter *p = gfx().painter;
  if (!p) return;
  p->restore();
  p->setWorldTransform(gfx().transform);
}

inline void *createOffscreen() {
  auto *image = new Image();
  QImage *back = backbuffer();
  image->image = QImage(back ? back->width() : 1, back ? back->height() : 1, QImage::Format_ARGB32_Premultiplied);
  image->image.setDevicePixelRatio(back ? back->devicePixelRatio() : 1);
  image->image.fill(Qt::transparent);
  return image;
}
inline void beginOffscreen(void *image) { begin(&((Image *)image)->image); }
inline void drawOffscreen(void *image, double width, double height) {
  flushDots();
  QPainter *p = gfx().painter;
  if (!p || !image) return;
  p->drawImage(QRectF(0, 0, width, height), ((Image *)image)->image);
}

}  // namespace mq
