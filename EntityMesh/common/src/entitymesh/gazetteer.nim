## Word lists for the rule-based entity extractor (English + German news). Everything is lower case except the
## entries of the alias tables that are written in capitals: those are acronyms and only match in capitals
## ("WHO" is the organisation, "who" and "Who" are not).
import std/[tables, strutils, sets, unicode]
import ./model

type Hit* = tuple[name: string, kind: EntityType]

const
  # "Canonical = alias; alias; ..." (the canonical name is an alias, too)
  locData = """
United States = US; USA; U.S.; U.S.A.; america; vereinigte staaten; united states of america
United Kingdom = UK; U.K.; britain; great britain; großbritannien; vereinigtes königreich
Canada = kanada
Mexico = mexiko
Brazil = brasilien
Argentina = argentinien
Colombia = kolumbien
Venezuela
Chile
Peru
Cuba = kuba
Ireland = irland
France = frankreich
Germany = deutschland
Italy = italien
Spain = spanien
Portugal
Netherlands = niederlande; holland
Belgium = belgien
Switzerland = schweiz
Austria = österreich
Poland = polen
Czechia = tschechien; czech republic
Hungary = ungarn
Romania = rumänien
Bulgaria = bulgarien
Greece = griechenland
Turkey = türkei; türkiye; turkiye
Sweden = schweden
Norway = norwegen
Denmark = dänemark
Finland = finnland
Estonia = estland
Latvia = lettland
Lithuania = litauen
Ukraine
Russia = russland
Belarus = weißrussland; weissrussland
Serbia = serbien
Croatia = kroatien
Slovakia = slowakei
Slovenia = slowenien
Greenland = grönland
China
Japan
South Korea = südkorea
North Korea = nordkorea
Taiwan
India = indien
Pakistan
Bangladesh
Afghanistan
Iran
Iraq = irak
Israel
Palestine = palästina
Gaza; gaza strip; gazastreifen
West Bank = westjordanland
Lebanon = libanon
Syria = syrien
Jordan = jordanien
Saudi Arabia = saudi-arabien
Qatar = katar
United Arab Emirates = UAE; vereinigte arabische emirate
Yemen = jemen
Egypt = ägypten
Libya = libyen
Sudan
Ethiopia = äthiopien
Nigeria
South Africa = südafrika
Kenya = kenia
Morocco = marokko
Algeria = algerien
Tunisia = tunesien
Australia = australien
New Zealand = neuseeland
Indonesia = indonesien
Vietnam
Thailand
Philippines = philippinen
Singapore = singapur
Malaysia
Myanmar
Hong Kong
Berlin
Brussels = brüssel
Paris
London
Moscow = moskau
Kyiv = kiew; kiev
Washington
New York = NYC; new york city
Los Angeles = LA
San Francisco
Silicon Valley
Beijing = peking
Shanghai
Tokyo
Seoul
New Delhi
Mumbai
Jerusalem
Tel Aviv
Tehran = teheran
Baghdad = bagdad
Damascus = damaskus
Cairo = kairo
Istanbul
Ankara
Rome = rom
Madrid
Vienna = wien
Zurich = zürich
Geneva = genf
Amsterdam
Warsaw = warschau
Prague = prag
Budapest
Munich = münchen
Hamburg
Frankfurt
Cologne = köln
Stuttgart
Düsseldorf
Dresden
Leipzig
Bavaria = bayern
Texas
California = kalifornien
Florida
Europe = europa
Asia = asien
Africa = afrika
Middle East = nahost; naher osten
Crimea = krim
Donbas
South China Sea = südchinesisches meer
Baltic Sea = ostsee
Black Sea = schwarzes meer
Arctic = arktis
England
Scotland = schottland
Wales
Northern Ireland = nordirland
"""
  locBulk = """San Diego; Chicago; Boston; Houston; Dallas; Atlanta; Seattle; Miami; Detroit; Philadelphia; Denver;
Phoenix; Las Vegas; San Jose; Austin; Portland; Minneapolis; Cleveland; Pittsburgh; Baltimore; New Orleans; Nashville;
Alabama; Alaska; Arizona; Arkansas; Colorado; Connecticut; Delaware; Georgia; Hawaii; Idaho; Illinois; Indiana; Iowa;
Kansas; Kentucky; Louisiana; Maine; Maryland; Massachusetts; Michigan; Minnesota; Mississippi; Missouri; Montana;
Nebraska; Nevada; New Hampshire; New Jersey; New Mexico; North Carolina; North Dakota; Ohio; Oklahoma; Oregon;
Pennsylvania; Rhode Island; South Carolina; South Dakota; Tennessee; Utah; Vermont; Virginia; West Virginia;
Wisconsin; Wyoming; Ontario; Quebec; Toronto; Vancouver; Montreal; Ottawa; Sydney; Melbourne; Dubai; Abu Dhabi;
Riyadh; Doha; Amman; Beirut; Kabul; Islamabad; Karachi; Lahore; Dhaka; Bangkok; Jakarta; Manila; Hanoi; Taipei;
Osaka; Kyoto; Nairobi; Lagos; Johannesburg; Cape Town; Addis Ababa; Khartoum; Tripoli; Tunis; Algiers; Rabat;
Lisbon; Barcelona; Milan; Naples; Athens; Sofia; Bucharest; Belgrade; Zagreb; Sarajevo; Vilnius; Riga; Tallinn;
Helsinki; Stockholm; Oslo; Copenhagen; Dublin; Edinburgh; Glasgow; Manchester; Liverpool; Birmingham;
Antwerp; Rotterdam; Lyon; Marseille; Bonn; Hannover; Nuremberg; Bremen; Essen; Dortmund; Mannheim; Karlsruhe;
Brandenburg; Saxony; Thuringia; Hesse; Mecklenburg; Rhineland; Westphalia; Odesa; Kharkiv; Mariupol;
Zaporizhzhia; Kherson; Bakhmut; Donetsk; Luhansk; Rafah; Khan Younis; Sanaa; Aden; Hodeidah; Basra; Mosul; Aleppo;
Isfahan; Kandahar; Kashmir; Tibet; Xinjiang; Mongolia; Kazakhstan; Uzbekistan; Armenia;
Azerbaijan; Moldova; Albania; Kosovo; Montenegro; Cyprus; Malta; Luxembourg; Liechtenstein; Monaco; Haiti;
Honduras; Guatemala; Nicaragua; Panama; Ecuador; Bolivia; Paraguay; Uruguay; Jamaica; Puerto Rico; Caribbean;
Pacific; Atlantic; Mediterranean; Red Sea; Strait of Hormuz; Persian Gulf; Gulf of Aden; Suez Canal; Panama Canal;
Capitol Hill; Wall Street; Hollywood; Manhattan; Brooklyn"""

  orgData = """
European Union = EU; europäische union
NATO = Nato
United Nations = UN; UNO; vereinte nationen
World Health Organization = WHO; weltgesundheitsorganisation
International Monetary Fund = IMF; internationaler währungsfonds
World Bank = weltbank
World Trade Organization = WTO; welthandelsorganisation
OPEC
European Central Bank = ECB; europäische zentralbank; ezb
Federal Reserve = Fed; the fed
Bundesbank
Pentagon
White House = weißes haus
Kremlin = kreml
Congress = kongress
Senate = senat
Bundestag
Bundesrat
Bundesregierung
Bundeswehr
Bundesverfassungsgericht
Supreme Court
European Commission = europäische kommission; eu-kommission
European Parliament = europäisches parlament; europaparlament
CDU
CSU
SPD
FDP
AfD
BSW
Hamas
Hezbollah = hisbollah
Taliban
FBI
CIA
NSA
DHS
SEC
FTC
EPA
NASA
ESA
BBC
CNN
Fox News = FOXNEWS; fox news digital
Reuters
UNESCO
UNICEF
UNHCR
Greenpeace
Amnesty International
Interpol
Europol
Eurostat
BaFin
Deutsche Bahn
Lufthansa
Siemens
BMW
Volkswagen = VW
Mercedes-Benz = mercedes
Porsche
Bosch
BASF
Bayer
SAP
Allianz
Rheinmetall = RHM
Deutsche Bank
Commerzbank
Deutsche Telekom = telekom
Tesla
Apple
Microsoft
Google
Alphabet
Amazon
Meta
Nvidia
Intel
AMD
Samsung
Huawei
TSMC
OpenAI
Anthropic
DeepMind
xAI
Netflix
Spotify
Uber
Airbnb
Boeing
Airbus
Lockheed Martin
Gazprom
Alibaba
Tencent
ByteDance
"""
  techData = """
ChatGPT
Gemini
Claude
Llama
Copilot
Linux
Windows
Android
iOS
macOS
iPhone
Python
Rust
Java
JavaScript
Kubernetes
Docker
Bitcoin
Ethereum
Starlink
PostgreSQL
SQLite
GitHub
Telegram
WhatsApp
Facebook
Instagram
YouTube
TikTok
Twitter
"""
  lawData = """
GDPR = DSGVO; datenschutz-grundverordnung
AI Act = EU AI Act; KI-Verordnung
Digital Markets Act = DMA
Digital Services Act = DSA
Cyber Resilience Act
Data Act
NIS2
Grundgesetz
Inflation Reduction Act
CHIPS Act
Patriot Act
Paris Agreement = pariser abkommen; paris accord
Geneva Convention = genfer konvention
Lisbon Treaty = vertrag von lissabon
Maastricht Treaty = vertrag von maastricht
"""

  firstNamesData = """
james john robert michael william david richard joseph thomas charles christopher daniel matthew anthony mark donald
steven paul andrew joshua kenneth kevin brian george timothy ronald edward jason jeffrey ryan jacob gary nicholas
eric jonathan stephen larry justin scott brandon benjamin samuel gregory alexander patrick frank raymond jack dennis
jerry tyler aaron jose adam nathan henry douglas zachary peter kyle noah ethan jeremy walter christian keith roger
terry austin sean gerald carl harold dylan arthur lawrence jordan jesse bryan billy bruce gabriel joe logan alan
juan albert willie elijah wayne randy vincent philip eugene russell bobby harry johnny howard elon jeff bill tim
sam sundar satya mark jensen lisa mary patricia jennifer linda elizabeth barbara susan jessica sarah karen nancy
margaret sandra ashley kimberly emily donna michelle carol amanda melissa deborah stephanie rebecca laura sharon
cynthia kathleen amy shirley angela helen anna brenda pamela nicole samantha katherine emma ruth christine
catherine debra rachel carolyn janet virginia maria heather diane julie joyce victoria kelly christina lauren
joan evelyn olivia judith megan cheryl andrea hannah martha jacqueline frances gloria ann teresa kathryn sara
janice jean alice madison doris abigail julia judy grace denise amber marilyn beverly danielle theresa sophia
marie diana brittany natalie isabella charlotte rose alexis kayla kamala hillary angela ursula christine
olaf bärbel friedrich annalena robert christian markus boris wolfgang hans peter klaus jürgen karl heinz horst
stefan thomas michael andreas frank uwe dieter bernd helmut gerhard angela sahra alice sarah saskia lars
jens kai tobias florian sebastian matthias oliver martin lukas jan felix max moritz leon niklas philipp
vladimir volodymyr wladimir emmanuel giorgia viktor xi narendra benjamin binyamin recep mohammed muhammad
ali ahmed mahmoud hassan fumio shinzo kim jair javier justin rishi keir boris theresa liz giuseppe mario
pedro antonio carlos luis miguel jorge fernando pablo sergio andrés roberto ricardo marco luca matteo
jean pierre françois nicolas laurent olivier alain michel jacques emmanuelle marine
"""
  titlesData = """
mr mrs ms miss dr prof professor herr frau sir lord lady president präsident präsidentin chancellor kanzler kanzlerin
bundeskanzler bundeskanzlerin bundespräsident minister ministerin ministerpräsident premier premierminister secretary
senator rep representative governor mayor bürgermeister ceo cfo cto chairman chairwoman vorstandschef chef founder
gründer king könig queen königin prince prinz princess prinzessin pope papst general admiral colonel oberst sprecher
spokesman spokeswoman spokesperson judge richter richterin attorney commissioner kommissar kommissarin ambassador
botschafter außenminister außenministerin finanzminister verteidigungsminister innenminister wirtschaftsminister
"""
  titleSuffixes = ["minister", "ministerin", "kanzler", "kanzlerin", "präsident", "präsidentin", "chef", "chefin",
                   "präsidenten", "ministers", "kanzlers", "chefs", "sprecher", "sprecherin"]

  stopData = """
the a an in on at for with and but or if as after before while when where this that these those it he she they we you
i his her their its our is are was were by from to of who what why how which some many more most other new no not now
today yesterday tomorrow here there however meanwhile according also still just even only both each every all any one
two three four five six seven eight nine ten first second last next since until during over under about against among
between into through without within despite because although though so then than yet already again once several such
der die das den dem des ein eine einen einem einer eines und aber oder wenn als auch nach vor bei mit von zu zum zur
im am um für auf aus an es er sie wir ihr ich du dies diese dieser dieses doch nur noch schon dann dort hier jetzt
heute gestern morgen laut wie was wer wo warum weil während damit dabei zudem außerdem insgesamt trotz seit bis
gegen ohne durch über unter zwischen sowie sondern denn deshalb daher dennoch jedoch allerdings nun bereits zunächst
immer wieder mehr weniger viele alle beide jede jeder jedes kein keine keinen neue neuer neues erste erster nach
monday tuesday wednesday thursday friday saturday sunday january february march april may june july august september
october november december montag dienstag mittwoch donnerstag freitag samstag sonntag januar februar märz mai juni
juli oktober dezember
i'm i've i'll i'd it's that's there's here's he's she's we're we've we'll we'd you're you've you'll you'd
they're they've they'll they'd don't doesn't didn't isn't aren't wasn't weren't won't wouldn't can't couldn't
shouldn't haven't hasn't hadn't let's what's who's
can could would shall should might must do does did has have had be been being am
everything something nothing anything everyone someone anyone nobody everybody anybody
see get make take go know say
"""
  nonEntityData = """
liveblog newsblog liveticker newsticker
german american chinese british european russian ukrainian french italian spanish japanese indian israeli iranian
turkish polish dutch swiss austrian canadian australian korean african asian arab muslim jewish christian english
deutsche deutscher deutsches deutschen amerikanische chinesische britische europäische russische ukrainische
französische italienische spanische japanische indische israelische iranische türkische polnische niederländische
schweizer österreichische republican republicans democrat democrats conservative liberal
mr mrs ms dr prof sen rep gov jr sr st inc corp ltd co vs bzw ca nr
image photo photos video videos watch read advertisement sponsored live update updates breaking exclusive opinion
analysis game games season story stories report reports click subscribe share comment comments copyright getty
jan feb mar apr jun jul aug sep sept oct nov dec saudi houthi-led
"""
  genericAcro = """
AI TV CEO CFO CTO COO PR OK PM AM IT ID EV GDP CPI IPO ETF USD EUR GBP FAQ PDF ESG KI USA's
"""
  legalData = "ag se gmbh inc inc. corp corp. corporation ltd ltd. llc plc co co. sa nv kgaa ohg kg spa ab oyj as asa"
  orgWordsData = """
group holding holdings bank ministry ministerium department agency commission kommission council rat party partei
union verband university universität institute institut foundation stiftung airlines airways motors systems
technologies labs pharma energy capital partners ventures authority behörde court gericht parliament parlament
senate army armee police polizei fund trust association organization organisation forum network media times post
news journal magazine zeitung rundschau bahn versicherung werke stadtwerke bundesamt amt kommando ausschuss
consortium alliance bureau administration regierung government cabinet kabinett
league liga bundesliga cup pokal series championship championships club baseball football basketball hockey
wrestling bowl
"""
  orgFirstData = "bank ministry ministerium department university universität federal bundes european europäische"
  locWordsData = """
river sea strait ocean island islands mountains county province valley bay kreis bezirk landkreis straße
"""
  lawWordsData = """
act law directive regulation treaty convention bill amendment accord gesetz verordnung richtlinie abkommen vertrag
"""
  speechData = """
said says say told tells sagte sagt erklärte erklärt meint meinte warnt warnte betonte betont fordert forderte
added adds argued argues warned warns announced announces according laut so
"""

  acqTrig = ["acquire", "acquisition", "takes over", "taken over", "took over", "buys ", "bought", "merge",
             "übernimmt", "übernahme", "übernommen", "übernahm", "kauft", "kaufte", "erwirbt", "erwarb", "fusion"]
  coopTrig = ["partner", "cooperat", "collaborat", "teams up", "team up", "joins forces", "alliance",
              "joint venture", "kooperation", "kooperiert", "zusammenarbeit", "arbeitet mit", "bündnis",
              "verbünd", "vereinbarung", "agreement with", "deal with"]
  critTrig = ["critic", "slams", "slammed", "accuses", "accused", "condemn", "blasts", "blames", "blamed",
              "attacks", "sues", "sued", "kritisier", "wirft", "verurteil", "rügt", "greift an", "verklagt",
              "klagt gegen", "beschuldigt", "warnt vor", "warns"]

proc wordSet(data: string): HashSet[string] =
  for w in data.split(Whitespace): (if w.len > 0: result.incl w)

let
  firstNames* = wordSet(firstNamesData)
  titles* = wordSet(titlesData)
  stopWords* = wordSet(stopData)
  nonEntity* = wordSet(nonEntityData)
  genericAcronyms* = wordSet(genericAcro)
  legalForms* = wordSet(legalData)
  orgWords* = wordSet(orgWordsData)
  orgFirst* = wordSet(orgFirstData)
  locWords* = wordSet(locWordsData)
  lawWords* = wordSet(lawWordsData)
  speechVerbs* = wordSet(speechData)

proc isAllCapsKey(text: string): bool =
  var letters = 0
  for character in text:
    if character in {'a'..'z'}: return false
    if character in {'A'..'Z'}: inc letters
  letters >= 2 and ' ' notin text

proc build(): Table[string, Hit] =
  proc addSection(data: string, kind: EntityType, t: var Table[string, Hit]) =
    for line in data.splitLines:
      let trimmedLine = line.strip
      if trimmedLine.len == 0: continue
      var canonical = trimmedLine
      var aliases: seq[string]
      let separator = trimmedLine.find('=')
      if separator >= 0:
        canonical = trimmedLine[0 ..< separator].strip
        for alias in trimmedLine[separator + 1 .. ^1].split(';'): (if alias.strip.len > 0: aliases.add alias.strip)
      else:
        let semi = trimmedLine.find(';')
        if semi >= 0:
          canonical = trimmedLine[0 ..< semi].strip
          for alias in trimmedLine[semi + 1 .. ^1].split(';'): (if alias.strip.len > 0: aliases.add alias.strip)
      aliases.add canonical
      for alias in aliases:
        let key = if isAllCapsKey(alias): alias else: unicode.toLower(alias)
        t[key] = (canonical, kind)
  addSection(locData, etLoc, result)
  for name in locBulk.split(';'):
    let n = name.strip
    if n.len > 0 and unicode.toLower(n) notin result: result[unicode.toLower(n)] = (n, etLoc)
  addSection(orgData, etOrg, result)
  addSection(techData, etTech, result)
  addSection(lawData, etLaw, result)

let aliasTable = build()

proc lookupAlias*(surface: string, allCaps: bool): (bool, Hit) =
  ## `surface` is the text as written; acronyms only match in capitals.
  var key = if allCaps: surface else: unicode.toLower(surface)
  if key in aliasTable: return (true, aliasTable[key])
  if allCaps:
    key = unicode.toLower(surface)
    # an all-caps spelling of a normal name, e.g. "NATO"/"OPEC" are listed in capitals already
    if key in aliasTable and not isAllCapsKey(surface): return (true, aliasTable[key])
  (false, ("", etOrg))

proc hasSuffixWord*(lower: string, suffixes: openArray[string]): bool =
  for suffix in suffixes:
    if lower.len > suffix.len and lower.endsWith(suffix): return true

proc isTitleToken*(lower: string): bool =
  lower in titles or hasSuffixWord(lower, titleSuffixes)

proc isLawCompound*(lower: string): bool =
  lower.len > 9 and (lower.endsWith("gesetz") or lower.endsWith("verordnung") or lower.endsWith("richtlinie"))

proc looksTech*(lower: string): bool =
  for prefix in ["gpt-", "llama-", "gemini-", "claude-"]:
    if lower.startsWith(prefix) and lower.len > prefix.len and lower[prefix.len] in {'0'..'9'}: return true

proc relationOf*(between: string): (bool, RelKind) =
  ## The first relation trigger in the (lower-cased) text between two entities.
  for trigger in acqTrig:
    if trigger in between: return (true, rkAcq)
  for trigger in coopTrig:
    if trigger in between: return (true, rkCoop)
  for trigger in critTrig:
    if trigger in between: return (true, rkCrit)
  (false, rkCo)
