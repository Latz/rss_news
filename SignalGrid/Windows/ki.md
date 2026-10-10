# Wie man eine KI in einen schlanken RSS-Reader einbindet

SignalGrid war bewusst klein gebaut: 330 KB, null Rechenlast im Leerlauf, Bewertung nur durch Zählen, wie viele unabhängige Quellen dasselbe Ereignis melden. Eine KI einzubinden hieß deshalb, ein Werkzeug zuzulassen, ohne den Charakter des Programms zu verlieren. Fast jede Entscheidung folgte aus dieser Spannung.

**Opt-in statt Standard.** Die KI ist standardmäßig aus. Wer `@ai on` setzt und einen Anbieter samt Key hinterlegt, schickt Überschriften, Teaser und Interessen an einen fremden Endpunkt. Das darf nie versehentlich passieren. Ohne Key, mit `@ai off` oder mit `--offline` bleibt SignalGrid, was es war. Der Fallback ist kein Notbehelf, sondern der Normalzustand.

**Ein Request pro Refresh.** Die Kosten eines Sprachmodells entstehen pro Token, also pro Aufruf und pro Wort. Alle neuen Stories gehen deshalb gebündelt in einer Anfrage hinaus, und jede ist auf eine Zeile verdichtet: `id|Quellenkürzel|Alter|Titel|Teaser`. Quellennamen werden zu `S1`, `S2`, und der Teaser ist auf 200 Zeichen beschnitten. Anzeigen erkennt ein lokaler Filter, bevor überhaupt ein Token ausgegeben wird. Jede Story wird nur einmal bewertet und mit ihrem Ergebnis im Cache abgelegt. Der statische Teil des Prompts steht vorn, damit der Anbieter ihn zwischenspeichern kann.

**Strukturierte Antworten.** Das Modell antwortet nach einem strikten JSON-Schema mit kurzen Schlüsseln (`i`, `s`, `c`, `r`, `u`, `h`, `t`, `k`). Es liefert Score, Kategorie, eine Zeile Zusammenfassung, eine neutrale Überschrift, einen Zeitlos-Marker und den Inhaltstyp. Dazu kommt eine `story_ref`, mit der es Berichte über dasselbe Ereignis zusammenfasst. Antworten sind trotzdem nie ganz verlässlich. Der Parser toleriert Markdown-Zäune, rettet bei abgeschnittenem JSON die vollständigen Einträge und verwirft unbekannte IDs. Scores werden auf 1 bis 10 begrenzt. Jeder Fehler endet als `ok = false`, nie als Absturz.

**Das Urteil bleibt gemischt.** Das Modell bewertet die Wichtigkeit, nicht die Aktualität. Die Gewichtung nach Frische, Quellenabdeckung und Inhaltstyp rechnet die App selbst aus. Die Frische wirkt stufenlos: Eine ganz neue Story bekommt +1, das schwindet bis sechs Stunden auf 0, und nach einem Tag sinkt es bis zu −2 bei 48 Stunden (zeitlose Stories ausgenommen). Zwei weitere Quellen heben die Story um bis zu zwei Punkte. Roundups sind auf 5 gedeckelt. So bleibt das alte `×N`-Signal erhalten und die KI ersetzt es nicht, sie ergänzt es. Unbewertete Stories erhalten eine lokale Heuristik, die höchstens 7 erreicht und damit unter sicheren KI-Bewertungen bleibt.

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
 {"i":1,"c":"World","s":9.35,"u":"Strong quake in northern Japan, tsunami warning for the coast.","r":0,"h":"Major earthquake hits northern Japan","t":false,"k":"breaking"},
 {"i":2,"c":"World","s":7.20,"u":"Guardian reports the same quake and aftershocks.","r":1,"h":"Earthquake in northern Japan","t":false,"k":"standard"},
 {"i":3,"c":"Tech","s":5.15,"u":"","r":0,"h":"","t":false,"k":"standard"},
 {"i":4,"c":"Tech","s":2.10,"u":"","r":0,"h":"","t":false,"k":"standard"}]}
```

Story 2 verweist mit `r:1` auf Story 1: Es ist dasselbe Ereignis, die App merkt sich Story 1 als ihre Leitmeldung. Beide bleiben sichtbar. Der Score kommt mit zwei Nachkommastellen, damit ähnlich wichtige Stories nicht gleichauf liegen. Danach rechnet SignalGrid selbst. Die beiden Erdbeben-Meldungen kommen aus verschiedenen Feeds, haben also `×2`. Die Stories sind 25 min, 40 min, 3 h und 30 h alt:

| Story | KI-Score | Quellen | Frische | Typ | intern | angezeigt |
|---|---|---|---|---|---|---|
| 1 Erdbeben (BBC) | 9.35 | +1 | +0.93 | breaking +1 | 12.28 → 10.00 | **10** |
| 2 Erdbeben (Guardian) | 7.20 | +1 | +0.89 | – | 9.09 | **9** |
| 3 Linux 6.14 | 5.15 | 0 | +0.50 | – | 5.65 | **6** |
| 4 Show HN | 2.10 | 0 | −0.50 (30 h alt) | – | 1.60 | **2** |

Intern rechnet und sortiert SignalGrid mit dem feinen Wert, die Oberfläche zeigt nur die gerundete ganze Zahl. Zwei Stories, die beide als `7` erscheinen, stehen deshalb trotzdem in einer festen Reihenfolge, nämlich nach dem Wert hinter dem Komma.

Mit `w` steht die Liste in dieser Reihenfolge, 10, 9, 6, 2. Die Fußzeile zeigt `AI <Modell>  4 rated`, und der Verbrauch dieses einen Aufrufs rechnet sich dort auf, etwa `today in 1.4k  out 0.2k`. Fiele der Aufruf aus, stünden die vier Stories mit der lokalen Heuristik (Abdeckung mal Frische, höchstens 7) in der Liste, und jede hätte einen Versuch weniger übrig.

**Einen Anbieter einbinden.** Im Programm ist kein Anbieter fest eingebaut, weder URL noch Modell noch der Name einer Key-Variable. Alles steht in `%APPDATA%/SignalGrid/feeds.txt`, und die mitgelieferte `feeds.txt` enthält die Beispiele unten zum Auskommentieren. Es gibt zwei Anfrage-Stile: `openai` (Chat Completions, den fast alle Anbieter und lokale Server sprechen) und `anthropic` (Messages-API mit `x-api-key`). Der Key kommt aus der Umgebungsvariable, die `@aikeyenv` nennt. Das ist die sauberste Lösung, denn er steht dann nicht in der Datei. Gesetzt wird sie zum Beispiel so, und das Programm muss danach neu gestartet werden:

```
setx OPENAI_API_KEY "sk-..."
```

Wer das nicht will, schreibt `@aikey <key>` oder tippt `:ai key <key>`. Dann steht der Key im Klartext in `feeds.txt`. Hier ein vollständiger Block je Anbieter. Jeder braucht nur diese Zeilen, alles andere hat einen Standardwert.

**OpenAI**

```
@ai on
@aiapi openai
@aiurl https://api.openai.com/v1
@aimodel gpt-4o-mini
@aikeyenv OPENAI_API_KEY
```

**Anthropic (Claude)**

```
@ai on
@aiapi anthropic
@aiurl https://api.anthropic.com/v1
@aimodel claude-haiku-5-5
@aikeyenv ANTHROPIC_API_KEY
```

**Mistral**

```
@ai on
@aiapi openai
@aiurl https://api.mistral.ai/v1
@aimodel mistral-small-latest
@aikeyenv MISTRAL_API_KEY
```

**Google Gemini** (über die OpenAI-kompatible Schnittstelle)

```
@ai on
@aiapi openai
@aiurl https://generativelanguage.googleapis.com/v1beta/openai
@aimodel gemini-2.0-flash
@aikeyenv GEMINI_API_KEY
@aijson object
```

**Groq**

```
@ai on
@aiapi openai
@aiurl https://api.groq.com/openai/v1
@aimodel llama-3.3-70b-versatile
@aikeyenv GROQ_API_KEY
@aijson object
```

**OpenRouter** (ein Zugang zu vielen Modellen, der Modellname hat die Form `anbieter/modell`)

```
@ai on
@aiapi openai
@aiurl https://openrouter.ai/api/v1
@aimodel anthropic/claude-haiku-5-5
@aikeyenv OPENROUTER_API_KEY
@aijson object
```

**Ollama** (lokal, ohne Konto und ohne Key; die Anfragen verlassen den Rechner nicht)

```
@ai on
@aiapi openai
@aiurl http://localhost:11434/v1
@aimodel llama3.1
@aikey none
@aijson object
```

`@aikey none` sendet gar keine Zugangsdaten, das Programm braucht aber irgendeinen Wert, um die KI als eingerichtet zu betrachten. `@aijson` steuert die strukturierte Ausgabe: `schema` (Standard) verlangt ein strenges JSON-Schema, `object` nur irgendein JSON-Objekt, `none` verlässt sich allein auf den Prompt. Meldet ein Server beim ersten Aufruf einen Fehler zu `response_format`, hilft `@aijson object` oder `none`. Das ist der einzige Unterschied, der zwischen den OpenAI-kompatiblen Anbietern wirklich zählt. Der Parser fängt auch freiere Antworten ab. Wer unsicher ist, beginnt mit `object`.

Die Modellnamen sind Beispiele und veralten, dort gehört ein aktueller Name hin. `@aimaxtokens` begrenzt die Antwortlänge (bei Anthropic Pflicht, Standard 4096), und `@aiheader Name: Wert` fügt einen Header hinzu, den ein Anbieter zusätzlich verlangt. Die Datei nur bei geschlossenem Programm von Hand ändern, denn SignalGrid schreibt sie beim Beenden aus dem Speicher neu. Im laufenden Programm gehen die Befehle `:ai on`, `:ai key`, `:ai model`, `:ai url`, `:ai api openai|anthropic`, `:ai status` und `:ai rerate`.

Ob alles läuft, sieht man nach dem nächsten Refresh: In der Fußzeile erscheint `AI <Modell>  N rated  today in … out …`, die Liste bekommt die Spalte `AI`, und `w` sortiert danach. Steht in der Statuszeile `AI: no url`, `no model` oder `no key`, fehlt genau das. Beim Key liegt es meist daran, dass das Programm vor `setx` gestartet wurde. Die Anthropic-Anbindung ist durch Tests der Anfrage und der Antwort abgedeckt, einen echten Aufruf habe ich damit noch nicht gemacht.

**Der Netzwerkaufruf blockiert nie.** Die Oberfläche läuft auf einem Thread. Der Request läuft auf einem eigenen, höchstens einer gleichzeitig, und meldet sich per Windows-Nachricht zurück. Der Thread bekommt alles als Wert mit und greift nie auf UI-Zustand zu. Weil sich die Liste während der Anfrage verändern kann, werden Ergebnisse über die Story-ID zugeordnet, nicht über Positionen. Das Muster stand schon im Programm, bei den Fetch-Workern. Ich habe es wiederverwendet, statt etwas Neues zu erfinden.

**Ehrliche Grenzen.** Bei einem Fehler zählt jede Story einen Versuch, nach zwei bleibt sie unbewertet, damit es keine Endlosschleife gibt. Der Key liegt im Klartext in `feeds.txt`, wie schon das Daemon-Token, und die Dokumentation sagt das offen. Was ich noch nicht habe, ist ein echter Durchlauf mit einem Key. Die Logik ist getestet, aber ob die Scores in der Praxis plausibel sortieren, zeigt erst der erste Refresh mit echten Feeds.

Gute Integration heißt hier, das Neue klein zu halten. Es bleibt abschaltbar, billig, nebenläufig und gegen Fehler gepanzert. Wo das Modell ausfällt, trägt das alte Programm weiter.
