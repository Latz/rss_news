"""Serves three dummy RSS feeds (fresh timestamps on every start) for screenshots: python demo.py
Then add http://127.0.0.1:8099/tag.xml, kurier.xml and technik.xml as feeds in Newsboard (gear icon -> Feeds).
Remove them afterwards; Ctrl+C stops the server."""
import os, email.utils, time, html, http.server, functools
here = os.path.dirname(os.path.abspath(__file__))
feeds = {
 "tag": ("Beispiel Tagesblatt", [
  ("Stadtrat beschliesst Ausbau des Radwegenetzes bis 2030", "Der Stadtrat hat am Abend mit grosser Mehrheit ein Paket beschlossen, das 40 Kilometer neue Radwege und sichere Kreuzungen vorsieht.", 12),
  ("Hochwasserwarnung fuer das Flusstal aufgehoben", "Nach tagelangem Regen sinken die Pegel wieder. Die Behoerden geben Entwarnung, Aufraeumarbeiten beginnen.", 55),
  ("Neue Studie: Vier-Tage-Woche steigert Zufriedenheit", "Eine Untersuchung mit 60 Unternehmen zeigt weniger Krankmeldungen und gleichbleibende Produktivitaet.", 130),
  ("Bahn meldet Rekord bei Fahrgastzahlen im Regionalverkehr", "Das Deutschlandticket und neue Verbindungen sorgen fuer einen deutlichen Zuwachs im Vergleich zum Vorjahr.", 200)]),
 "kurier": ("Demo Kurier", [
  ("Energieversorger kuendigt Solarpark mit 200 Megawatt an", "Auf einer ehemaligen Deponie soll einer der groessten Solarparks der Region entstehen. Baubeginn ist im Fruehjahr.", 25),
  ("Museum zeigt erstmals vollstaendige Sammlung des Malers", "Die Retrospektive vereint mehr als 150 Werke aus ueber dreissig Jahren und eroeffnet am Wochenende.", 80),
  ("Wetter: Sonniges Herbstwochenende nach nebligem Start", "Zum Wochenende steigen die Temperaturen auf bis zu 18 Grad, im Norden bleibt es teils wolkig.", 160),
  ("Uni startet kostenloses Programm fuer Quereinsteiger in der Pflege", "Das Angebot richtet sich an Berufswechsler und kombiniert Online-Kurse mit Praxisphasen.", 240)]),
 "technik": ("Muster Technik", [
  ("Neuer Open-Source-Browser verspricht deutlich weniger Speicherverbrauch", "Die erste stabile Version setzt auf eine schlanke Rendering-Engine und startet in unter einer Sekunde.", 40),
  ("Forscher praesentieren Akku mit doppelter Laufzeit", "Der Prototyp nutzt eine neue Elektrodenschicht und laesst sich in unter zehn Minuten laden.", 95),
  ("Test: Die besten kabellosen Kopfhoerer unter 100 Euro", "Wir haben zwoelf Modelle verglichen: Klang, Geraeuschunterdrueckung und Akkulaufzeit im Praxistest.", 170),
  ("Sicherheitsluecke in beliebter Router-Firmware geschlossen", "Ein Update behebt eine kritische Schwachstelle. Nutzer sollten die Firmware zeitnah aktualisieren.", 220)]),
}
now = time.time()
for key,(name,items) in feeds.items():
    x = ['<?xml version="1.0" encoding="utf-8"?><rss version="2.0"><channel>',
         f'<title>{name}</title><link>http://127.0.0.1:8099/{key}</link><description>{name}</description>']
    for i,(t,d,mins) in enumerate(items):
        img = '<enclosure url="http://127.0.0.1:8099/radweg.jpg" type="image/jpeg" length="1"/>' if (key,i)==('tag',0) else ''
        x.append(f'<item><title>{html.escape(t)}</title><link>http://127.0.0.1:8099/{key}/{i}</link><guid>{key}-{i}-{int(now)}</guid>'
                 f'<pubDate>{email.utils.formatdate(now-mins*60)}</pubDate><description>{html.escape(d)}</description>{img}</item>')
    x.append('</channel></rss>')
    open(os.path.join(here,key+".xml"),"w",encoding="utf-8").write("".join(x))
print("Serving on http://127.0.0.1:8099 - Ctrl+C to stop")
http.server.ThreadingHTTPServer(("127.0.0.1",8099), functools.partial(http.server.SimpleHTTPRequestHandler, directory=here)).serve_forever()
