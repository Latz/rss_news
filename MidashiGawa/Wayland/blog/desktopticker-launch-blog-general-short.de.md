# DesktopTicker stellt sich vor: ein Newsticker für den Desktop

Erinnert ihr euch an den klassischen TV-Newsticker – dieser dünne Streifen
mit durchlaufenden Schlagzeilen am unteren Bildschirmrand? Ich habe einen
für den Desktop gebaut.

**DesktopTicker** ist eine kleine App für KDE Plasma, die als dünner,
rahmenloser, durchscheinender Balken erscheint und fortlaufend Schlagzeilen
aus euren RSS/Atom-Feeds über den Bildschirm scrollen lässt. Kein
Browser-Tab, keine Benachrichtigungen – nur ein ruhiger Streifen mit
Schlagzeilen, dort auf dem Bildschirm, wo ihr ihn haben wollt.

- Scrollt beliebig viele RSS/Atom-Feeds mit einstellbarer Geschwindigkeit.
- Per Drag verschieben, an einer Kante ziehen zum Größenändern.
- Maus über eine Schlagzeile: Scrollen pausiert, volle Zusammenfassung
  erscheint; Klick öffnet den Link.
- Neue Schlagzeilen werden hervorgehoben; ältere können automatisch
  abgedunkelt oder ausgeblendet werden.
- Läuft nur im System-Tray – kein Taskleisten-Icon.
- Einstellungen und Fensterposition bleiben über Neustarts hinweg
  erhalten.

Es ist eine eigenständige Neuentwicklung eines alten KDE-Plasma-Widgets,
gebaut mit Qt6 und darauf abgestimmt, auf modernen Wayland-Desktops flüssig
zu laufen.

## Installation

```sh
chmod +x desktopticker
./desktopticker
```

Es beginnt sofort, einen Standard-Feed zu scrollen – eigene Feeds fügt ihr
über **Einstellungen...** im Tray-Icon hinzu. Gebaut und getestet auf KDE
Plasma 6 mit nativem Wayland. MIT-lizenziert und kostenlos nutzbar.
