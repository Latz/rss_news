# Weitere Quellen für PaperRadar (ohne nutzbaren Feed)

Stand 2026-10-17. Zusammenfassung einer Recherche, damit später ein Scraper/Adapter dafür gebaut werden kann.
**Geprüft** heißt: von mir selbst abgerufen. **Laut Quelle** heißt: nur gelesen, nicht nachgeprüft. Abrufe über
WebFetch (ein kleines Modell fasst die Seite zusammen), Feeds zusätzlich mit PaperRadars eigenem Parser.

## Schon angebunden (Feeds funktionieren, siehe README)

| Quelle | Feed |
|---|---|
| arXiv | `https://rss.arxiv.org/rss/<Kategorie>[+<Kategorie>]` |
| bioRxiv / medRxiv | `https://connect.biorxiv.org/biorxiv_xml.php?subject=<Fach\|all>` bzw. `connect.medrxiv.org/medrxiv_xml.php` |
| HAL (auch deutsch) | `https://api.archives-ouvertes.fr/search/?q=*:*&fq=language_s:de&...&wt=rss` (oder `wt=atom`) |

| PLOS ONE | `http://feeds.plos.org/plosone/PLoSONE` (Atom, 30 Einträge, geprüft); PDF aus der DOI (`journals.plos.org/plosone/article/file?id=<doi>&type=printable`, geprüft) |
| Frontiers | `https://www.frontiersin.org/journals/<slug>/rss` (geprüft mit `artificial-intelligence`, 20 Einträge); PDF aus der DOI (`frontiersin.org/articles/<doi>/pdf`, geprüft). Als Kategorie erscheint die Artikelart ("Review") |

| eLife | `https://elifesciences.org/rss/recent.xml` (50 Einträge, geprüft; der Feed aus `sites1.md` war 404); PDF aus der DOI (`cdn.elifesciences.org/articles/<n>/elife-<n>-v1.pdf`, geprüft). Auch Korrekturen stehen im Feed |
| Copernicus | `https://<journal>.copernicus.org/xml/rss2_0.xml` (geprüft mit acp und gmd, je 20 Einträge); PDF aus der DOI (`<j>.copernicus.org/articles/<band>/<seite>/<jahr>/<j>-<band>-<seite>-<jahr>.pdf`, geprüft) |
| Umwelt / Klima (Liste vom 2026-10-18, geprüft) | Copernicus BG und HESS (`bg.`/`hess.copernicus.org/xml/rss2_0.xml`, je 20), PLOS Climate (`journals.plos.org/climate/feed/atom`, 30; PDF aus der DOI), Frontiers Umweltwissenschaften (`/journals/environmental-science/rss`, 20), PBL Niederlande Klima/Biodiversität/Nachhaltigkeit (`pbl.nl/en/feed/topic/16|7|21/publication/rss.xml`, je 25, Berichte ohne PDF-Regel), arXiv `physics.ao-ph` und `q-bio.PE` (am Wochenende leer) |
| Informatik (Liste vom 2026-10-18, geprüft) | arXiv `cs`, `cs.AI`, `cs.LG`, `cs.CV`, `cs.NI`, `cs.HC` (`cs` ist die Obermenge, über 1000 Meldungen am Tag, in der Feed-Verwaltung abschaltbar), Frontiers Informatik (`/journals/computer-science/rss`, 20), PLOS Computational Biology (`journals.plos.org/ploscompbiol/feed/atom`, 30; die Adresse `feeds.plos.org/ploscompbiol/...` aus der Liste war 404 und ist keine Informatik, sondern Computerbiologie) |
| Open Data (Liste vom 2026-10-18, geprüft) | Scientific Data (`http://feeds.nature.com/sdata/rss/current`, RSS 1.0, 9 Einträge, wird vom Parser gelesen; **kein PDF-Link**: `<artikel-url>.pdf` liefert eine HTML-Seite), Copernicus ESSD (`essd.copernicus.org/xml/rss2_0.xml`, 20; PDF aus der DOI), arXiv `cs.IR` und `cs.DL` (am Wochenende leer; `cs.DB`/`cs.LG` waren schon drin) |
| Weitere (2026-10-18, geprüft, eingetragen) | ACM Computing Surveys, IEEE Xplore TOC (`/rss/TOC<Nummer>.XML`), JMLR, PeerJ (`peerj.com/articles/index.atom`), arXiv cs.CL/cs.RO/cs.DC/stat.ML, Nature Communications / Scientific Reports / Nature Machine Intelligence (`nature.com/<kürzel>.rss`), Science Advances und PNAS (`showFeed?type=etoc&feed=rss&jc=<kürzel>`), F1000Research, PLOS Biology/Medicine/Genetics (`journals.plos.org/<kürzel>/feed/atom`, PDF aus der DOI), bioRxiv Neurowissenschaften, EarthArXiv. Nature, Science, PNAS, IEEE, ACM, F1000: kein PDF-Link im Feed |

Suchfeeds: Springer `link.springer.com/search.rss?query=<Begriff>&facet-content-type=Article`, arXiv `export.arxiv.org/api/query?search_query=<Abfrage>&sortBy=submittedDate` (beide gelesen, beliebige Begriffe). Nur JSON, brauchen einen eigenen Abruf: OpenAlex, Crossref, Zenodo, DBLP. Nicht nutzbar: Cell, MDPI (403), BMC, ScienceDirect, OpenReview (404/HTML), PubMed ohne gespeicherte Suche, Papers with Code, Hugging Face, Semantic Scholar.
| Verlage, Liste vom 2026-10-18 (geprüft, eingetragen) | Nature (`feeds.nature.com/nature/rss/current`, 76), Science (`science.org/action/showFeed?type=etoc&feed=rss&jc=science`, 40), Science First Release (`science.org/rss/express.xml`, 13), Science Robotics (`...jc=scirobotics`, 4), SHARE/OSF (`share.osf.io/api/v2/feeds/atom/`, 80; der Parameter `q` wird ignoriert, es ist der Feed aller SHARE-Quellen, also OSF-Preprints wie PsyArXiv/SocArXiv gemischt mit anderen Repositorien). Kein PDF-Link im Feed. |

Aus der Verlagsliste **nicht** nutzbar: Oxford Academic `academic.oup.com/rss/site_1/1.xml` (404), APS `feeds.aps.org/rss/toc/PRL.xml` (404), PhilArchive/PhilPapers (404), BMC `<journal>.biomedcentral.com/articles/rss` (404), SSRN (500), Europe PMC (kein RSS, nur JSON-API), PsyArXiv/SocArXiv einzeln (nur die OSF-API, die JSON liefert), Wiley/IOP/RSC/ACM DL/Dimensions/Google Scholar (keine feste Feed-Adresse in der Liste).

**OpenAlex** (`api.openalex.org/works?search=...`, JSON, seit 2026-10-18 als Feed-Typ angebunden, siehe README). Ohne Schlüssel gilt ein kleines tägliches Budget je Netzwerk (Antwort 429 bei Überschreitung); jeder Such-Feed wird höchstens alle 6 Stunden gefragt.

Aus der Open-Data-Liste **nicht** nutzbar: Data Science Journal (CODATA) `datascience.codata.org/feed/` (404), MDPI Data (403), GigaScience `academic.oup.com/rss/site_5391/3141.xml` (404), ESSD unter `earth-system-science-data.net` (404, `essd.copernicus.org` geht). Zenodo, Figshare, Dataverse, GRO.data, openUMWELT: keine Feed-Adresse genannt (siehe Tabelle unten für Zenodo).

Aus der Informatikliste **nicht** übernommen: MDPI Algorithms/Computers/Sensors (403), PeerJ Computer Science (Cloudflare-Schutz, der Atom-Feed liefert eine Prüfseite), SciPost `scipost.org/rss/publications/` (lesbar, aber Physikjournale, kein Informatikfeed), TechRxiv, DBLP, Semantic Scholar (keine Feed-Adresse genannt).

Aus der Umweltliste **nicht** nutzbar: die ACP/HESS-Adressen `atmospheric-chemistry-and-physics.net` und `hydrology-and-earth-system-sciences.net` (404, die `*.copernicus.org`-Adressen gehen), `feeds.plos.org/plosclimate/PLOSClimate` (404), MDPI Atmosphere/Climate/Water/Sustainability (403 Bot-Schutz), Wuppertal Institut `wupperinst.org/rss/publikationen` (404), openUMWELT, oekom, EarthArXiv (keine Feed-Adresse genannt).

Aus `sites1.md` (Liste offener Zeitschriften-Feeds) **nicht** nutzbar, Stand 2026-10-17: eLife `elifesciences.org/rss/feed.xml` (404, aber `rss/recent.xml` geht, s. o.), MDPI `mdpi.com/rss` und `/rss/journal/<slug>` (403, Bot-Schutz), DOAJ `doaj.org/feed` (liefert neu aufgenommene *Zeitschriften*, keine Artikel).

## Offen: Anbieter ohne belegten Feed

| Anbieter | Fach / Sprache | Schnittstelle (Befund) | Hindernis / Stand |
|---|---|---|---|
| **Zenodo** | alle Fächer, gemischt | **Geprüft:** `https://zenodo.org/api/records?type=publication&subtype=preprint&sort=newest&size=3` liefert JSON (Titel, Datum, Sprache `eng`, DOI, `files`). Eine Abfrage mit `q=resource_type.type:...` lieferte 0 Treffer, die mit `type=`/`subtype=` funktioniert. OAI-PMH steht laut Navigation unter Developers. Kein RSS/Atom gefunden. | Kein Moderationsfilter: die Stichprobe enthielt Randtexte, ein Treffer hatte kein PDF angehängt (nur eine ZIP-Datei). Antwort sehr groß (365 000 Zeichen für 3 Records). Score und Filter müssen hart sein. |
| **SSOAR** (GESIS) | Sozialwissenschaften, deutsch + englisch | **Laut GESIS:** OAI-PMH unter `https://www.ssoar.info/OAIHandler/request`, Metadaten CC0, DSpace. Kein eigenes Preprint-Fach gefunden. | **Geprüft:** Feed- und OAI-Abruf werden vom Bot-Schutz **Anubis** abgewiesen ("Access Denied"). Freigabe vermutlich über admin@ssoar.info. |
| **PsychArchives** (ZPID, Trier) | Psychologie, deutsch + englisch | Nimmt Preprints an, DOI pro Eintrag, PsyDok ging 2022 darin auf. Laut Quelle DSpace. | **Geprüft:** `https://www.psycharchives.org/server/oai/request?verb=Identify` gab **404**. Die richtige OAI-/Feed-Adresse ist unbekannt (ZPID-Doku oder Seitenquelltext ansehen). |
| **OSF Preprints**: SocArXiv, PsyArXiv, EdArXiv, LawArXiv u. a. | je Fach, teils deutschsprachige Texte | **Laut Hilfeartikel:** Atom-Feed über die SHARE-Suche (Filter Quelle, dann Atom-Button). Der Artikel `help.osf.io/article/185-subscribe-to-preprint-rss-feeds` lieferte beim Abruf **404**. Die API `https://api.osf.io/v2/preprints/?filter[provider]=socarxiv&page[size]=3` lieferte **503** (zweimal). | Unklar, ob nur vorübergehend. API später erneut versuchen (JSON-API v2, Filter `provider`, `sort=-date_created`). SHARE-Feed-URL fehlt. |
| **engrXiv** | Ingenieurwissenschaften | **Laut Blog (2022):** nach dem Wechsel von OSF zu OPS ist der RSS-Link wieder auf der Startseite. Die Feed-URL steht nicht im Text. | URL unbekannt. OPS (Open Preprint Systems, PKP) hat meist einen Web-Feed-Gateway wie bei OJS (`/gateway/plugin/WebFeedGatewayPlugin/rss2`): **Vermutung, nicht getestet**. |
| **SciELO Preprints** | Lateinamerika, mehrsprachig | Läuft laut Quelle auf OPS (PKP), siehe engrXiv. | Nichts geprüft. |
| **TechRxiv** (IEEE) | Technik, Informatik | Kein Feed gefunden. | Startseite lieferte **403**. Laut Quelle moderierter Server. |
| **ChemRxiv** | Chemie | Laut Ankündigung (2017): offene API und OAI-PMH. Läuft auf Cambridge Open Engage. | Startseite **403**. Kein RSS belegt. |
| **Research Square** (Springer Nature) | alle Fächer | Kein Feed gefunden. | Nichts geprüft. |
| **Preprints.org** (MDPI) | alle Fächer | Offiziell kein Feed gefunden. Ein Drittanbieter (Feeder) listet einen Such-Feed, die Adresse ist nicht bestätigt. | Startseite **403**. |
| **SSRN** (Elsevier) | Wirtschaft, Recht, Sozialwissenschaften | RSS laut Support nur für Autorenseiten und Rankings, eJournals per E-Mail. Einzelne Institutionen bieten Feeds ihrer Working-Paper-Reihen. | Support-Seite `elsevier.support/ssrn/answer/what-are-rss-and-data-feeds-on-ssrn` lieferte beim Abruf **404** (die Aussage stammt aus der Suchzusammenfassung). Allgemeiner Feed nicht belegt. |

## Weitere Wege (nicht geprüft)

- **ZB MED / LIVIVO:** durchsucht seit September 2025 auch Preprints (Lebenswissenschaften); Projekt PIXLS (mit TH Köln).
- **GI Digital Library** (`dl.gi.de`, DSpace): deutsche Informatik-Tagungsbände (LNI, Informatik Spektrum), keine Preprints.
- **Hochschul- und Institutsrepositorien** (z. B. Fraunhofer publica, KITopen, TUprints, RWTH Publications): Namen aus eigener Kenntnis, **nicht recherchiert**.
- **Verzeichnisse zum Auffinden:** DOAPR (über 90 Preprint-Server), OpenDOAR, ROAR. Deutsche Leitfäden: Helmholtz-Handreichung zu Preprints, Pro OAR DE (Zenodo-DOI 10.5281/zenodo.15603096).

## Für den Scraper

Wo er in PaperRadar ansetzt (alles in `src/`):

- **Eingang:** ein `RawEntry` (`ingest.nim`) pro Fund, dann `storeEntries(db, scoreCfg, entries)`. Dabei werden Score, Gist und Speicherung erledigt. Die Autoren kommen aus `RawEntry.author` oder einer "Authors:"-Zeile im Text, die Kategorien aus `RawEntry.categories`.
- **Identität:** `identityKey` (arXiv-ID, dann DOI, dann HAL-ID, dann guid/Link/Titel). Eine neue Quelle sollte eine stabile ID liefern, damit Versionen verschmelzen.
- **PDF-Link:** `pdfUrlOf` leitet ihn ab. Für eine neue Quelle dort eine Regel ergänzen oder den Link im Text mitgeben. Ohne PDF-Link kein Vault-Download.
- **Kategorie:** `categoryFromFeed` (aus der Feed-URL), sonst leer. Für neue Quellen ein Kürzel wählen wie `hal.de`, sonst landet die Datei in `uncategorized`.
- **Sprache:** wird nicht gespeichert, der Scorer kennt Deutsch und Englisch (`defaultScoreConfig`, `~` = Stamm innerhalb von Komposita).
- **Höflichkeit:** der Downloader wartet 3 s zwischen Abrufen (arXivs Regel) und akzeptiert nur Antworten mit `%PDF-` bis 16 MB. Ein Scraper sollte robots.txt, Nutzungsbedingungen und einen erkennbaren User-Agent beachten. Anbieter mit Bot-Schutz (SSOAR) vorher um Freigabe bitten.
- **Der eigene Abruf** (`fetchAll`) liest nur RSS/Atom über feedcore. Ein Scraper wäre ein zweiter Abrufweg neben `fetchAll`, der ebenfalls `storeEntries` aufruft (auf einem Worker-Thread mit eigener Datenbankverbindung, wie `fetchMain`).
