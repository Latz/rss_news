## Core data model, Web-Mercator math, embedded gazetteer and the rule-based geo-parser.
import std/[math, strutils, tables]

type
  GeoPoint* = object
    lat*: float64
    lon*: float64

  GeoBoundingBox* = object
    minLat*, maxLat*: float64
    minLon*, maxLon*: float64

  ArticleLocation* = object
    point*: GeoPoint
    locationName*: string
    confidence*: float32      # 0.0 to 1.0
    isExplicitGeoRSS*: bool

  Article* = object
    id*: string
    title*: string
    teaser*: string
    url*: string
    publisher*: string
    publishedAt*: int64
    category*: string          # "Politik", "Verkehr", "Kultur", "Blaulicht", ...
    importanceScore*: int8     # 1 to 10
    location*: ArticleLocation
    readStatus*: bool
    bookmarked*: bool

  MapViewport* = object
    center*: GeoPoint
    zoomLevel*: float32
    bounds*: GeoBoundingBox

  TimeRange* = object
    startTime*: int64
    endTime*: int64

  ## Circular geofence (centre + radius). The brief's stub used 4-float boxes;
  ## circles cover the "Kassel + 25 km" use case directly and a box is derivable.
  Geofence* = object
    name*: string
    center*: GeoPoint
    radiusKm*: float64

  NewsRadarState* = object
    viewport*: MapViewport
    timeRange*: TimeRange
    activeTimeMarker*: int64
    isPlayingTimeline*: bool
    selectedArticleId*: string
    articles*: Table[string, Article]
    geofences*: seq[Geofence]

  Feed* = object
    name*: string
    url*: string
    home*: GeoPoint            # publisher HQ, used as low-confidence fallback
    regional*: bool            # regional publishers get distance weighting
    defaultCategory*: string

# ------------------------------------------------------------------ projection
const
  KasselLat* = 51.3127
  KasselLon* = 9.4797
  MinZoom* = 1.0'f32
  MaxZoom* = 18.0'f32

proc lonToX*(lon: float64): float64 = (lon + 180.0) / 360.0
proc latToY*(lat: float64): float64 =
  let latRad = clamp(lat, -85.0511, 85.0511) * PI / 180.0
  0.5 - ln(tan(PI / 4.0 + latRad / 2.0)) / (2.0 * PI)
proc xToLon*(x: float64): float64 = x * 360.0 - 180.0
proc yToLat*(y: float64): float64 =
  let n = PI - 2.0 * PI * y
  arctan(sinh(n)) * 180.0 / PI

proc worldPx*(zoom: float64): float64 = 256.0 * pow(2.0, zoom)

proc haversineKm*(first, second: GeoPoint): float64 =
  const R = 6371.0088
  let lat1 = first.lat * PI / 180.0
  let lat2 = second.lat * PI / 180.0
  let deltaLat = (second.lat - first.lat) * PI / 180.0
  let deltaLon = (second.lon - first.lon) * PI / 180.0
  let h = sin(deltaLat / 2) ^ 2 + cos(lat1) * cos(lat2) * sin(deltaLon / 2) ^ 2
  2 * R * arcsin(min(1.0, sqrt(h)))

proc metersPerPixel*(lat, zoom: float64): float64 =
  40075016.686 * cos(lat * PI / 180.0) / worldPx(zoom)

proc inAnyFence*(fences: openArray[Geofence], point: GeoPoint): bool =
  for fence in fences:
    if haversineKm(fence.center, point) <= fence.radiusKm: return true

# ------------------------------------------------------------------ categories
const
  Categories* = ["Politik", "Verkehr", "Blaulicht", "Kultur", "Wirtschaft", "Sport", "Wetter", "Allgemein"]

proc catIndex*(category: string): int =
  for i, n in Categories:
    if n == category: return i
  Categories.high

const catRules = [
  ("Blaulicht", @["Polizei", "Festnahme", "Feuerwehr", "Brand", "Unfall", "Einbruch", "Diebstahl", "Raub", "Überfall",
                  "Messer", "Tatverdächtig", "Vermisst", "Leiche", "Großeinsatz", "Staatsanwaltschaft", "Prozess",
                  "Anklage", "Gericht", "Verletzt", "Explosion", "Schüsse"]),
  ("Verkehr", @["Sperrung", "Stau", "Baustelle", "Bahn", "RegioTram", "Tram", "Bus", "NVV", "KVG", "Autobahn",
                "Verkehr", "Bahnhof", "Zug", "Flughafen", "Umleitung", "Straßenbahn", "Fahrplan", "Radweg", "A44",
                "A7", "A49", "A5", "Streik"]),
  ("Wetter", @["Wetter", "Unwetter", "Sturm", "Gewitter", "Hitze", "Starkregen", "Schnee", "Glatteis", "Hochwasser", "Frost"]),
  ("Sport", @["Fußball", "Huskies", "Bundesliga", "Spiel", "Turnier", "Handball", "Basketball", "Meisterschaft",
              "Trainer", "Sport", "Eintracht", "KSV", "Tor"]),
  ("Kultur", @["documenta", "Theater", "Konzert", "Ausstellung", "Festival", "Museum", "Kunst", "Kino", "Oper",
               "Musik", "Kultur", "Buch", "Lesung", "Film"]),
  ("Wirtschaft", @["Wirtschaft", "Unternehmen", "Firma", "Arbeitsplätze", "Insolvenz", "VW", "Volkswagen", "Umsatz",
                   "Börse", "Handel", "Preise", "Inflation", "Stellen", "Investition", "Industrie", "Mieten"]),
  ("Politik", @["Stadtverordnete", "Magistrat", "Oberbürgermeister", "Bürgermeister", "Landtag", "Bundestag",
                "Regierung", "Wahl", "Koalition", "Minister", "Partei", "CDU", "SPD", "Grüne", "FDP", "AfD",
                "Stadtrat", "Haushalt", "Kreistag", "Landrat", "Beschluss", "Gemeinde"]),
]

const urgentWords = ["Großbrand", "Großeinsatz", "Vollsperrung", "Tote", "Toter", "Todesopfer", "Explosion", "Amok",
                     "Evakuierung", "Unwetterwarnung", "Stromausfall", "Messerangriff", "Schüsse", "Schwerverletzt",
                     "Eilmeldung", "Sperrung", "Festnahme"]

proc classify*(title, teaser, hint: string): tuple[cat: string, importance: int8] =
  let text = title & " " & teaser
  var best = 0
  var cat = if hint.len > 0: hint else: "Allgemein"
  for (name, words) in catRules:
    var hits = 0
    for w in words:
      if text.contains(w): inc hits
    # title hits are worth double
    for w in words:
      if title.contains(w): inc hits
    if hits > best:
      best = hits
      cat = name
  var imp = 3
  if cat == "Blaulicht": imp += 1
  for w in urgentWords:
    if text.contains(w): imp += 2
  if title.len > 0 and title.endsWith("?"): imp -= 1
  if cat == "Sport" or cat == "Kultur": imp -= 1
  result = (cat, int8(clamp(imp, 1, 10)))

# ------------------------------------------------------------------ gazetteer
type
  PlaceKind* = enum pkRegion, pkCity, pkDistrict, pkLandmark, pkInfra
  Place* = object
    names*: seq[string]
    pt*: GeoPoint
    kind*: PlaceKind
    minZoom*: float32        # zoom level from which the map draws its label

# name;alias|lat|lon|kind|minZoom     kind: R region, C city, D district, L landmark, I infra
const gazData = """
Berlin|52.52|13.40|C|3.5
Hamburg|53.55|10.00|C|3.5
München;Muenchen|48.14|11.58|C|3.5
Köln;Koeln|50.94|6.96|C|3.5
Frankfurt;Frankfurt am Main|50.11|8.68|C|3.5
Stuttgart|48.78|9.18|C|4
Düsseldorf|51.23|6.78|C|4
Dortmund|51.51|7.47|C|4
Leipzig|51.34|12.37|C|4
Dresden|51.05|13.74|C|4
Hannover;Hanover|52.37|9.73|C|4
Bremen|53.08|8.80|C|4
Nürnberg|49.45|11.08|C|4
Kassel;Cassel|51.3127|9.4797|C|4
Göttingen;Goettingen|51.54|9.93|C|6
Fulda|50.55|9.68|C|6
Marburg|50.81|8.77|C|6
Gießen;Giessen|50.58|8.67|C|6
Darmstadt|49.87|8.65|C|6
Wiesbaden|50.08|8.24|C|6
Mainz|50.00|8.27|C|6
Offenbach|50.10|8.76|C|6.5
Hanau|50.13|8.92|C|6.5
Paderborn|51.72|8.75|C|6
Bielefeld|52.02|8.53|C|6
Münster|51.96|7.63|C|6
Bonn|50.73|7.10|C|6
Koblenz|50.36|7.59|C|6.5
Trier|49.76|6.64|C|6.5
Erfurt|50.98|11.03|C|5.5
Eisenach|50.98|10.32|C|7
Magdeburg|52.13|11.63|C|5.5
Schwerin|53.63|11.41|C|6
Rostock|54.09|12.14|C|5.5
Kiel|54.32|10.14|C|5.5
Potsdam|52.40|13.07|C|6
Saarbrücken|49.24|6.99|C|5.5
Karlsruhe|49.01|8.40|C|5.5
Mannheim|49.49|8.47|C|5.5
Heidelberg|49.40|8.67|C|6.5
Freiburg|47.99|7.85|C|5.5
Würzburg|49.79|9.95|C|6
Baunatal|51.2585|9.4167|C|8.5
Vellmar|51.3453|9.4748|C|9
Fuldatal|51.39|9.53|C|9
Lohfelden|51.29|9.53|C|9.5
Fuldabrück|51.265|9.55|C|9.5
Niestetal|51.33|9.575|C|9.5
Kaufungen|51.285|9.615|C|9
Helsa|51.29|9.70|C|9.5
Espenau|51.40|9.40|C|9.5
Ahnatal|51.35|9.38|C|9.5
Schauenburg|51.30|9.33|C|9.5
Zierenberg|51.368|9.29|C|9.5
Calden|51.40|9.38|C|9.5
Hann. Münden;Hannoversch Münden;Münden|51.417|9.65|C|8.5
Witzenhausen|51.34|9.86|C|8.5
Hofgeismar|51.49|9.38|C|8.5
Bad Karlshafen|51.64|9.45|C|9
Wolfhagen|51.325|9.17|C|8.5
Volkmarsen|51.41|9.11|C|9
Warburg|51.49|9.14|C|8.5
Melsungen|51.13|9.55|C|8.5
Felsberg|51.11|9.42|C|9
Fritzlar|51.13|9.27|C|8.5
Homberg (Efze);Homberg|51.03|9.40|C|8.5
Schwalmstadt|50.92|9.20|C|8.5
Bad Wildungen|51.12|9.12|C|8.5
Korbach|51.27|8.87|C|8
Bad Arolsen|51.38|9.02|C|9
Frankenberg (Eder);Frankenberg|51.06|8.80|C|8.5
Eschwege|51.19|10.05|C|8
Bebra|50.97|9.79|C|9
Rotenburg an der Fulda;Rotenburg|50.99|9.73|C|9
Bad Hersfeld|50.87|9.70|C|7.5
Wilhelmshöhe;Bad Wilhelmshöhe|51.315|9.40|D|11
Harleshausen|51.33|9.38|D|12
Kirchditmold|51.33|9.44|D|12
Rothenditmold|51.33|9.465|D|12
Nordstadt|51.326|9.50|D|12
Vorderer Westen|51.312|9.465|D|12
Wehlheiden|51.304|9.455|D|12.5
Süsterfeld|51.30|9.435|D|12.5
Oberzwehren|51.29|9.43|D|12.5
Niederzwehren|51.29|9.45|D|12.5
Bettenhausen|51.31|9.53|D|12
Waldau|51.285|9.565|D|12.5
Forstfeld|51.29|9.505|D|12.5
Unterneustadt|51.31|9.50|D|12.5
Fasanenhof|51.295|9.525|D|13
Nordshausen|51.275|9.465|D|13
Hauptbahnhof Kassel;Kassel Hauptbahnhof;Kassel Hbf;Hbf Kassel;Kulturbahnhof|51.3187|9.4885|L|13.5
Bahnhof Wilhelmshöhe;Kassel-Wilhelmshöhe|51.3125|9.4465|L|13
Herkules;Bergpark Wilhelmshöhe|51.3166|9.3884|L|13
Schloss Wilhelmshöhe|51.3148|9.403|L|14
Fridericianum;documenta|51.312|9.4795|L|14
Friedrichsplatz|51.3126|9.4798|L|14
Königsplatz|51.3145|9.486|L|14
Rathaus Kassel|51.315|9.485|L|14.5
Karlsaue|51.3045|9.499|L|14
Universität Kassel;Uni Kassel|51.3225|9.5055|L|14
Auestadion|51.304|9.503|L|14.5
Flughafen Kassel-Calden;Kassel Airport;Flughafen Calden|51.408|9.377|L|11
VW-Werk Baunatal;Volkswagen-Werk Baunatal;VW-Werk|51.253|9.426|L|12
Edersee|51.18|9.06|L|9.5
Kellerwald|51.10|9.02|L|9.5
Reinhardswald|51.50|9.50|L|9.5
Kaufunger Wald|51.30|9.72|L|10
Hoher Meißner;Meißner|51.22|9.85|L|10
Habichtswald|51.30|9.35|L|10
RegioTram|51.313|9.485|I|13
NVV;KVG;Kasseler Verkehrs-Gesellschaft|51.3185|9.488|I|13.5
A44|51.33|9.28|I|10
A7|51.27|9.58|I|9.5
A49|51.12|9.30|I|10
A5|50.35|8.78|I|9.5
A66|50.20|9.20|I|9.5
A3|50.05|8.50|I|9.5
A4|50.97|10.30|I|9.5
A45|50.50|8.60|I|9.5
Nordhessen|51.20|9.40|R
Osthessen|50.60|9.70|R
Südhessen|49.90|8.70|R
Mittelhessen|50.60|8.70|R
Rhein-Main;Rhein-Main-Gebiet|50.05|8.60|R
Landkreis Kassel;Kreis Kassel|51.30|9.35|R
Schwalm-Eder-Kreis;Schwalm-Eder|51.00|9.30|R
Werra-Meißner-Kreis;Werra-Meißner|51.20|9.90|R
Waldeck-Frankenberg|51.20|8.90|R
Hersfeld-Rotenburg|50.90|9.75|R
Hessen|50.65|9.05|R
Nordrhein-Westfalen;NRW|51.45|7.55|R
Niedersachsen|52.80|9.00|R
Thüringen|50.90|11.00|R
Bayern|48.95|11.40|R
Baden-Württemberg|48.60|9.00|R
Rheinland-Pfalz|49.90|7.40|R
Sachsen-Anhalt|51.90|11.70|R
Sachsen|51.00|13.20|R
Schleswig-Holstein|54.20|9.80|R
Mecklenburg-Vorpommern|53.80|12.50|R
Brandenburg|52.40|13.00|R
Saarland|49.40|6.95|R
Deutschland;Bundesrepublik|51.20|10.40|R
"""

var gazetteer*: seq[Place]

proc loadGazetteer*() =
  gazetteer.setLen(0)
  for line in gazData.splitLines():
    if line.len == 0: continue
    let parts = line.split('|')
    if parts.len < 4: continue
    var place = Place(names: parts[0].split(';'),
                   pt: GeoPoint(lat: parseFloat(parts[1]), lon: parseFloat(parts[2])))
    case parts[3]
    of "R": place.kind = pkRegion
    of "C": place.kind = pkCity
    of "D": place.kind = pkDistrict
    of "L": place.kind = pkLandmark
    else: place.kind = pkInfra
    place.minZoom = if parts.len > 4: parseFloat(parts[4]).float32 else: 99.0'f32
    gazetteer.add place

# 4-digit PLZ prefixes (Nordhessen)
const plzPrefix = [
  ("3411", "Kassel", 51.3127, 9.4797), ("3412", "Kassel", 51.3127, 9.4797), ("3413", "Kassel", 51.3127, 9.4797),
  ("3422", "Baunatal", 51.2585, 9.4167), ("3424", "Vellmar", 51.3453, 9.4748),
  ("3423", "Fuldatal", 51.39, 9.53), ("3425", "Lohfelden", 51.29, 9.53),
  ("3426", "Niestetal", 51.33, 9.575), ("3427", "Fuldabrück", 51.265, 9.55),
  ("3426", "Kaufungen", 51.285, 9.615),
]

const kindBase: array[PlaceKind, float32] = [0.42'f32, 0.80, 0.86, 0.92, 0.62]

proc isWordChar(character: char): bool = character.isAlphaNumeric or character.ord >= 128

proc matchAt(text, name: string, adj: bool): bool =
  ## Case-sensitive match of `name` with word boundaries. For cities/districts the German
  ## adjective/genitive endings ("Kasseler", "Kassels") are accepted.
  var start = 0
  while true:
    let i = text.find(name, start)
    if i < 0: return false
    start = i + 1
    if i > 0 and isWordChar(text[i-1]): continue
    var endPos = i + name.len
    if endPos >= text.len or not isWordChar(text[endPos]): return true
    if adj:
      if text.continuesWith("er", endPos) or text.continuesWith("es", endPos): endPos += 2
      elif text.continuesWith("s", endPos): endPos += 1
      elif text.continuesWith("e", endPos): endPos += 1
      if endPos >= text.len or not isWordChar(text[endPos]): return true

proc locate*(feed: Feed, title, teaser, tags: string): ArticleLocation =
  ## Gazetteer lookup with confidence scoring + publisher distance weighting.
  var bestScore = -1.0'f32
  var bestLen = 0
  var best: ptr Place = nil
  var bestName = ""
  for place in gazetteer.mitems:
    let adj = place.kind in {pkCity, pkDistrict}
    for n in place.names:
      let inTitle = matchAt(title, n, adj)
      let inTeaser = (not inTitle) and matchAt(teaser, n, adj)
      let inTags = (not inTitle and not inTeaser) and tags.len > 0 and matchAt(tags, n, adj)
      if not (inTitle or inTeaser or inTags): continue
      var score = kindBase[place.kind]
      if inTeaser: score -= 0.12
      elif inTags: score -= 0.20
      if feed.regional:
        let distance = haversineKm(place.pt, feed.home)
        if distance < 60: score += 0.05
        elif distance > 300: score -= 0.15
      if score > bestScore or (score == bestScore and n.len > bestLen):
        bestScore = score; bestLen = n.len; best = addr place; bestName = n
  # postal codes
  let blob = title & " " & teaser
  var i = 0
  while i + 5 <= blob.len:
    if blob[i] == '3' and blob[i+1] == '4' and (i == 0 or not blob[i-1].isDigit) and
       blob[i+2].isDigit and blob[i+3].isDigit and blob[i+4].isDigit and
       (i + 5 == blob.len or not blob[i+5].isDigit):
      let pre = blob[i ..< i+4]
      for (p, nm, la, lo) in plzPrefix:
        if p == pre and 0.78'f32 > bestScore:
          bestScore = 0.78; best = nil
          result = ArticleLocation(point: GeoPoint(lat: la, lon: lo), locationName: nm & " (PLZ)",
                                   confidence: 0.78'f32)
          bestLen = 1000
          break
    inc i
  if bestLen == 1000:
    return
  if best != nil:
    result = ArticleLocation(point: best[].pt, locationName: bestName,
                             confidence: clamp(bestScore, 0.05'f32, 0.99'f32))
  else:
    result = ArticleLocation(point: feed.home, locationName: feed.name & " (Verlagsort)", confidence: 0.2'f32)
