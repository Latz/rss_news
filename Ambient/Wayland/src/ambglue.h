// The drawing of GlanceNews for Wayland on QPainter: rounded tint and cards, the accent bar, text with a line limit and
// an ellipsis (what Pango's ellipsize + negative height did on the GTK version), clips and the content offset.
// The shared Qt helpers (events, widget kit, menu, blur, move) are in common/Linux/qtwayland/src/qtkit.h.
#pragma once
#include "../../../common/Linux/qtwayland/src/qtkit.h"
#include <QFontMetricsF>
#include <QPainterPath>
#include <QTextLayout>
#include <QWindow>

namespace amb {

inline QPainter *&painter() { static QPainter *p = nullptr; return p; }

inline void begin(QWidget *w) {
  painter() = new QPainter(w);
  painter()->setRenderHint(QPainter::Antialiasing, true);
  painter()->setRenderHint(QPainter::TextAntialiasing, true);
  painter()->setCompositionMode(QPainter::CompositionMode_Source);   // clear to transparent first
  painter()->fillRect(w->rect(), Qt::transparent);
  painter()->setCompositionMode(QPainter::CompositionMode_SourceOver);
}
inline void end() { delete painter(); painter() = nullptr; }

inline QColor rgba(double r, double g, double b, double a) {
  QColor c;
  c.setRgbF(float(r), float(g), float(b), float(std::clamp(a, 0.0, 1.0)));
  return c;
}

inline QPainterPath rounded(double l, double t, double r, double b, double radius) {
  QPainterPath path;
  double rr = std::max(0.0, std::min(radius, std::min((r - l) / 2, (b - t) / 2)));
  path.addRoundedRect(QRectF(l, t, r - l, b - t), rr, rr);
  return path;
}

inline void fillRounded(double l, double t, double r, double b, double radius, double cr, double cg, double cb, double ca) {
  if (painter()) painter()->fillPath(rounded(l, t, r, b, radius), rgba(cr, cg, cb, ca));
}

inline void strokeRounded(double l, double t, double r, double b, double radius, double cr, double cg, double cb, double ca) {
  QPainter *p = painter();
  if (!p) return;
  p->save();
  p->setPen(QPen(rgba(cr, cg, cb, ca), 1));
  p->setBrush(Qt::NoBrush);
  p->drawPath(rounded(l, t, r, b, radius));
  p->restore();
}

inline void fillRect(double l, double t, double r, double b, double cr, double cg, double cb, double ca) {
  if (painter()) painter()->fillRect(QRectF(l, t, r - l, b - t), rgba(cr, cg, cb, ca));
}

inline void save() { if (painter()) painter()->save(); }
inline void restore() { if (painter()) painter()->restore(); }
inline void translate(double dx, double dy) { if (painter()) painter()->translate(dx, dy); }
inline void clipRect(double x, double y, double w, double h) { if (painter()) painter()->setClipRect(QRectF(x, y, w, h), Qt::IntersectClip); }
inline void clipRounded(double l, double t, double r, double b, double radius) {
  if (painter()) painter()->setClipPath(rounded(l, t, r, b, radius), Qt::IntersectClip);
}

inline QFont font(double px, bool bold) {
  QFont f = QGuiApplication::font();   // the desktop's UI font
  f.setPixelSize(std::max(1, int(std::lround(px))));
  f.setBold(bold);
  return f;
}

inline double textWidth(const char *text, int len, double px, bool bold) {
  return QFontMetricsF(font(px, bold)).horizontalAdvance(QString::fromUtf8(text, len));
}

// Text in the box (x, y, w, h). w <= 0: one line, unclipped. Otherwise it wraps at w; at most `lines` lines (or as many
// as fit into h when lines == 0), the last one shortened with "…". `center`: centred horizontally, `vcenter`:
// vertically in the box.
inline void drawText(const char *text, int len, double px, bool bold, double x, double y, double w, double h,
                     double cr, double cg, double cb, double ca, bool vcenter, bool center, int lines) {
  QPainter *p = painter();
  if (!p || len <= 0 || ca <= 0.001) return;
  QFont f = font(px, bold);
  QFontMetricsF metrics(f);
  QString s = QString::fromUtf8(text, len);
  p->save();
  p->setFont(f);
  p->setPen(rgba(cr, cg, cb, ca));
  if (w <= 0) {
    p->drawText(QPointF(x, y + metrics.ascent()), s);
    p->restore();
    return;
  }
  int maxLines = lines > 0 ? lines : (h > 0 ? std::max(1, int(h / metrics.lineSpacing())) : 1000);
  QTextLayout layout(s, f);
  QTextOption option;
  option.setWrapMode(QTextOption::WrapAtWordBoundaryOrAnywhere);
  if (center) option.setAlignment(Qt::AlignHCenter);
  layout.setTextOption(option);
  layout.beginLayout();
  std::vector<QTextLine> shown;
  double lineY = 0;
  bool more = false;
  while (true) {
    QTextLine line = layout.createLine();
    if (!line.isValid()) break;
    if (int(shown.size()) == maxLines) { more = true; break; }
    line.setLineWidth(w);
    line.setPosition(QPointF(0, lineY));
    lineY += line.height();
    shown.push_back(line);
  }
  layout.endLayout();
  double total = lineY;
  double top = vcenter && h > 0 ? y + (h - total) / 2 : y;
  for (size_t i = 0; i < shown.size(); i++) {
    QTextLine &line = shown[i];
    QString part = s.mid(line.textStart(), line.textLength());
    bool last = i + 1 == shown.size();
    if (last && more) part = metrics.elidedText(s.mid(line.textStart()).simplified(), Qt::ElideRight, w);
    else part = part.trimmed();
    double lineW = metrics.horizontalAdvance(part);
    double lx = center ? x + (w - lineW) / 2 : x;
    p->drawText(QPointF(lx, top + line.y() + metrics.ascent()), part);
  }
  p->restore();
}

// The shape of the widget: input only there (the rest of the tall window lets the pointer through) and KWin's blur
// behind it, in the rounded outline.
inline void setShape(QWidget *w, double x, double y, double width, double height, double radius) {
  if (!w) return;
#ifndef AMB_NO_MASK   // tests: the case of a compositor that ignores the input region
  // the window's mask (on Wayland the input region), not QWidget::setMask: a widget mask also clips painting, so
  // the pixels outside a shrinking mask kept the expanded drawing (ghost frames after the collapse)
  QRegion input(int(x), int(std::floor(y)), int(width), int(std::ceil(height)));
  if (w->windowHandle()) w->windowHandle()->setMask(input);
  else w->setMask(input);
#endif
#ifndef QK_NO_KF6
  if (w->windowHandle()) {
    QPainterPath path = rounded(x, y, x + width, y + height, radius);
    KWindowEffects::enableBlurBehind(w->windowHandle(), true, QRegion(path.toFillPolygon().toPolygon()));
  }
#endif
}

}  // namespace amb
