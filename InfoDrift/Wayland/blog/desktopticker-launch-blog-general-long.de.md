# DesktopTicker stellt sich vor: ein Newsticker für den Desktop

Erinnert ihr euch an den klassischen TV-Newsticker – dieser dünne Streifen
mit durchlaufenden Schlagzeilen am unteren Bildschirmrand? Die Idee,
einfach einen Blick auf so einen Streifen werfen zu können, ohne einen
Browser-Tab zu öffnen, fand ich schon immer gut. Also habe ich einen für
meinen Desktop gebaut.

**DesktopTicker** ist eine kleine, eigenständige App für KDE Plasma, die
als dünner, rahmenloser, durchscheinender Balken erscheint und fortlaufend
Schlagzeilen aus euren RSS/Atom-Feeds über den Bildschirm scrollen lässt.
Kein Browser-Tab, keine störenden Benachrichtigungen – nur ein ruhiger
Streifen mit Schlagzeilen, dort auf dem Bildschirm, wo ihr ihn haben
wollt.

## Was er kann

- **Scrollt Schlagzeilen aus beliebig vielen RSS- oder Atom-Feeds**,
  fortlaufend, mit der Geschwindigkeit eurer Wahl.
- Ein **rahmenloser, durchscheinender, immer sichtbarer Balken** – per
  Drag überall hinschieben, an einer Kante ziehen zum Größenändern.
- **Maus über eine Schlagzeile** pausiert das Scrollen und zeigt die volle
  Zusammenfassung als Tooltip; ein Klick öffnet den Artikel im Browser.
- **Neue Schlagzeilen werden seit der letzten Aktualisierung
  hervorgehoben**, sodass ihr auf einen Blick seht, was frisch ist. Älteres
  könnt ihr ab einem einstellbaren Alter automatisch abdunkeln oder
  ausblenden lassen.
- Ein kleines Hamburger-Menü (oder das System-Tray-Icon) bietet **Jetzt
  aktualisieren**, **Immer im Vordergrund**, **Position speichern** und
  **Einstellungen** – Feeds, Aktualisierungsintervall, Scroll-Geschwindigkeit,
  Schriftarten und Deckkraft, alles live anwendbar beim Anpassen.
- Er bleibt unauffällig: **kein Taskleisten-Icon**, nur ein Tray-Icon, und
  Einstellungen sowie Fensterposition werden über Neustarts hinweg
  gemerkt.

## Warum ich ihn gebaut habe

Ich wollte etwas, das eher beiläufige Information liefert als eine weitere
App, die man aktiv checken muss. Feeds, RSS-Reader und Browser-Tabs
verlangen alle, dass man selbst aktiv nachschaut. Ein Ticker ist einfach
da, scrollt still vor sich hin, und man wirft einen Blick drauf, wenn
etwas ins Auge fällt. Eine kleine, altmodische Idee – die sich trotzdem
als wirklich angenehme Art erweist, ein Auge auf die Nachrichten, einen
Blog oder was auch immer sonst einen Feed hat, zu haben.

Unter der Haube ist es eine komplette Neuentwicklung – DesktopTicker war
früher ein KDE-Plasma-Widget (ein „Plasmoid"), aber ich habe es als
eigenständige App komplett neu gebaut, damit es überhaupt nicht mehr von
Plasmas Widget-System abhängt und Drag & Scrollen sich wirklich flüssig
anfühlen. Gebaut mit Qt6 und gezielt darauf abgestimmt, auf modernen
Wayland-Desktops gut zu laufen – was, wer schon andere „immer im
Vordergrund"- oder verschiebbare Widgets unter Wayland benutzt hat weiß,
keineswegs selbstverständlich ist.

## Installation

DesktopTicker wird als fertig lauffähige, kompilierte Binary
veröffentlicht – kein Compiler oder Build-Schritt nötig. Herunterladen,
ausführbar machen, starten:

```sh
chmod +x desktopticker
./desktopticker
```

Ein Tray-Icon erscheint, und sofort beginnt das Scrollen eines
Standard-Feeds. Über **Einstellungen...** im Tray-Icon fügt ihr eigene
Feeds hinzu und macht ihn zu eurem eigenen.

Gebaut und getestet auf KDE Plasma 6 mit nativer Wayland-Sitzung; er
sollte auch anderswo laufen, allerdings wird sich manches feinere
Fensterverhalten (immer im Vordergrund, Taskleisten-Icon ausblenden,
gemerkte Position) außerhalb dieses Setups eventuell nicht übertragen.

DesktopTicker ist MIT-lizenziert und kostenlos nutzbar. Wenn ihr ihn
ausprobiert, würde ich mich über Feedback freuen.
