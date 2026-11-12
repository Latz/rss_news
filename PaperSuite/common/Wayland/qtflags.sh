# Compiler / linker flags for Qt 6 Widgets (and KF6 KWindowSystem for KWin's blur; QK_NO_KF6=1 builds without it).
QT_HEADERS=$( (command -v qmake6 >/dev/null && qmake6 -query QT_INSTALL_HEADERS) || qmake -query QT_INSTALL_HEADERS)
QT_LIBS=$( (command -v qmake6 >/dev/null && qmake6 -query QT_INSTALL_LIBS) || qmake -query QT_INSTALL_LIBS)
QT_FLAGS=(--passC:"-std=c++17 -fPIC -I$QT_HEADERS -I$QT_HEADERS/QtCore -I$QT_HEADERS/QtGui -I$QT_HEADERS/QtWidgets"
          --passL:"-L$QT_LIBS -lQt6Widgets -lQt6Gui -lQt6Core")
if [ "${QK_NO_KF6:-0}" = 1 ]; then
  QT_FLAGS+=(--passC:"-DQK_NO_KF6")
else
  QT_FLAGS+=(--passC:"-I/usr/include/KF6/KWindowSystem" --passL:"-lKF6WindowSystem")
fi
