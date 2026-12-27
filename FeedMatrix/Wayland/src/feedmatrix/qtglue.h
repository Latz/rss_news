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

// The fonts, prepared texts and cell metrics.
// Input:  none
// Output: the one Fonts object
inline Fonts &fonts() { static Fonts f; return f; }

// A font is installed.
// Input:  name: its name as UTF-8, may be null
// Output: true: it is
inline bool hasFamily(const char *name) {
  return name && *name && QFontDatabase::hasFamily(QString::fromUtf8(name));
}

// Sets the four faces of `family` at `px` (logical) pixels and derives the cell metrics.
// Input:  family: the font's name as UTF-8; px: its size
// Output: fonts(), the prepared texts dropped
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

// The width of a character.
// Input:  none
// Output: logical pixels
inline double cellWidth() { return fonts().cw; }

// The height of a row.
// Input:  none
// Output: logical pixels
inline double rowHeight() { return fonts().rh; }

// Where the text starts inside a row.
// Input:  none
// Output: logical pixels from the row's top
inline double textOffset() { return fonts().tOff; }

// Limits the prepared texts.
// Input:  n: how many are kept before all are dropped
// Output: fonts().maxCached
inline void setMaxCached(int n) { fonts().maxCached = n; }

// ---------------------------------------------------------------- painting (the painter of the current paintEvent)
// The painter of the current paintEvent.
// Input:  none
// Output: a reference to the pointer, null outside a paintEvent
inline QPainter *&painter() { static QPainter *p = nullptr; return p; }

// A colour from its channels.
// Input:  r, g, b, a: 0 to 1
// Output: the colour
inline QColor rgba(float r, float g, float b, float a) { QColor c; c.setRgbF(r, g, b, a); return c; }

// Starts drawing on a widget.
// Input:  w: the widget
// Output: painter()
inline void beginPaint(QWidget *w) {
  painter() = new QPainter(w);
  painter()->setRenderHint(QPainter::TextAntialiasing, true);
}

// Ends drawing.
// Input:  none
// Output: painter() = null
inline void endPaint() {
  delete painter();
  painter() = nullptr;
}

// Fills a rectangle.
// Input:  x, y, w, h: its place; r, g, b, a: its colour
// Output: the rectangle drawn
inline void fillRect(float x, float y, float w, float h, float r, float g, float b, float a) {
  if (painter()) painter()->fillRect(QRectF(x, y, w, h), rgba(r, g, b, a));
}

// Draws a rectangle's border, 1 px.
// Input:  x, y, w, h: its place; r, g, b, a: its colour
// Output: the border drawn
inline void strokeRect(float x, float y, float w, float h, float r, float g, float b, float a) {
  QPainter *p = painter();
  if (!p) return;
  p->save();
  p->setPen(QPen(rgba(r, g, b, a), 1));
  p->setBrush(Qt::NoBrush);
  p->drawRect(QRectF(x + 0.5, y + 0.5, w - 1, h - 1));
  p->restore();
}

// Draws a filled circle.
// Input:  cx, cy, radius: its place; r, g, b, a: its colour
// Output: the circle drawn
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

// Draws a text; it is prepared once and kept.
// `y` is the top of the row; the text is vertically centred inside the row height.
// Input:  x, y: the row's place; s, len: UTF-8 and its bytes; face: 1 = bold, 2 = italic, added up; r, g, b, a: its colour
// Output: the text drawn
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

// Limits drawing to a rectangle until clipPop.
// Input:  x, y, w, h: its place
// Output: the painter's state
inline void clipPush(float x, float y, float w, float h) {
  if (!painter()) return;
  painter()->save();
  painter()->setClipRect(QRectF(x, y, w, h), Qt::IntersectClip);
}

// Ends the last clipPush.
// Input:  none
// Output: the painter's state
inline void clipPop() { if (painter()) painter()->restore(); }

// ---------------------------------------------------------------- pictures
// A copy of `width` x `height` premultiplied BGRA pixels (= ARGB32_Premultiplied on little endian).
// Input:  pixels, width, height: as above
// Output: a QImage*, freed with freeImage; null = failed
inline void *makeImage(const void *pixels, int width, int height) {
  if (!pixels || width <= 0 || height <= 0) return nullptr;
  QImage view((const uchar *)pixels, width, height, width * 4, QImage::Format_ARGB32_Premultiplied);
  return new QImage(view.copy());
}

// Draws a picture, scaled smoothly.
// Input:  image: from makeImage; x, y, w, h: its place
// Output: the picture drawn
inline void drawImage(void *image, float x, float y, float w, float h) {
  QPainter *p = painter();
  if (!p || !image) return;
  p->save();
  p->setRenderHint(QPainter::SmoothPixmapTransform, true);
  p->drawImage(QRectF(x, y, w, h), *(QImage *)image);
  p->restore();
}

// Frees a picture.
// Input:  image: from makeImage
// Output: none
inline void freeImage(void *image) { delete (QImage *)image; }

// Decodes an image file's bytes (any format Qt reads) to premultiplied BGRA, at most `maxWidth` wide. Any thread.
// Returns the pixel buffer (free with freePixels) or nullptr; average hash (8 x 8 grey) in *hash.
// Input:  bytes, len: the file's bytes; maxWidth: as above
// Output: the pixels as above; *w, *h, *hash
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

// Frees what decodeImage returned.
// Input:  pixels: the buffer
// Output: none
inline void freePixels(unsigned char *pixels) { free(pixels); }

// ---------------------------------------------------------------- waking the UI thread
// A wake-up event is on its way.
// One QEvent::User per burst: further wakes are dropped until the UI thread has taken the first.
// Input:  none
// Output: a reference to the flag
inline std::atomic<bool> &wakePending() { static std::atomic<bool> pending{false}; return pending; }

// The object that gets the wake-up events.
// Input:  none
// Output: a reference to the pointer, null = none yet
inline QObject *&wakeTarget() { static QObject *target = nullptr; return target; }

// Wakes the UI thread.
// Input:  none
// Output: a QEvent::User posted to wakeTarget()
inline void wake() {   // any thread
  QObject *target = wakeTarget();
  if (!target || wakePending().exchange(true)) return;
  QCoreApplication::postEvent(target, new QEvent(QEvent::User));
}

// The wake-up event was handled: the next wake posts a new one.
// Input:  none
// Output: wakePending() = false
inline void wakeTaken() { wakePending().store(false); }

// ---------------------------------------------------------------- a file descriptor (the D-Bus connection)
// Calls a function whenever there is something to read.
// Input:  fd: the file descriptor; onReady: the function
// Output: a QSocketNotifier that lives as long as the application
inline void watchFd(int fd, void (*onReady)()) {
  auto *notifier = new QSocketNotifier(fd, QSocketNotifier::Read, QCoreApplication::instance());
  QObject::connect(notifier, &QSocketNotifier::activated, [onReady]() { onReady(); });
}

// ---------------------------------------------------------------- odds and ends
// Bars of `counts` (stories per hour) drawn into `label`; `hot` / `muted` as 0xRRGGBB.
// Input:  label: the label; counts, n: the values; w, h: the chart's size; hot, muted: colours of the bars and of empty hours
// Output: the label's picture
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

// Brings a window to the front.
// Input:  w: the window, may be null
// Output: the window shown and activated
inline void requestActivate(QWidget *w) {   // xdg-activation: Qt uses $XDG_ACTIVATION_TOKEN when it is set
  if (!w) return;
  w->show();
  w->raise();
  w->activateWindow();
  if (w->windowHandle()) w->windowHandle()->requestActivate();
}

// Saves a picture of a window.
// Input:  w: the window, may be null; path: the file as UTF-8
// Output: the file
inline void saveGrab(QWidget *w, const char *path) {   // tests: the window as it is drawn
  if (w) w->grab().save(QString::fromUtf8(path));
}

// Qt's own guess at the desktop's mode.
// Input:  none
// Output: true: dark
inline bool qtPrefersDark() {
  return QGuiApplication::styleHints()->colorScheme() == Qt::ColorScheme::Dark;
}

}  // namespace rg
