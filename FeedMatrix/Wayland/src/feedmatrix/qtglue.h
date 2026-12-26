// The few Qt things nimqt makes awkward from Nim: a cache of prepared texts (QStaticText, owned by C++ so Nim never
// copies Qt objects), pictures (QImage), thread-safe wake-ups of the UI thread (QCoreApplication::postEvent) and
// watching a file descriptor (QSocketNotifier with a lambda, no moc needed).
//
// Input:  calls from Nim with plain C types (pointers, numbers, UTF-8 text, pixels).
// Output: the drawing, windows and wake-ups in Qt; sizes, decoded pixels and other results in plain C types.
#pragma once
#include <QCoreApplication>
#include <QEvent>
#include <QFont>
#include <QFontDatabase>
#include <QFontMetricsF>
#include <QGuiApplication>
#include <QHash>
#include <QImage>
#include <QLabel>
#include <QPixmap>
#include <QPainter>
#include <QSocketNotifier>
#include <QStaticText>
#include <QString>
#include <QStyleHints>
#include <QWidget>
#include <QWindow>
#include <atomic>
#include <cmath>

namespace rg {

// ---------------------------------------------------------------- text
struct Fonts {
  QFont face[4];                    // regular, bold, italic, bold italic
  QHash<QString, QStaticText> cache[4];
  int maxCached = 4000;
  int cached = 0;
  QString family;
  double cw = 8, rh = 18, tOff = 2;
};

inline Fonts &fonts() { static Fonts f; return f; }

inline bool hasFamily(const char *name) {
  return name && *name && QFontDatabase::hasFamily(QString::fromUtf8(name));
}

// Sets the four faces of `family` at `px` (logical) pixels and derives the cell metrics.
inline void setFont(const char *family, double px) {
  Fonts &f = fonts();
  for (auto &c : f.cache) c.clear();
  f.cached = 0;
  f.family = QString::fromUtf8(family);
  for (int i = 0; i < 4; i++) {
    QFont font(f.family);
    font.setStyleHint(QFont::Monospace, QFont::PreferDefault);
    font.setPixelSize(std::max(1, (int)std::lround(px)));
    font.setBold(i & 1);
    font.setItalic(i & 2);
    font.setKerning(false);
    f.face[i] = font;
  }
  QFontMetricsF metrics(f.face[0]);
  double width = metrics.horizontalAdvance(QStringLiteral("MMMMMMMMMMMMMMMMMMMM"));
  f.cw = width > 1 ? width / 20 : px * 0.55;
  double lineHeight = metrics.height() > 1 ? metrics.height() : px * 1.3;
  f.rh = std::ceil(lineHeight) + 3;
  f.tOff = (f.rh - lineHeight) / 2;
}

inline double cellWidth() { return fonts().cw; }
inline double rowHeight() { return fonts().rh; }
inline double textOffset() { return fonts().tOff; }
inline void setMaxCached(int n) { fonts().maxCached = n; }

// ---------------------------------------------------------------- painting (the painter of the current paintEvent)
inline QPainter *&painter() { static QPainter *p = nullptr; return p; }

inline QColor rgba(float r, float g, float b, float a) { QColor c; c.setRgbF(r, g, b, a); return c; }

inline void beginPaint(QWidget *w) {
  painter() = new QPainter(w);
  painter()->setRenderHint(QPainter::TextAntialiasing, true);
}

inline void endPaint() {
  delete painter();
  painter() = nullptr;
}

inline void fillRect(float x, float y, float w, float h, float r, float g, float b, float a) {
  if (painter()) painter()->fillRect(QRectF(x, y, w, h), rgba(r, g, b, a));
}

inline void strokeRect(float x, float y, float w, float h, float r, float g, float b, float a) {
  QPainter *p = painter();
  if (!p) return;
  p->save();
  p->setPen(QPen(rgba(r, g, b, a), 1));
  p->setBrush(Qt::NoBrush);
  p->drawRect(QRectF(x + 0.5, y + 0.5, w - 1, h - 1));
  p->restore();
}

inline void dot(float cx, float cy, float radius, float r, float g, float b, float a) {
  QPainter *p = painter();
  if (!p) return;
  p->save();
  p->setRenderHint(QPainter::Antialiasing, true);
  p->setPen(Qt::NoPen);
  p->setBrush(rgba(r, g, b, a));
  p->drawEllipse(QPointF(cx, cy), radius, radius);
  p->restore();
}

// `y` is the top of the row; the text is vertically centred inside the row height.
inline void text(float x, float y, const char *s, int len, int face, float r, float g, float b, float a) {
  QPainter *p = painter();
  if (!p || len <= 0) return;
  Fonts &f = fonts();
  QString key = QString::fromUtf8(s, len);
  auto &cache = f.cache[face & 3];
  auto it = cache.find(key);
  if (it == cache.end()) {
    if (f.cached >= f.maxCached) {
      for (auto &c : f.cache) c.clear();
      f.cached = 0;
    }
    QStaticText prepared(key);
    prepared.setTextFormat(Qt::PlainText);
    prepared.setPerformanceHint(QStaticText::AggressiveCaching);
    prepared.prepare(QTransform(), f.face[face & 3]);
    it = cache.insert(key, prepared);
    f.cached++;
  }
  p->setFont(f.face[face & 3]);
  p->setPen(rgba(r, g, b, a));
  p->drawStaticText(QPointF(x, y + f.tOff), *it);
}

inline void clipPush(float x, float y, float w, float h) {
  if (!painter()) return;
  painter()->save();
  painter()->setClipRect(QRectF(x, y, w, h), Qt::IntersectClip);
}

inline void clipPop() { if (painter()) painter()->restore(); }

// ---------------------------------------------------------------- pictures
// A copy of `width` x `height` premultiplied BGRA pixels (= ARGB32_Premultiplied on little endian).
inline void *makeImage(const void *pixels, int width, int height) {
  if (!pixels || width <= 0 || height <= 0) return nullptr;
  QImage view((const uchar *)pixels, width, height, width * 4, QImage::Format_ARGB32_Premultiplied);
  return new QImage(view.copy());
}

inline void drawImage(void *image, float x, float y, float w, float h) {
  QPainter *p = painter();
  if (!p || !image) return;
  p->save();
  p->setRenderHint(QPainter::SmoothPixmapTransform, true);
  p->drawImage(QRectF(x, y, w, h), *(QImage *)image);
  p->restore();
}

inline void freeImage(void *image) { delete (QImage *)image; }

// Decodes an image file's bytes (any format Qt reads) to premultiplied BGRA, at most `maxWidth` wide. Any thread.
// Returns the pixel buffer (free with freePixels) or nullptr; average hash (8 x 8 grey) in *hash.
inline unsigned char *decodeImage(const void *bytes, int len, int maxWidth, int *w, int *h, unsigned long long *hash) {
  QImage image;
  if (!image.loadFromData((const uchar *)bytes, len)) return nullptr;
  if (image.isNull() || image.width() <= 0 || image.height() <= 0) return nullptr;
  if (image.width() > maxWidth) image = image.scaledToWidth(maxWidth, Qt::SmoothTransformation);
  image = image.convertToFormat(QImage::Format_ARGB32_Premultiplied);
  QImage grey = image.scaled(8, 8, Qt::IgnoreAspectRatio, Qt::SmoothTransformation).convertToFormat(QImage::Format_Grayscale8);
  int sum = 0;
  for (int yy = 0; yy < 8; yy++) for (int xx = 0; xx < 8; xx++) sum += grey.constScanLine(yy)[xx];
  unsigned long long bits = 0;
  for (int yy = 0; yy < 8; yy++) for (int xx = 0; xx < 8; xx++)
    if (grey.constScanLine(yy)[xx] * 64 >= sum) bits |= 1ull << (yy * 8 + xx);
  *hash = bits;
  *w = image.width();
  *h = image.height();
  size_t size = (size_t)image.width() * image.height() * 4;
  unsigned char *out = (unsigned char *)malloc(size);
  for (int yy = 0; yy < image.height(); yy++)
    memcpy(out + (size_t)yy * image.width() * 4, image.constScanLine(yy), (size_t)image.width() * 4);
  return out;
}

inline void freePixels(unsigned char *pixels) { free(pixels); }

// ---------------------------------------------------------------- waking the UI thread
// One QEvent::User per burst: further wakes are dropped until the UI thread has taken the first.
inline std::atomic<bool> &wakePending() { static std::atomic<bool> pending{false}; return pending; }
inline QObject *&wakeTarget() { static QObject *target = nullptr; return target; }

inline void wake() {   // any thread
  QObject *target = wakeTarget();
  if (!target || wakePending().exchange(true)) return;
  QCoreApplication::postEvent(target, new QEvent(QEvent::User));
}

inline void wakeTaken() { wakePending().store(false); }

// ---------------------------------------------------------------- a file descriptor (the D-Bus connection)
inline void watchFd(int fd, void (*onReady)()) {
  auto *notifier = new QSocketNotifier(fd, QSocketNotifier::Read, QCoreApplication::instance());
  QObject::connect(notifier, &QSocketNotifier::activated, [onReady]() { onReady(); });
}

// ---------------------------------------------------------------- odds and ends
// Bars of `counts` (stories per hour) drawn into `label`; `hot` / `muted` as 0xRRGGBB.
inline void setBarChart(QLabel *label, const int *counts, int n, int w, int h, unsigned hot, unsigned muted) {
  qreal ratio = label->devicePixelRatioF();
  QPixmap pixmap(QSize(w, h) * ratio);
  pixmap.setDevicePixelRatio(ratio);
  pixmap.fill(Qt::transparent);
  QPainter p(&pixmap);
  int tallest = 1;
  for (int i = 0; i < n; i++) tallest = std::max(tallest, counts[i]);
  qreal barWidth = n > 0 ? qreal(w) / n : w;
  for (int i = 0; i < n; i++) {
    qreal barHeight = counts[i] == 0 ? 1 : std::max<qreal>(2, qreal(h) * counts[i] / tallest);
    QColor color = QColor::fromRgb(counts[i] == 0 ? muted : hot);
    if (counts[i] == 0) color.setAlphaF(0.4);
    p.fillRect(QRectF(i * barWidth, h - barHeight, std::max<qreal>(1, barWidth - 1), barHeight), color);
  }
  p.end();
  label->setPixmap(pixmap);
}

inline void requestActivate(QWidget *w) {   // xdg-activation: Qt uses $XDG_ACTIVATION_TOKEN when it is set
  if (!w) return;
  w->show();
  w->raise();
  w->activateWindow();
  if (w->windowHandle()) w->windowHandle()->requestActivate();
}

inline void saveGrab(QWidget *w, const char *path) {   // tests: the window as it is drawn
  if (w) w->grab().save(QString::fromUtf8(path));
}

inline bool qtPrefersDark() {
  return QGuiApplication::styleHints()->colorScheme() == Qt::ColorScheme::Dark;
}

}  // namespace rg
