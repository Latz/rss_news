// The Qt side shared by the Wayland programs (FeedMatrix, newsboard, Ambient) that is easier in C++ than through nimqt:
// events from worker threads (QCoreApplication::postEvent is thread safe), a file-descriptor watch (the D-Bus
// connection), the window surface (KWin's blur, compositor-driven move / resize, activation), a context menu, the
// system tray and a small widget kit whose signals call Nim closures by index (lambdas, so no moc is needed).
// Nim side: qtwidgets.nim (widget kit) and the programs' own modules (namespace qk).
#pragma once
#include <QAbstractButton>
#include <QApplication>
#include <QButtonGroup>
#include <QCheckBox>
#include <QComboBox>
#include <QDialog>
#include <QEvent>
#include <QFontDatabase>
#include <QFontMetricsF>
#include <QGridLayout>
#include <QHash>
#include <QIcon>
#include <QImage>
#include <QImageReader>
#include <QLabel>
#include <QLineEdit>
#include <QMenu>
#include <QPainter>
#include <QPainterPath>
#include <QPlainTextEdit>
#include <QPushButton>
#include <QRadioButton>
#include <QScrollArea>
#include <QSlider>
#include <QSocketNotifier>
#include <QSpinBox>
#include <QStyleHints>
#include <QSystemTrayIcon>
#include <QTabWidget>
#include <QTextLayout>
#include <QTimer>
#include <QVBoxLayout>
#include <QWidget>
#include <QWindow>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <vector>
#ifndef QK_NO_KF6
#include <KWindowEffects>
#endif

namespace qk {

// ---------------------------------------------------------------- Nim callbacks
using IntFn = void (*)(int);
inline IntFn &actionRunner() { static IntFn f = nullptr; return f; }   // runs gActions[i] on the Nim side
inline void runAction(int index) { if (actionRunner() && index >= 0) actionRunner()(index); }
inline void setActionRunner(IntFn f) { actionRunner() = f; }

// ---------------------------------------------------------------- strings
inline char *dupUtf8(const QString &s) { return strdup(s.toUtf8().constData()); }   // freed by the caller (free)
inline QString str(const char *s) { return QString::fromUtf8(s ? s : ""); }
// Buttons and tabs read "&" as the mark of a keyboard shortcut: "AI & rating" must show its "&".
inline QString literal(const char *s) { return str(s).replace(QLatin1Char('&'), QLatin1String("&&")); }

// ---------------------------------------------------------------- events from any thread
// A QObject that hands posted events (QEvent::User + n) to the Nim side; created on the UI thread.
class EventSink : public QObject {
 public:
  IntFn handler = nullptr;
  bool event(QEvent *e) override {
    int n = int(e->type()) - int(QEvent::User);
    if (n > 0 && n < 1000 && handler) { handler(n); return true; }
    return QObject::event(e);
  }
};
inline EventSink *&sink() { static EventSink *s = nullptr; return s; }
inline void initEvents(IntFn handler) { sink() = new EventSink(); sink()->handler = handler; }
inline void postEvent(int n) {   // any thread
  if (sink()) QCoreApplication::postEvent(sink(), new QEvent(QEvent::Type(int(QEvent::User) + n)));
}

inline void watchFd(int fd, void (*onReady)()) {
  auto *notifier = new QSocketNotifier(fd, QSocketNotifier::Read, QCoreApplication::instance());
  QObject::connect(notifier, &QSocketNotifier::activated, [onReady]() { onReady(); });
}

inline bool qtPrefersDark() { return QGuiApplication::styleHints()->colorScheme() == Qt::ColorScheme::Dark; }

// ---------------------------------------------------------------- the main window's surface
// KWin's blur behind the translucent window (the Windows version's glass), in the window's rounded shape.
inline void setBlur(QWidget *w, bool enable, float radius) {
#ifndef QK_NO_KF6
  if (!w || !w->windowHandle()) return;
  QPainterPath path;
  path.addRoundedRect(QRectF(0, 0, w->width(), w->height()), radius, radius);
  KWindowEffects::enableBlurBehind(w->windowHandle(), enable, QRegion(path.toFillPolygon().toPolygon()));
#endif
}

inline void saveGrab(QWidget *w, const char *path) { if (w) w->grab().save(QString::fromUtf8(path)); }   // tests

inline void startMove(QWidget *w) { if (w && w->windowHandle()) w->windowHandle()->startSystemMove(); }
inline void startResize(QWidget *w, int edges) { if (w && w->windowHandle()) w->windowHandle()->startSystemResize(Qt::Edges(edges)); }

inline void requestActivate(QWidget *w) {   // xdg-activation: Qt uses $XDG_ACTIVATION_TOKEN when it is set
  if (!w) return;
  w->show();
  w->raise();
  w->activateWindow();
  if (w->windowHandle()) w->windowHandle()->requestActivate();
}

// ---------------------------------------------------------------- context menu
inline QMenu *&menu() { static QMenu *m = nullptr; return m; }
inline void menuBegin(QWidget *parent) { delete menu(); menu() = new QMenu(parent); }
inline void menuAdd(const char *label, bool checked, int action) {
  QAction *entry = menu()->addAction(str(label));
  if (checked) { entry->setCheckable(true); entry->setChecked(true); }
  QObject::connect(entry, &QAction::triggered, [action]() { QTimer::singleShot(0, [action]() { runAction(action); }); });
}
inline void menuSeparator() { menu()->addSeparator(); }
inline void menuPopup(QWidget *parent, float x, float y) { menu()->popup(parent->mapToGlobal(QPoint(int(x), int(y)))); }

// ---------------------------------------------------------------- system tray (StatusNotifierItem on Plasma)
inline QSystemTrayIcon *&tray() { static QSystemTrayIcon *t = nullptr; return t; }
inline bool trayAvailable() { return QSystemTrayIcon::isSystemTrayAvailable(); }
inline void trayShow(const char *iconName, const char *tooltip, const char *openLabel, const char *quitLabel, int onOpen, int onQuit) {
  if (!tray()) {
    tray() = new QSystemTrayIcon(QIcon::fromTheme(str(iconName), QIcon::fromTheme("application-rss+xml")));
    auto *trayMenu = new QMenu();
    QObject::connect(trayMenu->addAction(str(openLabel)), &QAction::triggered, [onOpen]() { runAction(onOpen); });
    QObject::connect(trayMenu->addAction(str(quitLabel)), &QAction::triggered, [onQuit]() { runAction(onQuit); });
    tray()->setContextMenu(trayMenu);
    QObject::connect(tray(), &QSystemTrayIcon::activated, [onOpen](QSystemTrayIcon::ActivationReason reason) {
      if (reason == QSystemTrayIcon::Trigger || reason == QSystemTrayIcon::DoubleClick) runAction(onOpen);
    });
  }
  tray()->setToolTip(str(tooltip));
  tray()->show();
}
inline void trayHide() { if (tray()) tray()->hide(); }

// ---------------------------------------------------------------- widget kit (the dialogs)
inline QWidget *box(bool vertical, int spacing) {
  auto *w = new QWidget();
  QBoxLayout *layout = vertical ? (QBoxLayout *)new QVBoxLayout(w) : (QBoxLayout *)new QHBoxLayout(w);
  layout->setContentsMargins(0, 0, 0, 0);
  layout->setSpacing(spacing);
  return w;
}
inline void boxAppend(QWidget *box, QWidget *child) { if (auto *l = qobject_cast<QBoxLayout *>(box->layout())) l->addWidget(child); }
inline void boxStretch(QWidget *box) { if (auto *l = qobject_cast<QBoxLayout *>(box->layout())) l->addStretch(1); }
inline void boxRemove(QWidget *box, QWidget *child) { box->layout()->removeWidget(child); child->deleteLater(); }
inline void margins(QWidget *w, int all) { if (w->layout()) w->layout()->setContentsMargins(all, all, all, all); }
inline void alignRight(QWidget *box) { if (box->layout()) box->layout()->setAlignment(Qt::AlignRight); }

inline QWidget *label(const char *text, bool wrap) {
  auto *l = new QLabel(str(text));
  l->setWordWrap(wrap);
  l->setAlignment(Qt::AlignLeft | Qt::AlignTop);
  l->setTextFormat(Qt::PlainText);
  return l;
}
inline QWidget *help(const char *text) {
  auto *l = (QLabel *)label(text, true);
  QFont f = l->font();
  f.setPointSizeF(f.pointSizeF() * 0.9);
  l->setFont(f);
  l->setForegroundRole(QPalette::PlaceholderText);
  return l;
}
inline QWidget *heading(const char *text) {
  auto *l = (QLabel *)label(text, false);
  QFont f = l->font();
  f.setBold(true);
  l->setFont(f);
  return l;
}
inline void setText(QWidget *w, const char *text) {
  if (auto *l = qobject_cast<QLabel *>(w)) l->setText(str(text));
  else if (auto *e = qobject_cast<QLineEdit *>(w)) e->setText(str(text));
  else if (auto *b = qobject_cast<QAbstractButton *>(w)) b->setText(literal(text));
  else if (auto *t = qobject_cast<QPlainTextEdit *>(w)) t->setPlainText(str(text));
}
inline char *textOf(QWidget *w) {
  if (auto *e = qobject_cast<QLineEdit *>(w)) return dupUtf8(e->text());
  if (auto *t = qobject_cast<QPlainTextEdit *>(w)) return dupUtf8(t->toPlainText());
  if (auto *l = qobject_cast<QLabel *>(w)) return dupUtf8(l->text());
  return strdup("");
}

inline QWidget *entry(const char *text, bool password) {
  auto *e = new QLineEdit(str(text));
  if (password) e->setEchoMode(QLineEdit::Password);
  return e;
}
inline void setPlaceholder(QWidget *w, const char *text) { if (auto *e = qobject_cast<QLineEdit *>(w)) e->setPlaceholderText(str(text)); }
inline void setVisibleText(QWidget *w, bool visible) {
  if (auto *e = qobject_cast<QLineEdit *>(w)) e->setEchoMode(visible ? QLineEdit::Normal : QLineEdit::Password);
}

inline QWidget *check(const char *text, bool active) { auto *c = new QCheckBox(literal(text)); c->setChecked(active); return c; }
inline QWidget *radio(const char *text, bool active) { auto *r = new QRadioButton(literal(text)); r->setChecked(active); return r; }
inline void radioGroup(QWidget **radios, int n) {
  auto *group = new QButtonGroup(radios[0]);
  for (int i = 0; i < n; i++) group->addButton((QAbstractButton *)radios[i]);
}
inline bool isActive(QWidget *w) { auto *b = qobject_cast<QAbstractButton *>(w); return b && b->isChecked(); }
inline void setActive(QWidget *w, bool on) { if (auto *b = qobject_cast<QAbstractButton *>(w)) b->setChecked(on); }

inline QWidget *button(const char *text) { return new QPushButton(literal(text)); }
inline void setDefault(QWidget *w) { if (auto *b = qobject_cast<QPushButton *>(w)) b->setDefault(true); }

inline QWidget *spin(int low, int high, int value) {
  auto *s = new QSpinBox();
  s->setRange(low, high);
  s->setValue(value);
  return s;
}
inline int spinValue(QWidget *w) { auto *s = qobject_cast<QSpinBox *>(w); return s ? s->value() : 0; }

inline QWidget *dropDown(const char **items, int n, int selected) {
  auto *c = new QComboBox();
  for (int i = 0; i < n; i++) c->addItem(str(items[i]));
  c->setCurrentIndex(selected);
  return c;
}
inline int selectedOf(QWidget *w) { auto *c = qobject_cast<QComboBox *>(w); return c ? c->currentIndex() : -1; }
inline void setSelected(QWidget *w, int index) { if (auto *c = qobject_cast<QComboBox *>(w)) c->setCurrentIndex(index); }

inline QWidget *multiLine(const char *text, int height) {
  auto *t = new QPlainTextEdit(str(text));
  t->setMinimumHeight(height);
  t->setMaximumHeight(std::max(height * 2, 120));   // a few lines, not the whole page
  t->setTabChangesFocus(true);
  return t;
}
inline QWidget *textView(const char *text, bool monospace) {
  auto *t = new QPlainTextEdit(str(text));
  t->setReadOnly(true);
  if (monospace) t->setFont(QFontDatabase::systemFont(QFontDatabase::FixedFont));
  return t;
}

inline QWidget *slider(int low, int high, int value) {
  auto *s = new QSlider(Qt::Horizontal);
  s->setRange(low, high);
  s->setValue(value);
  return s;
}
inline int sliderValue(QWidget *w) { auto *s = qobject_cast<QSlider *>(w); return s ? s->value() : 0; }

inline QWidget *scroller(QWidget *content) {
  auto *area = new QScrollArea();
  area->setWidget(content);
  area->setWidgetResizable(true);
  area->setFrameShape(QFrame::NoFrame);
  return area;
}

inline QWidget *form() {
  auto *w = new QWidget();
  auto *grid = new QGridLayout(w);
  grid->setHorizontalSpacing(12);
  grid->setVerticalSpacing(8);
  grid->setColumnStretch(1, 1);
  return w;
}
inline void formAttach(QWidget *form, QWidget *child, int row, int column, int columns) {
  auto *grid = (QGridLayout *)form->layout();
  Qt::Alignment align;
  if (column == 0 && columns == 1) align = Qt::AlignTop | Qt::AlignLeft;   // captions
  else if (qobject_cast<QPushButton *>(child)) align = Qt::AlignLeft;        // a button keeps its own width
  grid->addWidget(child, row, column, 1, columns, align);
}
inline void formStretch(QWidget *form, int row) { ((QGridLayout *)form->layout())->setRowStretch(row, 1); }

inline QWidget *notebook() { return new QTabWidget(); }
inline void notebookAdd(QWidget *notebook, QWidget *page, const char *title) { ((QTabWidget *)notebook)->addTab(page, literal(title)); }

inline QWidget *window(const char *title, int width, int height, QWidget *parent, bool modal) {
  auto *dialog = new QDialog(parent, Qt::Dialog);
  dialog->setWindowTitle(str(title));
  dialog->resize(width, height);
  dialog->setAttribute(Qt::WA_DeleteOnClose, true);
  if (modal) dialog->setWindowModality(Qt::WindowModal);
  return dialog;
}
inline void windowSetChild(QWidget *window, QWidget *content) {
  auto *layout = new QVBoxLayout(window);
  layout->setContentsMargins(0, 0, 0, 0);
  layout->addWidget(content);
}
inline void windowPresent(QWidget *window) { window->show(); window->raise(); window->activateWindow(); }
inline void windowClose(QWidget *window) { window->close(); }

inline void setEnabled(QWidget *w, bool on) { w->setEnabled(on); }
inline void setMinWidth(QWidget *w, int width) { w->setMinimumWidth(width); }
inline void setExpand(QWidget *w, bool horizontal, bool vertical) {
  w->setSizePolicy(horizontal ? QSizePolicy::Expanding : QSizePolicy::Preferred, vertical ? QSizePolicy::Expanding : QSizePolicy::Preferred);
}

// Signals -> Nim closures (gActions index): 0 clicked, 1 toggled, 2 index changed, 3 value changed, 4 destroyed,
// 5 return pressed (line edit).
inline void onSignal(QWidget *w, int kind, int action) {
  switch (kind) {
    case 0: if (auto *b = qobject_cast<QAbstractButton *>(w)) QObject::connect(b, &QAbstractButton::clicked, [action]() { runAction(action); }); break;
    case 1: if (auto *b = qobject_cast<QAbstractButton *>(w)) QObject::connect(b, &QAbstractButton::toggled, [action](bool) { runAction(action); }); break;
    case 2: if (auto *c = qobject_cast<QComboBox *>(w)) QObject::connect(c, &QComboBox::currentIndexChanged, [action](int) { runAction(action); }); break;
    case 3:
      if (auto *s = qobject_cast<QSlider *>(w)) QObject::connect(s, &QSlider::valueChanged, [action](int) { runAction(action); });
      else if (auto *s = qobject_cast<QSpinBox *>(w)) QObject::connect(s, &QSpinBox::valueChanged, [action](int) { runAction(action); });
      break;
    case 4: QObject::connect(w, &QObject::destroyed, [action]() { runAction(action); }); break;
    case 5: if (auto *e = qobject_cast<QLineEdit *>(w)) QObject::connect(e, &QLineEdit::returnPressed, [action]() { runAction(action); }); break;
  }
}

inline void later(int ms, int action) { QTimer::singleShot(ms, [action]() { runAction(action); }); }

// A repeating timer that runs gActions[action] until stopRepeat(timer) or `owner` goes away.
inline QTimer *repeat(QWidget *owner, int ms, int action) {
  auto *timer = new QTimer(owner);
  QObject::connect(timer, &QTimer::timeout, [action]() { runAction(action); });
  timer->start(ms);
  return timer;
}
inline void stopRepeat(QTimer *timer) { if (timer) { timer->stop(); timer->deleteLater(); } }

}  // namespace qk
