// The board canvas of Newsboard for Wayland on QPainter (with layers for the tab crossfade) and article pictures.
// The shared Qt helpers (events, widget kit, tray, blur) are in common/Linux/qtwayland/src/qtkit.h.
#pragma once
#include "../../../../common/Linux/qtwayland/src/qtkit.h"
#include <QFontMetricsF>
#include <QImageReader>
#include <QPainterPath>
#include <QTextLayout>

namespace nb {
using qk::str;

// ---------------------------------------------------------------- the board canvas
struct Canvas {
  QPainter *painter = nullptr;            // the current target (the window or a layer)
  std::vector<QPainter *> painters;       // [0] = the window's painter
  std::vector<QImage *> layers;
  std::vector<float> layerAlpha;
  QFont fonts[8];
  bool wraps[8] = {false};
  QHash<QString, QImage> images;
  bool opaque = false;
  QWidget *widget = nullptr;
};
inline Canvas &canvas() { static Canvas c; return c; }

inline void setFont(int role, double px, bool bold, bool wrap) {
  if (role < 0 || role >= 8) return;
  QFont font = QGuiApplication::font();   // the desktop's UI font (Noto Sans on Plasma)
  font.setPixelSize(std::max(1, int(std::lround(px))));
  font.setBold(bold);
  canvas().fonts[role] = font;
  canvas().wraps[role] = wrap;
}

inline QColor color(int rgb, float alpha) { return QColor((rgb >> 16) & 255, (rgb >> 8) & 255, rgb & 255, std::clamp(int(std::lround(alpha * 255)), 0, 255)); }

inline void beginFrame(QWidget *w) {
  Canvas &c = canvas();
  c.widget = w;
  c.painter = new QPainter(w);
  c.painter->setRenderHint(QPainter::Antialiasing, true);
  c.painter->setRenderHint(QPainter::TextAntialiasing, true);
  c.painter->setRenderHint(QPainter::SmoothPixmapTransform, true);
  c.painters = {c.painter};
}

inline void endFrame() {
  Canvas &c = canvas();
  while (c.layers.size()) { delete c.painters.back(); c.painters.pop_back(); delete c.layers.back(); c.layers.pop_back(); }
  delete c.painters[0];
  c.painters.clear();
  c.painter = nullptr;
}

inline QPainterPath rounded(float l, float t, float r, float b, float radius) {
  QPainterPath path;
  float rr = std::max(0.f, std::min(radius, std::min((r - l) / 2, (b - t) / 2)));
  path.addRoundedRect(QRectF(l, t, r - l, b - t), rr, rr);
  return path;
}

inline void fillRect(float l, float t, float r, float b, int rgb, float a) {
  if (canvas().painter) canvas().painter->fillRect(QRectF(l, t, r - l, b - t), color(rgb, a));
}

inline void fillRounded(float l, float t, float r, float b, float radius, int rgb, float a) {
  if (QPainter *p = canvas().painter) p->fillPath(rounded(l, t, r, b, radius), color(rgb, a));
}

inline void strokeRounded(float l, float t, float r, float b, float radius, int rgb, float a) {
  QPainter *p = canvas().painter;
  if (!p) return;
  p->save();
  p->setPen(QPen(color(rgb, a), 1));
  p->setBrush(Qt::NoBrush);
  p->drawPath(rounded(l, t, r, b, radius));
  p->restore();
}

inline void fillEllipse(float cx, float cy, float rx, float ry, int rgb, float a) {
  QPainter *p = canvas().painter;
  if (!p) return;
  p->save();
  p->setPen(Qt::NoPen);
  p->setBrush(color(rgb, a));
  p->drawEllipse(QPointF(cx, cy), rx, ry);
  p->restore();
}

inline void strokeEllipse(float cx, float cy, float rx, float ry, int rgb, float a, float width) {
  QPainter *p = canvas().painter;
  if (!p) return;
  p->save();
  p->setPen(QPen(color(rgb, a), width));
  p->setBrush(Qt::NoBrush);
  p->drawEllipse(QPointF(cx, cy), rx, ry);
  p->restore();
}

inline void clipWindow(float w, float h, float radius) {
  if (canvas().painter) canvas().painter->setClipPath(rounded(0, 0, w, h, radius));
}

inline void clearSurface(int rgb, float alpha) {
  QPainter *p = canvas().painter;
  if (!p) return;
  p->save();
  p->setCompositionMode(QPainter::CompositionMode_Source);
  p->fillRect(QRectF(0, 0, 100000, 100000), color(rgb, canvas().opaque ? 1.f : alpha));
  p->restore();
}

// Everything drawn until popOpacity goes into a layer that is then blended at `alpha` (the tab crossfade).
inline void pushOpacity(float alpha) {
  Canvas &c = canvas();
  if (!c.widget || !c.painter) return;
  qreal ratio = c.widget->devicePixelRatioF();
  auto *layer = new QImage(c.widget->size() * ratio, QImage::Format_ARGB32_Premultiplied);
  layer->setDevicePixelRatio(ratio);
  layer->fill(Qt::transparent);
  auto *painter = new QPainter(layer);
  painter->setRenderHints(c.painter->renderHints());
  painter->setClipPath(c.painter->clipPath(), Qt::ReplaceClip);
  painter->setClipping(c.painter->hasClipping());
  c.layers.push_back(layer);
  c.layerAlpha.push_back(alpha);
  c.painters.push_back(painter);
  c.painter = painter;
}

inline void popOpacity() {
  Canvas &c = canvas();
  if (c.layers.empty()) return;
  delete c.painters.back();
  c.painters.pop_back();
  QImage *layer = c.layers.back();
  c.layers.pop_back();
  float alpha = c.layerAlpha.back();
  c.layerAlpha.pop_back();
  c.painter = c.painters.back();
  c.painter->save();
  c.painter->setOpacity(alpha);
  c.painter->drawImage(QPointF(0, 0), *layer);
  c.painter->restore();
  delete layer;
}

// Text: wrapping roles break at words (or inside a word that is too long), the others stay on one line.
inline QTextLayout *layoutText(int role, const QString &text, float width) {
  auto *layout = new QTextLayout(text, canvas().fonts[role]);
  QTextOption option;
  option.setWrapMode(canvas().wraps[role] ? QTextOption::WrapAtWordBoundaryOrAnywhere : QTextOption::NoWrap);
  layout->setTextOption(option);
  layout->beginLayout();
  qreal y = 0;
  while (true) {
    QTextLine line = layout->createLine();
    if (!line.isValid()) break;
    if (canvas().wraps[role]) line.setLineWidth(std::max(1.f, width)); else line.setLineWidth(1e6);
    line.setPosition(QPointF(0, y));
    y += line.height();
  }
  layout->endLayout();
  return layout;
}

inline float measure(int role, const char *text, int len) {
  return float(QFontMetricsF(canvas().fonts[role]).horizontalAdvance(QString::fromUtf8(text, len)));
}

inline float textHeight(int role, const char *text, int len, float width) {
  QTextLayout *layout = layoutText(role, QString::fromUtf8(text, len), width);
  float h = float(layout->boundingRect().height());
  delete layout;
  return h;
}

// Clipped to the box; single-line roles centred vertically, wrapping ones from the top.
inline void drawText(int role, const char *text, int len, float x, float y, float w, float h, int rgb, float a) {
  QPainter *p = canvas().painter;
  if (!p || len <= 0) return;
  QTextLayout *layout = layoutText(role, QString::fromUtf8(text, len), w);
  float textH = float(layout->boundingRect().height());
  float top = canvas().wraps[role] ? y : y + (h - textH) / 2;
  p->save();
  p->setClipRect(QRectF(x, y, w, h), Qt::IntersectClip);
  p->setPen(color(rgb, a));
  layout->draw(p, QPointF(x, top));
  p->restore();
  delete layout;
}

// Pictures: premultiplied BGRA, cached by key; covers the box (centred), cropped by the rounded corners.
inline bool drawImage(const char *key, const void *pixels, int width, int height, float x, float y, float w, float h,
                      float radius) {
  Canvas &c = canvas();
  if (!c.painter || !pixels || width <= 0 || height <= 0) return false;
  QString cacheKey = QString::fromUtf8(key) + QStringLiteral("|%1x%2").arg(width).arg(height);
  auto it = c.images.find(cacheKey);
  if (it == c.images.end()) {
    if (c.images.size() >= 24) c.images.clear();
    QImage view((const uchar *)pixels, width, height, width * 4, QImage::Format_ARGB32_Premultiplied);
    it = c.images.insert(cacheKey, view.copy());
  }
  c.painter->save();
  c.painter->setClipPath(rounded(x, y, x + w, y + h, radius), Qt::IntersectClip);
  c.painter->drawImage(QPointF(x - (width - w) / 2, y - (height - h) / 2), *it);
  c.painter->restore();
  return true;
}

// Decodes an image file, scaled (aspect kept) just far enough to cover boxW x boxH; nullptr on failure.
inline unsigned char *decodeCover(const char *path, int boxW, int boxH, int *outW, int *outH) {
  QImageReader reader(QString::fromUtf8(path));
  reader.setAutoTransform(true);   // EXIF orientation
  QImage image = reader.read();
  if (image.isNull() || image.width() <= 0 || image.height() <= 0) return nullptr;
  double scale = std::max(double(boxW) / image.width(), double(boxH) / image.height());
  int w = std::max(int(std::ceil(image.width() * scale)), boxW);
  int h = std::max(int(std::ceil(image.height() * scale)), boxH);
  image = image.scaled(w, h, Qt::IgnoreAspectRatio, Qt::SmoothTransformation).convertToFormat(QImage::Format_ARGB32_Premultiplied);
  auto *out = (unsigned char *)malloc(size_t(w) * h * 4);
  for (int row = 0; row < h; row++) memcpy(out + size_t(row) * w * 4, image.constScanLine(row), size_t(w) * 4);
  *outW = w;
  *outH = h;
  return out;
}

}  // namespace nb
