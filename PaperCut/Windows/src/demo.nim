## Built-in sample edition (`--demo`): lets layout and rendering be verified without a network.
import std/[tables, times]
import model

const
  Sentences = [
    "Die Verhandlungen zogen sich bis in die Nacht, am Ende stand ein Kompromiss, den kaum jemand erwartet hatte.",
    "Beobachter sprechen von einem Wendepunkt, andere mahnen zur Vorsicht und verweisen auf die offenen Details.",
    "Nach Angaben der Veranstalter kamen mehr als zwölftausend Menschen, die Polizei sprach von deutlich weniger.",
    "Wer die Zahlen genauer betrachtet, erkennt ein Muster, das sich über mehrere Jahre hinweg verfestigt hat.",
    "„Wir haben unterschätzt, wie schnell sich die Lage ändern kann“, sagte eine Sprecherin am Montagmorgen.",
    "Für die Region bedeutet das zunächst vor allem eines: Planungssicherheit, die es lange nicht mehr gab.",
    "Kritiker bemängeln, dass die Finanzierung nur für die ersten drei Jahre gesichert sei und danach neu verhandelt werden müsse.",
    "Die Forscher untersuchten über einen Zeitraum von achtzehn Monaten mehrere hundert Proben und werteten sie anschließend aus.",
    "Im Hintergrund arbeiten Ingenieure seit Monaten an einer Lösung, die sich unauffällig in den Alltag einfügen soll.",
    "Es ist ein leiser Erfolg, der nicht in Schlagzeilen, sondern in kleinen, überprüfbaren Schritten sichtbar wird.",
    "Ob sich das Modell auf andere Länder übertragen lässt, ist unter Fachleuten allerdings umstritten.",
    "Am Abend zeigte sich dann, wie weit die Positionen tatsächlich noch auseinanderlagen.",
    "Die Preise für Energie sind im Vergleich zum Vorjahr gesunken, bleiben aber über dem langjährigen Durchschnitt.",
    "Zur Eröffnung sprachen der Bürgermeister, eine Vertreterin der Universität und ein Zeitzeuge, der die Anfänge noch miterlebt hat."]

proc para(seed, n: int): string =
  for i in 0 ..< n:
    if i > 0: result.add ' '
    result.add Sentences[(seed * 5 + i * 3 + i div 2) mod Sentences.len]

proc body(seed, paras, per: int): string =
  for paragraph in 0 ..< paras:
    if paragraph > 0: result.add "\n\n"
    result.add para(seed + paragraph * 7, per + (paragraph + seed) mod 3)

proc mk(id, title, teaser, pub, cat: string, role: ArticleRole, seed, paras, per: int,
        img: bool, score: float32, timestamp: int64): Article =
  Article(id: id, title: title, teaser: teaser, publisher: pub, category: cat, role: role,
          fullContent: body(seed, paras, per), url: "https://example.org/" & id, author: "",
          imageW: (if img: 1280 else: 0), imageH: (if img: 720 else: 0), score: score, publishedAt: timestamp)

proc demoEdition*(): Edition =
  let base = getTime().toUnix - 3 * 3600
  var articles: seq[Article]
  articles.add mk("a1", "Kompromiss in letzter Minute: Warum die Einigung länger hält, als viele glauben",
           "Nach einer durchverhandelten Nacht steht ein Abkommen, das beide Seiten als Erfolg verkaufen – die Details erzählen eine andere Geschichte.",
           "Tagesschau", "Politik", roleLeadStory, 1, 6, 4, true, 0.97, base)
  articles.add mk("a2", "Wohnen wird wieder teurer – aber nicht überall",
           "Neue Zahlen zeigen ein gespaltenes Bild: Während die Mieten in Großstädten anziehen, sinken sie in manchen Regionen.",
           "Spiegel", "Wirtschaft", roleSecondary, 2, 3, 3, true, 0.9, base - 900)
  articles.add mk("a3", "Ein Hafen, der nie schläft",
           "Reportage aus dem Containerterminal, wo Maschinen und Menschen im Schichtbetrieb den Welthandel am Laufen halten.",
           "Zeit Online", "Gesellschaft", roleSecondary, 3, 4, 3, true, 0.86, base - 1800)
  articles.add mk("a4", "Neuer Chip braucht nur ein Drittel des Stroms",
           "Ein Forschungsteam stellt eine Architektur vor, die Rechenaufgaben anders verteilt als bisherige Prozessoren.",
           "Heise", "Technik", roleSecondary, 4, 3, 3, false, 0.84, base - 2400)
  articles.add mk("a5", "Bundesliga: Der Spieltag in fünf Szenen",
           "Ein später Treffer, ein Platzverweis und die Frage, ob der Trainer bleibt.",
           "Kicker", "Sport", roleSecondary, 5, 2, 3, true, 0.8, base - 3000)
  articles.add mk("a6", "Das Klima der Städte: Was Bäume wirklich bringen",
           "Messungen aus drei Metropolen widerlegen einige Mythen und bestätigen andere.",
           "Deutschlandfunk", "Wissen", roleSecondary, 6, 3, 3, false, 0.78, base - 3600)
  articles.add mk("a7", "Die langsame Kunst des Lesens",
           "Warum uns Geschichten mit Anfang und Ende gut tun – ein Essay über Aufmerksamkeit in Zeiten der Dauerberieselung.",
           "Die Zeit", "Feuilleton", roleFeature, 7, 9, 5, true, 0.92, base - 7200)
  articles.add mk("a8", "Wie ein kleines Dorf zur Energiewende fand",
           "Zwei Jahre, drei Streitigkeiten, ein Windrad: Eine Langzeitbeobachtung aus der Uckermark.",
           "Süddeutsche", "Reportage", roleFeature, 8, 8, 5, false, 0.85, base - 8000)
  for i in 0 ..< 9:
    let titles = ["Regierung plant neue Regeln für Paketdienste", "Flughafen meldet Rekord bei Passagieren",
             "Museum zeigt bislang unbekannte Briefe", "Bahn: Neue Verbindung zwischen Leipzig und Prag",
             "Studie: Mehr Menschen arbeiten im Homeoffice", "Wetter: Goldener Oktober hält an",
             "Bibliothek eröffnet Nachtlesesaal", "Fähre fällt wegen Niedrigwasser aus",
             "Chorfestival lockt Gäste aus ganz Europa"][i]
    articles.add mk("b" & $i, titles, para(20 + i, 2), "Agentur", "", roleBrief, 9 + i, 1, 1, false, 0.5, base - 10000 - i * 300)
    articles[^1].fullContent = ""
  result.id = now().format("yyyy-MM-dd") & "-morning"
  result.editionType = etMorning
  result.createdAt = getTime().toUnix
  for article in articles:
    result.articles[article.id] = article
    result.order.add article.id
