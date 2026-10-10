# Wie man eine KI in einen schlanken RSS-Reader einbindet

SignalGrid war bewusst klein gebaut: 330 KB, null Rechenlast im Leerlauf, Bewertung nur durch Zählen, wie viele unabhängige Quellen dasselbe Ereignis melden. Eine KI einzubinden hieß deshalb, ein Werkzeug zuzulassen, ohne den Charakter des Programms zu verlieren. Fast jede Entscheidung folgte aus dieser Spannung.

**Opt-in statt Standard.** Die KI ist standardmäßig aus. Wer `@ai on` setzt und einen Key hinterlegt, schickt Überschriften, Teaser und Interessen an einen fremden Endpunkt. Das darf nie versehentlich passieren. Ohne Key, mit `@ai off` oder mit `--offline` bleibt SignalGrid, was es war. Der Fallback ist kein Notbehelf, sondern der Normalzustand.

**Ein Request pro Refresh.** Die Kosten eines Sprachmodells entstehen pro Token, also pro Aufruf und pro Wort. Alle neuen Stories gehen deshalb gebündelt in einer Anfrage hinaus, und jede ist auf eine Zeile verdichtet: `id|Quellenkürzel|Alter|Titel|Teaser`. Quellennamen werden zu `S1`, `S2`, und der Teaser ist auf 200 Zeichen beschnitten. Anzeigen erkennt ein lokaler Filter, bevor überhaupt ein Token ausgegeben wird. Jede Story wird nur einmal bewertet und mit ihrem Ergebnis im Cache abgelegt. Der statische Teil des Prompts steht vorn, damit der Anbieter ihn zwischenspeichern kann.

**Strukturierte Antworten.** Das Modell antwortet nach einem strikten JSON-Schema mit kurzen Schlüsseln (`i`, `s`, `c`, `r`, `u`, `h`, `t`, `k`). Es liefert Score, Kategorie, eine Zeile Zusammenfassung, eine neutrale Überschrift, einen Zeitlos-Marker und den Inhaltstyp. Dazu kommt eine `story_ref`, mit der es Berichte über dasselbe Ereignis zusammenfasst. Antworten sind trotzdem nie ganz verlässlich. Der Parser toleriert Markdown-Zäune, rettet bei abgeschnittenem JSON die vollständigen Einträge und verwirft unbekannte IDs. Scores werden auf 1 bis 10 begrenzt. Jeder Fehler endet als `ok = false`, nie als Absturz.

**Das Urteil bleibt gemischt.** Das Modell bewertet die Wichtigkeit, nicht die Aktualität. Die Gewichtung nach Frische, Quellenabdeckung und Inhaltstyp rechnet die App selbst aus. Wer jünger als sechs Stunden ist, bekommt einen Bonus, wer älter als einen Tag ist, einen Abzug. Zwei weitere Quellen heben die Story um bis zu zwei Punkte. Roundups sind auf 5 gedeckelt. So bleibt das alte `×N`-Signal erhalten und die KI ersetzt es nicht, sie ergänzt es. Unbewertete Stories erhalten eine lokale Heuristik, die höchstens 7 erreicht und damit unter sicheren KI-Bewertungen bleibt.

**Ein Beispiel.** Vier neue Stories sind nach einem Refresh noch unbewertet. Die Interessen sind `Linux, Security` (`@aiinterests`), und die Kategorie `Tech` kennt die Liste schon. Der Nutzer-Teil der Anfrage sieht so aus:

```
Categories: [Tech]
Interests: Linux, Security
Time: 2026-10-10 10:00 Saturday
Sources: S1=BBC World, S2=Guardian World, S3=Phoronix, S4=Hacker News
New:
1|S1|25 min ago|Magnitude 7.2 earthquake hits northern Japan, tsunami warning issued|Authorities urge residents of the coast to move inland.
2|S2|40 min ago|Strong earthquake shakes northern Japan, tsunami warning in force|Several aftershocks have been reported.
3|S3|3 h ago|Linux 6.14 released with a new scheduler|Linus Torvalds announced the release on Sunday.
4|S4|1 day ago|Show HN: my todo app in 200 lines|
```

Die Antwort des Modells, gekürzt auf das Wesentliche:

```json
{"items":[
 {"i":1,"c":"World","s":9,"u":"Strong quake in northern Japan, tsunami warning for the coast.","r":0,"h":"Major earthquake hits northern Japan","t":false,"k":"breaking"},
 {"i":2,"c":"World","s":7,"u":"Guardian reports the same quake and aftershocks.","r":1,"h":"Earthquake in northern Japan","t":false,"k":"standard"},
 {"i":3,"c":"Tech","s":5,"u":"","r":0,"h":"","t":false,"k":"standard"},
 {"i":4,"c":"Tech","s":2,"u":"","r":0,"h":"","t":false,"k":"standard"}]}
```

Story 2 verweist mit `r:1` auf Story 1: Es ist dasselbe Ereignis, die App merkt sich Story 1 als ihre Leitmeldung. Beide bleiben sichtbar. Danach rechnet SignalGrid selbst. Die beiden Erdbeben-Meldungen kommen aus verschiedenen Feeds, haben also `×2`, und jede ist jünger als sechs Stunden:

| Story | KI-Score | Quellen | Frische | Typ | effektiv |
|---|---|---|---|---|---|
| 1 Erdbeben (BBC) | 9 | +1 | +1 | breaking +1 | 12 → **10** |
| 2 Erdbeben (Guardian) | 7 | +1 | +1 | – | **9** |
| 3 Linux 6.14 | 5 | 0 | +1 | – | **6** |
| 4 Show HN | 2 | 0 | −2 (älter als 24 h) | – | 0 → **1** |

Mit `w` steht die Liste in dieser Reihenfolge, 10, 9, 6, 1. Die Statuszeile zeigt `AI 4 rated`, und in der Kopfzeile rechnet sich der Verbrauch dieses einen Aufrufs auf, etwa `in 1.4k out 0.2k`. Fiele der Aufruf aus, stünden die vier Stories mit der lokalen Heuristik (Abdeckung mal Frische, höchstens 7) in der Liste, und jede hätte einen Versuch weniger übrig.

**OpenAI einbinden.** Das Programm spricht die Chat-Completions-Schnittstelle an, also genügt ein API-Key von `platform.openai.com`. Der Key gehört nicht in die Konfiguration, wenn es sich vermeiden lässt. Am saubersten ist eine Umgebungsvariable:

```
setx OPENAI_API_KEY "sk-..."
```

`setx` gilt erst für neu gestartete Programme, SignalGrid also danach neu starten. Wer das nicht will, tippt in der App `:ai key sk-...`. Dann steht der Key im Klartext in `feeds.txt`. Die Einstellungen stehen als Direktiven in `%APPDATA%\SignalGrid\feeds.txt`:

```
@ai on
@aiurl https://api.openai.com/v1
@aimodel gpt-4o-mini
@ailang Deutsch
@aibatch 40
@aiage 36
@aiminscore 3
@aiinterests Linux, Security, Nim
@aiexclude fußball sport
```

Davon ist nur `@ai on` nötig, alles andere sind die Standardwerte (bis auf `@ailang`, das standardmäßig `English` ist). `@ailang` bestimmt die Sprache von Kategorie, Zusammenfassung und neutraler Überschrift. `@aiminscore 3` blendet bewertete Stories unter 3 aus, `@aiexclude` blendet Stories mit diesen Begriffen aus und schickt sie nie an die API. Die Datei nur bei geschlossenem Programm von Hand ändern, denn SignalGrid schreibt sie beim Beenden aus dem Speicher neu. Im laufenden Programm geht es ohne Risiko über die Befehle:

```
:ai on          einschalten (setzt die Versuche unbewerteter Stories zurück)
:ai key sk-...  Key speichern
:ai model gpt-4o
:ai status      Zustand und Modell in der Statuszeile
:ai rerate      die neuesten Stories noch einmal bewerten
```

Ob alles läuft, sieht man nach dem nächsten Refresh: In der Kopfzeile erscheint `AI gpt-4o-mini today in … out …`, die Liste bekommt die Spalte `AI`, und `w` sortiert danach. Steht stattdessen `AI: no key - local ranking` in der Statuszeile, hat das Programm den Key nicht gefunden, meist weil es vor `setx` gestartet wurde. Ein anderer Anbieter funktioniert über `@aiurl`, zum Beispiel ein lokaler Server mit `@aiurl http://localhost:11434/v1`. Er muss dieselbe Schnittstelle sprechen und `response_format` mit `json_schema` unterstützen. Dort genügt ein Platzhalter-Key wie `@aikey none`, weil das Programm ohne irgendeinen Key nichts sendet.

**Der Netzwerkaufruf blockiert nie.** Die Oberfläche läuft auf einem Thread. Der Request läuft auf einem eigenen, höchstens einer gleichzeitig, und meldet sich per Windows-Nachricht zurück. Der Thread bekommt alles als Wert mit und greift nie auf UI-Zustand zu. Weil sich die Liste während der Anfrage verändern kann, werden Ergebnisse über die Story-ID zugeordnet, nicht über Positionen. Das Muster stand schon im Programm, bei den Fetch-Workern. Ich habe es wiederverwendet, statt etwas Neues zu erfinden.

**Ehrliche Grenzen.** Bei einem Fehler zählt jede Story einen Versuch, nach zwei bleibt sie unbewertet, damit es keine Endlosschleife gibt. Der Key liegt im Klartext in `feeds.txt`, wie schon das Daemon-Token, und die Dokumentation sagt das offen. Was ich noch nicht habe, ist ein echter Durchlauf mit einem Key. Die Logik ist getestet, aber ob die Scores in der Praxis plausibel sortieren, zeigt erst der erste Refresh mit echten Feeds.

Gute Integration heißt hier, das Neue klein zu halten. Es bleibt abschaltbar, billig, nebenläufig und gegen Fehler gepanzert. Wo das Modell ausfällt, trägt das alte Programm weiter.
