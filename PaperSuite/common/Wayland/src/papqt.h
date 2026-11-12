// PaperSuite (Wayland): the Qt side of the Win32 / Direct2D / DirectWrite stand-ins (gfxqt/*.nim, qtwin.nim).
// Windows are numbered (1, 2, ...); every event goes to one Nim callback with the window's number, so the Nim window
// modules keep the shape of their Win32 window procedures. Keys arrive as Windows virtual-key codes plus the typed text.
// Drawing happens inside paintEvent with a QPainter on the window (a Canvas is bound to its window number).
#pragma once
#include "../../../../common/Linux/qtwayland/src/qtkit.h"
#include <QApplication>
#include <QClipboard>
#include <QCloseEvent>
#include <QDesktopServices>
#include <QEnterEvent>
#include <QFont>
#include <QFontDatabase>
#include <QFontMetricsF>
#include <QGuiApplication>
#include <QHash>
#include <QKeyEvent>
#include <QMap>
#include <QMenu>
#include <QMessageBox>
#include <QMouseEvent>
#include <QPainter>
#include <QPainterPath>
#include <QStaticText>
#include <QStyleHints>
#include <QTextLayout>
#include <QTimer>
#include <QUrl>
#include <QWheelEvent>
#include <QWidget>
#include <QWindow>
#include <cmath>
#include <cstring>
#include <map>

namespace pq {

// ---------------------------------------------------------------- events to Nim
enum Kind { EvPaint = 1, EvResize, EvKey, EvMouseDown, EvMouseDouble, EvMouseUp, EvMouseMove, EvWheel, EvLeave, EvClose,
            EvTimer, EvPost, EvRightUp, EvTheme };
// kind, window, a, b, c (ints), x, y (DIPs / wheel notches), text (UTF-8, may be null)
using EventFn = void (*)(int kind, int win, int a, int b, int c, double x, double y, const char *text);
inline EventFn &eventFn() { static EventFn f = nullptr; return f; }
inline void send(int kind, int win, int a = 0, int b = 0, int c = 0, double x = 0, double y = 0, const char *text = nullptr) {
  if (eventFn()) eventFn()(kind, win, a, b, c, x, y, text);
}

const QEvent::Type PostType = QEvent::Type(QEvent::User + 7);
class PostEvent : public QEvent {
 public:
  unsigned msg;
  explicit PostEvent(unsigned m) : QEvent(PostType), msg(m) {}
};

// Qt::Key -> Windows virtual key (0 = none of interest)
inline int vkOf(int key) {
  switch (key) {
    case Qt::Key_Backspace: return 0x08;
    case Qt::Key_Tab: return 0x09;
    case Qt::Key_Return: case Qt::Key_Enter: return 0x0D;
    case Qt::Key_Escape: return 0x1B;
    case Qt::Key_PageUp: return 0x21;
    case Qt::Key_PageDown: return 0x22;
    case Qt::Key_End: return 0x23;
    case Qt::Key_Home: return 0x24;
    case Qt::Key_Left: return 0x25;
    case Qt::Key_Up: return 0x26;
    case Qt::Key_Right: return 0x27;
    case Qt::Key_Down: return 0x28;
    case Qt::Key_Delete: return 0x2E;
    default: break;
  }
  if (key >= Qt::Key_F1 && key <= Qt::Key_F12) return 0x70 + (key - Qt::Key_F1);
  if (key == Qt::Key_Space || (key >= '0' && key <= '9') || (key >= 'A' && key <= 'Z')) return key;
  return 0;
}

class Win : public QWidget {
 public:
  int id;
  std::map<int, QTimer *> timers;
  explicit Win(int number, QWidget *owner) : QWidget(owner, owner ? Qt::Window : Qt::WindowFlags()), id(number) {
    setMouseTracking(true);
    setFocusPolicy(Qt::StrongFocus);
    setAttribute(Qt::WA_OpaquePaintEvent, true);
  }

 protected:
  bool event(QEvent *e) override {
    if (e->type() == PostType) { send(EvPost, id, int(((PostEvent *)e)->msg)); return true; }
    return QWidget::event(e);
  }
  void paintEvent(QPaintEvent *) override { send(EvPaint, id); }
  void resizeEvent(QResizeEvent *) override { send(EvResize, id, 0, 0, 0, width(), height()); }
  void keyPressEvent(QKeyEvent *e) override {
    QString text = e->text();
    bool ctrl = e->modifiers() & Qt::ControlModifier;
    if (ctrl && e->key() >= 'A' && e->key() <= 'Z') text = QString(QChar(e->key() - 0x40));   // Ctrl+S -> 0x13, as WM_CHAR
    QByteArray utf8 = text.toUtf8();
    send(EvKey, id, vkOf(e->key()), ctrl, bool(e->modifiers() & Qt::ShiftModifier), 0, 0, utf8.constData());
  }
  void mousePressEvent(QMouseEvent *e) override {
    if (e->button() == Qt::LeftButton) send(EvMouseDown, id, 0, 0, 0, e->position().x(), e->position().y());
  }
  void mouseDoubleClickEvent(QMouseEvent *e) override {
    if (e->button() == Qt::LeftButton) send(EvMouseDouble, id, 0, 0, 0, e->position().x(), e->position().y());
  }
  void mouseReleaseEvent(QMouseEvent *e) override {
    if (e->button() == Qt::LeftButton) send(EvMouseUp, id, 0, 0, 0, e->position().x(), e->position().y());
    else if (e->button() == Qt::RightButton) send(EvRightUp, id, 0, 0, 0, e->position().x(), e->position().y());
  }
  void mouseMoveEvent(QMouseEvent *e) override {
    send(EvMouseMove, id, bool(e->buttons() & Qt::LeftButton), 0, 0, e->position().x(), e->position().y());
  }
  void wheelEvent(QWheelEvent *e) override {
    double notches = e->angleDelta().y() / 120.0;
    if (notches != 0) send(EvWheel, id, 0, int(std::lround(e->position().y())), 0, e->position().x(), notches);
  }
  void leaveEvent(QEvent *) override { send(EvLeave, id); }
  void closeEvent(QCloseEvent *e) override { send(EvClose, id); e->accept(); }
};

inline std::map<int, Win *> &wins() { static std::map<int, Win *> m; return m; }
inline Win *win(int id) { auto it = wins().find(id); return it == wins().end() ? nullptr : it->second; }

inline void init(EventFn fn, const char *appId, const char *appName) {
  eventFn() = fn;
  if (!QApplication::instance()) {
    static int argc = 1;
    static char name[64];
    snprintf(name, sizeof(name), "%s", appName);
    static char *argv[] = {name, nullptr};
    new QApplication(argc, argv);
  }
  QGuiApplication::setDesktopFileName(QString::fromUtf8(appId));   // Wayland app id: taskbar entry, icon
  QCoreApplication::setApplicationName(QString::fromUtf8(appName).toLower());
  QGuiApplication::setApplicationDisplayName(QString::fromUtf8(appName));
  QGuiApplication::setWindowIcon(QIcon::fromTheme(QString::fromUtf8(appId), QIcon::fromTheme("application-pdf")));
  QObject::connect(QGuiApplication::styleHints(), &QStyleHints::colorSchemeChanged, [](Qt::ColorScheme) {
    for (auto &w : wins()) send(EvTheme, w.first);
  });
}

inline int create(int id, int owner, const char *title, int width, int height, int minWidth, int minHeight) {
  Win *w = new Win(id, owner ? win(owner) : nullptr);
  wins()[id] = w;
  w->setWindowTitle(QString::fromUtf8(title));
  w->setMinimumSize(minWidth, minHeight);
  w->resize(width, height);
  if (owner && win(owner)) {   // centred over its owner, a little below the top
    QWidget *o = win(owner);
    w->move(o->x() + (o->width() - width) / 2, o->y() + 60);
  }
  return id;
}
inline void *widget(int id) { return win(id); }
inline void show(int id, bool maximized) {
  if (Win *w = win(id)) { if (maximized) w->showMaximized(); else w->show(); w->raise(); w->activateWindow(); }
}
inline void invalidate(int id) { if (Win *w = win(id)) w->update(); }
inline void repaintNow(int id) { if (Win *w = win(id)) w->repaint(); }
inline void setTitle(int id, const char *title) { if (Win *w = win(id)) w->setWindowTitle(QString::fromUtf8(title)); }
inline void setEnabled(int id, bool on) { if (Win *w = win(id)) w->setEnabled(on); }
inline void activate(int id) { if (Win *w = win(id)) { w->raise(); w->activateWindow(); } }
inline bool isActive(int id) { Win *w = win(id); return w && w->isActiveWindow(); }
inline void alert(int id) { if (Win *w = win(id)) QApplication::alert(w); }
inline void close(int id) { if (Win *w = win(id)) w->close(); }
inline void destroy(int id) {
  if (Win *w = win(id)) { wins().erase(id); w->hide(); w->deleteLater(); }
}
inline double width(int id) { Win *w = win(id); return w ? w->width() : 1; }
inline double height(int id) { Win *w = win(id); return w ? w->height() : 1; }
inline void setCursor(int id, int shape) { if (Win *w = win(id)) { if (w->cursor().shape() != Qt::CursorShape(shape)) w->setCursor(Qt::CursorShape(shape)); } }

// SetTimer / KillTimer: repeating, setting it again restarts it
inline void startTimer(int id, int timerId, int ms) {
  Win *w = win(id);
  if (!w) return;
  QTimer *&t = w->timers[timerId];
  if (!t) {
    t = new QTimer(w);
    QObject::connect(t, &QTimer::timeout, [id, timerId]() { send(EvTimer, id, timerId); });
  }
  t->start(std::max(1, ms));
}
inline void stopTimer(int id, int timerId) {
  Win *w = win(id);
  if (!w) return;
  auto it = w->timers.find(timerId);
  if (it != w->timers.end() && it->second) it->second->stop();
}

inline void post(int id, unsigned msg) {   // any thread
  if (Win *w = win(id)) QCoreApplication::postEvent(w, new PostEvent(msg));
}

inline int exec() { return QApplication::exec(); }
inline void quit() { QCoreApplication::quit(); }
inline void processEvents() { QCoreApplication::processEvents(QEventLoop::AllEvents); }

inline bool systemDark() { return QGuiApplication::styleHints()->colorScheme() == Qt::ColorScheme::Dark; }
inline bool ctrlDown() { return QGuiApplication::queryKeyboardModifiers() & Qt::ControlModifier; }
inline void setClipboard(const char *text) { QGuiApplication::clipboard()->setText(QString::fromUtf8(text)); }
inline char *clipboardText() { return strdup(QGuiApplication::clipboard()->text().left(4096).toUtf8().constData()); }
inline bool askYesNo(int owner, const char *title, const char *text) {
  return QMessageBox::question(win(owner), QString::fromUtf8(title), QString::fromUtf8(text), QMessageBox::Yes | QMessageBox::No,
                               QMessageBox::No) == QMessageBox::Yes;
}
inline void errorBox(const char *title, const char *text) {
  QMessageBox::critical(nullptr, QString::fromUtf8(title), QString::fromUtf8(text));
}
inline bool saveGrab(int id, const char *path) { Win *w = win(id); return w && w->grab().save(QString::fromUtf8(path)); }

// context menu (TrackPopupMenu with TPM_RETURNCMD): synchronous, returns the chosen command, 0 = dismissed
inline QMenu *&menu() { static QMenu *m = nullptr; return m; }
inline void menuBegin() { delete menu(); menu() = new QMenu(); }
inline void menuAdd(const char *label, int cmd) { menu()->addAction(QString::fromUtf8(label))->setData(cmd); }
inline void menuSeparator() { menu()->addSeparator(); }
inline int menuExec(int id, double x, double y) {
  Win *w = win(id);
  QAction *chosen = menu()->exec(w ? w->mapToGlobal(QPoint(int(x), int(y))) : QCursor::pos());
  return chosen ? chosen->data().toInt() : 0;
}

// ---------------------------------------------------------------- text formats and layouts (DirectWrite stand-in)
struct Obj { virtual ~Obj() {} };
struct Format : Obj {
  QFont font;
  int horizontal = 0;   // 0 leading, 1 trailing, 2 center
  int vertical = 0;     // 0 top, 1 bottom, 2 center
  bool wrap = true;
  double lineH = 0;
  QHash<QString, QStaticText> single;   // prepared single-line texts
};
struct Layout : Obj { QTextLayout layout; double w = 0, h = 0; };
inline void release(void *handle) { delete (Obj *)handle; }

inline void *textFormat(const char *family, double size, int weight) {
  auto *f = new Format();
  QString name = QString::fromUtf8(family);
  double scale = 1.0;
  if (!QFontDatabase::hasFamily(name)) {   // Consolas / Segoe UI: the stand-ins run wider
    bool mono = name.contains(QStringLiteral("Consolas"), Qt::CaseInsensitive) || name.contains(QStringLiteral("Mono"));
    const char *monoList[] = {"JetBrains Mono", "Cascadia Mono", "DejaVu Sans Mono", "Noto Sans Mono", "Liberation Mono", nullptr};
    const char *sansList[] = {"Noto Sans", "Cantarell", "Inter", "DejaVu Sans", "Liberation Sans", nullptr};
    name = mono ? QStringLiteral("Monospace") : QStringLiteral("Sans Serif");
    for (const char **c = mono ? monoList : sansList; *c; c++)
      if (QFontDatabase::hasFamily(QString::fromLatin1(*c))) { name = QString::fromLatin1(*c); break; }
    scale = mono ? 0.9 : 0.93;
  }
  f->font = QFont(name);
  f->font.setPointSizeF(size * scale * 72.0 / 96.0);   // DIPs; Qt's logical DPI is 96
  f->font.setWeight(weight >= 600 ? QFont::DemiBold : QFont::Normal);
  f->font.setStyleHint(QFont::AnyStyle, QFont::PreferQuality);
  f->lineH = QFontMetricsF(f->font).height();
  return f;
}
inline void setTextAlign(void *format, int horizontal, int vertical, bool wrap) {
  auto *f = (Format *)format;
  f->horizontal = horizontal;
  f->vertical = vertical;
  f->wrap = wrap;
}

inline Qt::Alignment alignOf(Format *f) {
  Qt::Alignment a = f->horizontal == 1 ? Qt::AlignRight : f->horizontal == 2 ? Qt::AlignHCenter : Qt::AlignLeft;
  a |= f->vertical == 1 ? Qt::AlignBottom : f->vertical == 2 ? Qt::AlignVCenter : Qt::AlignTop;
  return a;
}

inline void *textLayout(const char *text, int len, void *format, double maxWidth) {
  auto *f = (Format *)format;
  auto *l = new Layout();
  l->layout.setText(QString::fromUtf8(text, len));
  l->layout.setFont(f->font);
  QTextOption option(alignOf(f) & Qt::AlignHorizontal_Mask);
  option.setWrapMode(f->wrap ? QTextOption::WrapAtWordBoundaryOrAnywhere : QTextOption::NoWrap);
  l->layout.setTextOption(option);
  l->layout.setCacheEnabled(true);
  l->layout.beginLayout();
  double y = 0;
  while (true) {
    QTextLine line = l->layout.createLine();
    if (!line.isValid()) break;
    line.setLineWidth(std::max(maxWidth, 1.0));
    line.setPosition(QPointF(0, y));
    y += line.height();
    l->w = std::max(l->w, line.naturalTextWidth());
  }
  l->layout.endLayout();
  l->h = y;
  return l;
}
inline double layoutWidth(void *layout) { return ((Layout *)layout)->w; }
inline double layoutHeight(void *layout) { return ((Layout *)layout)->h; }

// ---------------------------------------------------------------- drawing (Direct2D stand-in)
inline QPainter *&painter() { static QPainter *p = nullptr; return p; }
inline QColor rgba(double r, double g, double b, double a) {
  QColor c;
  c.setRgbF(float(std::clamp(r, 0.0, 1.0)), float(std::clamp(g, 0.0, 1.0)), float(std::clamp(b, 0.0, 1.0)),
            float(std::clamp(a, 0.0, 1.0)));
  return c;
}

inline bool beginDraw(int id) {   // only inside the window's paintEvent
  Win *w = win(id);
  if (!w) return false;
  delete painter();
  painter() = new QPainter(w);
  painter()->setRenderHint(QPainter::Antialiasing, true);
  painter()->setRenderHint(QPainter::TextAntialiasing, true);
  return true;
}
inline void endDraw() { delete painter(); painter() = nullptr; }

inline void clear(double r, double g, double b, double a) {
  if (QPainter *p = painter()) {
    p->save();
    p->setCompositionMode(QPainter::CompositionMode_Source);
    p->fillRect(QRectF(0, 0, p->device()->width() * 2.0, p->device()->height() * 2.0), rgba(r, g, b, a));
    p->restore();
  }
}
inline void fillRect(double l, double t, double r, double b, double cr, double cg, double cb, double ca) {
  if (QPainter *p = painter()) p->fillRect(QRectF(l, t, r - l, b - t), rgba(cr, cg, cb, ca));
}
inline void fillRound(double l, double t, double r, double b, double radius, double cr, double cg, double cb, double ca) {
  if (QPainter *p = painter()) {
    QPainterPath path;
    path.addRoundedRect(QRectF(l, t, r - l, b - t), radius, radius);
    p->fillPath(path, rgba(cr, cg, cb, ca));
  }
}
inline void strokeRect(double l, double t, double r, double b, double width, double cr, double cg, double cb, double ca) {
  if (QPainter *p = painter()) {
    p->setPen(QPen(rgba(cr, cg, cb, ca), width, Qt::SolidLine, Qt::FlatCap, Qt::MiterJoin));
    p->setBrush(Qt::NoBrush);
    p->drawRect(QRectF(l, t, r - l, b - t));
  }
}

// DrawText: the format's alignment inside the rectangle; `clip` cuts at it (D2D1_DRAW_TEXT_OPTIONS_CLIP).
// Single-line formats are prepared once per text (QStaticText), wrapping ones are laid out per call.
inline void drawText(const char *text, int len, void *format, double l, double t, double r, double b,
                     double cr, double cg, double cb, double ca, bool clip) {
  QPainter *p = painter();
  if (!p || len <= 0) return;
  auto *f = (Format *)format;
  QRectF box(l, t, std::max(r - l, 0.0), std::max(b - t, 0.0));
  QString s = QString::fromUtf8(text, len);
  p->setPen(rgba(cr, cg, cb, ca));
  p->setFont(f->font);
  if (clip) { p->save(); p->setClipRect(box, Qt::IntersectClip); }
  if (f->wrap) {
    p->drawText(box, int(alignOf(f)) | Qt::TextWordWrap | (clip ? 0 : Qt::TextDontClip), s);
  } else {
    auto it = f->single.find(s);
    if (it == f->single.end()) {
      if (f->single.size() > 3000) f->single.clear();
      QStaticText prepared(s);
      prepared.setTextFormat(Qt::PlainText);
      prepared.setPerformanceHint(QStaticText::AggressiveCaching);
      prepared.prepare(QTransform(), f->font);
      it = f->single.insert(s, prepared);
    }
    double tw = it->size().width(), th = f->lineH;
    double x = f->horizontal == 1 ? box.right() - tw : f->horizontal == 2 ? box.left() + (box.width() - tw) / 2 : box.left();
    double y = f->vertical == 1 ? box.bottom() - th : f->vertical == 2 ? box.top() + (box.height() - th) / 2 : box.top();
    p->drawStaticText(QPointF(x, y), *it);
  }
  if (clip) p->restore();
}

inline void drawLayout(double x, double y, void *layout, double cr, double cg, double cb, double ca) {
  QPainter *p = painter();
  if (!p || !layout) return;
  p->setPen(rgba(cr, cg, cb, ca));
  ((Layout *)layout)->layout.draw(p, QPointF(x, y));
}

inline void pushClip(double l, double t, double r, double b) {
  if (QPainter *p = painter()) { p->save(); p->setClipRect(QRectF(l, t, r - l, b - t), Qt::IntersectClip); }
}
inline void popClip() { if (QPainter *p = painter()) p->restore(); }

}  // namespace pq
