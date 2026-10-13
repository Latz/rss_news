---
name: myzel-reader-project
description: "Myzel-Reader (Nim + Direct2D) in Z:\\coding\\rss_news\\mycel\\Windows - Stand 2026-10-12, Experiment KI vs. n-Gramme, naechste Schritte"
metadata:
  node_type: memory
  type: project
  originSessionId: 6d01bacb-c775-4bff-8f28-806bc2b12ba3
  modified: 2026-10-11T22:48:11.115Z
---

Native Windows-RSS-Reader, Artikel als Pilznetz (Nim 2.2, eigene D2D/DWrite-COM-Bindings, winsqlite3, MinGW). Alle 5 Phasen des Prompts sind fertig, danach Nacharbeiten (Klick-Schwelle, Verbindungsqualitaet, Labels nur bei verbundenen Knoten). README.md im Projekt beschreibt Bedienung/Struktur. `nimble test` = 78 Tests gruen (Stand 2026-10-12).

**Experiment "Hilft KI?" (2026-10-12), Ergebnis:**
- Embedding (multilingual-e5-small ONNX): AUC 0.997 vs. Wort-TF-IDF 0.973, aber ueberlappende Fehlklassen (iX-Workshop-Reihe, Sudan-Meldungen, Anthropic-Firmenmeldungen, "Donald Trump"-Paar mit 0.88). Nur ~8-10 echte Zusatzverbindungen auf 320 Artikeln.
- NLI (mDeBERTa xnli): untauglich, 1 von 7 Widerspruechen erkannt.
- **Zeichen-4-Gramm-TF-IDF (ohne Modell): AUC 0.996, hoechstes fremdes Paar nur 0.22** (Embedding 0.88); Lungenoperation<->Operation an der Lunge = 0.77, Hybridautos/Senderboykott nur 0.25.
- Offline-Vorgabe des Prompts (kein Modell, keine Cloud, keine Keys) bleibt; KI nur ggf. fuer Cluster-Titel (nicht getestet).

**Why:** Nutzer wollte Qualitaet vor Menge bei Verbindungen (falsche Verbindungen + zu viele Faeden waren die Kritik).

**How to apply - naechste Schritte (Nutzer macht am 2026-10-13 weiter, Vorschlag noch nicht freigegeben):**
1. Zeichen-4-Gramme zusaetzlich zu Woertern in `similarity.nim`, Schwelle neu messen mit `tests/t_quality.nim` und echten Artikeln (Skript-Muster: Nim-Scratch `q.nim`, das Cluster-Titel pro Schwelle ausgibt).
2. Serien-/Sammelartikel abfangen: gleiche Titelpraefixe ("heise-Angebot: iX-Workshop:"), heise-Tagesuebersichten ("Freitag: ...").
3. Danach evtl. Aufraeumen: Experiment-Umgebung `scratchpad\exp` (venv + 2 Modelle, ca. 500 MB, unter d:\temp\claude\...\scratchpad\exp) loeschen.

Aktuelle Parameter: Schwelle 0.30, Link braucht >=3 gemeinsame Begriffe (2 nur bei sim >= Schwelle+0.10), Average-Linkage minAvg = Schwelle*0.5, max 3 Kanten/Knoten, Cross-Cluster-Kanten erst ab 0.5, Titel mit <2 Begriffen und wiederkehrende Sendungstitel nehmen nicht teil.

Gotchas dieses Projekts: Debug-Build ist fuer 2000 Knoten ~20x zu langsam (Release `-d:release` baut GUI-Subsystem ohne Konsole, Tests mit `-d:danger --app:console`); laufende `myzel.exe` blockiert das Neubauen (vorher `Stop-Process`); `python -` ohne Datei haengt (wartet auf stdin); mouse_event-Klicktests brauchen `SetForegroundWindow` zuerst; die Sitzung ist RDP mit 32 Hz (FPS-Anzeige ~30 ist nicht der Code). See [[tooling-backslashes-and-git]].
