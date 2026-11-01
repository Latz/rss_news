# Newsboard

### 1. Kurzbeschreibung (One-Liner / Teaser)
> **Newsboard** ist ein minimalistischer, scrollfreier RSS/Atom-Nachrichten-Ticker für den Windows-Desktop. Konzipiert nach dem Prinzip der „Calm Technology“, zeigt es das Wesentliche auf einen Blick – wahlweise veredelt durch intelligente, lokale oder cloudbasierte KI-Priorisierung.

---

### 2. Ausführliche Beschreibung

**Schluss mit endlosem Doomscrolling und Informationsflut.**

Klassische Feed-Reader und Nachrichten-Apps bombardieren uns oft mit Hunderten ungelesenen Artikeln, kilometerlangen Timelines und ständigem Lesestress. **Newsboard** wählt den bewussten Gegenentwurf:

Das Programm bringt die Ruhe einer gut kuratierten Tageszeitung zurück auf Ihren Desktop. In einem kompakten, eleganten Widget sehen Sie immer genau das, was jetzt zählt: eine visuell hervorgehobene **Titelstory („Hero Story“)**, darunter eine feste Anzahl kompakter Schlagzeilen, übersichtlich sortiert nach Themen-Reitern (Tabs). Keine Scrollbalken, keine Klickstrecken, keine Ablenkung.

#### Intelligente Nachrichten-Kuration – ganz wie Sie wollen
Newsboard funktioniert sowohl als klassischer, völlig autarker RSS/Atom-Reader als auch mit zuschaltbarer **KI-Priorisierung** (kompatibel mit OpenAI, lokalen Modellen oder benutzerdefinierten Endpunkten):
* **Relevanz statt Masse:** Definieren Sie persönliche Interessengebiete (z. B. *„Klimaschutz“*, *„Open Source“*, *„Raumfahrt“*). Die KI bewertet eingehende Meldungen und bringt relevante Artikel nach oben.
* **Filterung & Schutz vor Redundanz:** Schließen Sie uninteressante Themen oder Reizwörter komplett aus und lassen Sie ähnliche Meldungen zu demselben Ereignis automatisch bündeln.
* **Lernfähig & diskret:** Auf Wunsch lernt Newsboard aus Ihren Klicks, welche Themen Sie tatsächlich interessieren, und passt die Gewichtung mit der Zeit dynamisch an.
* **Transparenz:** Warum steht gerade dieser Artikel ganz oben? Auf Knopfdruck begründet die KI kurz und prägnant ihre Auswahl.

#### Maßgeschneidert für Ihren Windows-Desktop
Newsboard wurde von Grund auf in nativer Sprache (Nim / Win32) entwickelt. Es verzichtet bewusst auf ressourcenhungrige Webview- oder Electron-Frameworks:
* **Hauchdünner Fußabdruck:** Das gesamte Programm ist als schlanke Standalone-Datei (unter 2 MB) lauffähig, startet verzögerungsfrei und benötigt minimalen Arbeitsspeicher.
* **Modernes Glass-Design:** Nutzen Sie die sanfte Acryl-/Mica-Transparenz („Frosted Glass“) unter Windows 10 und Windows 11, wählen Sie zwischen Dark- und Light-Mode und heften Sie das Board bei Bedarf dezent an den Bildschirmrand („Immer im Vordergrund“).
* **Hardwarebeschleunigt:** Text und Grafiken werden gestochen scharf und ruckelfrei per Direct2D und DirectWrite gerendert.

---

### 3. Die wichtigsten Features auf einen Blick

* 📰 **Scrollfreies Board-Layout:** Eine prominente Hauptstory mit Bild und Teaser, ergänzt durch 5 bis 7 ausgewählte Zeilen – alles auf einen Blick.
* 🗂️ **Themen-Tabs:** RSS- und Atom-Feeds lassen sich flexibel in übersichtliche Kategorien bündeln.
* 🤖 **Optionale KI-Priorisierung:** Bewertet Schlagzeilen nach persönlichen Interessen, sortiert irrelevante News aus und erklärt auf Wunsch die Auswahl.
* 🔒 **Datenschutz an erster Stelle:** Feeds werden direkt auf Ihrem Rechner abgerufen. Keine Telemetrie, keine Zwangs-Cloud – Passwörter und API-Schlüssel werden über die Windows-eigene Benutzerverschlüsselung geschützt.
* ⚡ **Ultraschnell & leichtgewichtig:** Nativer C/Win32-Kern ohne Electron-Ballast; spart CPU, Akku und Speicher.
* 🎨 **Windows-Integration:** Frei positionierbar, stufenlos anpassbare Deckkraft/Transparenz, Autostart-Option, Direct2D-Rendering sowie Dark-/Light-Theme.
* 🌐 **Flexibler Feed-Bezug:** Direkter HTTP/HTTPS-Abruf (mit Proxy- und Timeout-Konfiguration) oder optionale Kopplung mit einem zentralen Netzwerk-Daemon (`FeedDaemon`).

---

### 4. Technische Daten & Systemanforderungen

| Eigenschaft | Details |
|---|---|
| **Betriebssystem** | Windows 10 / Windows 11 (64-Bit) |
| **Installation** | Standalone / Portable (keine Installation erforderlich, keine externen Runtimes) |
| **Dateigröße** | ca. 1,8 MB |
| **Unterstützte Formate** | RSS 0.9x / 2.0, Atom |
| **Grafik-Backend** | DirectX / Direct2D & DirectWrite (Hardwarebeschleunigung) |
| **Sprachen** | Deutsch, Englisch |
| **Lizenz** | Open Source (MIT) |
