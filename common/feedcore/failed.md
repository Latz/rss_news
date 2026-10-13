# Failed feeds

Source: `feeds.opml`, tested 2026-10-12 16:21 with feedcore (116 s).

| Feeds | OK | Unparsable | Unreachable / HTTP error |
|---|---|---|---|
| 1159 | 913 (22 without items) | 48 | 198 |

## Not parsable (48)

The server answered with HTTP 200, but the body is not a usable RSS/Atom feed.

| Feed | URL | Reason |
|---|---|---|
| Zoom Blog | https://www.zoom.com/en/blog/?categories=developerfeed/&page=1&pageSize=9&sort=newest | not a feed: HTML page |
| [Untitled] | https://hackr.io/blog/best-vscode-extensions | unrecognized feed format (root: <script>) |
| [Untitled] | https://blog.cwa.me.uk/2023/01/24/the-morning-brew-3630/ | not a feed: HTML page (advertises feed: https://blog.cwa.me.uk/feed/) |
| [Untitled] | https://blog.cwa.me.uk/2022/10/14/the-morning-brew-3564/ | not a feed: HTML page (advertises feed: https://blog.cwa.me.uk/feed/) |
| [Untitled] | https://blog.cwa.me.uk/2023/01/31/the-morning-brew-3635/ | not a feed: HTML page (advertises feed: https://blog.cwa.me.uk/feed/) |
| [Untitled] | https://www.lebensmittelzeitung.net/service/rss/ | not a feed: HTML page (advertises feed: /news/feed/) |
| Arek Nawo | https://areknawo.com/rss/ | not a feed: HTML page |
| Articles | http://feeds.feedburner.com/dangerousminds/dot/net | not a feed: HTML page |
| Best Classic Bands | https://bestclassicbands.com/ | not a feed: HTML page (advertises feed: https://bestclassicbands.com/feed/) |
| Blog – CatsWhoCode | http://feeds.feedburner.com/catswhocode | not a feed: HTML page (advertises feed: https://catswhocode.com/feed/) |
| Cleopatra Records Store | https://cleorecs.com/store/feed/ | not a feed: HTML page |
| codediesel | https://codediesel.com/feed/ | not a feed: HTML page |
| Devlounge - Homepage Feed | http://feeds.feedburner.com/Devlounge | unrecognized feed format (root: <status>) |
| Dilbert Daily Strip | https://linktr.ee/scottadams | not a feed: HTML page |
| DMSG, Bundesverband e.V. | https://www.dmsg.de/news?type=9818 | empty response |
| FreeFrontend | https://freefrontend.com/index.xml | unrecognized feed format (root: <urlset>) |
| GeeksforGeeks | https://www.geeksforgeeks.org/ | not a feed: HTML page |
| Hardbrakers | https://www.instagram.com/hardbrakers/ | not a feed: HTML page |
| Herding Lions | https://benmccormick.org/feed.json | not a feed: JSON (JSON Feed is not supported) |
| In Your Ears Netlabel | https://www.iyelabel.com/feed/ | not a feed: HTML page |
| James Webb Space Telescope | https://blogs.nasa.gov/webb/feed/ | not a feed: HTML page (advertises feed: https://science.nasa.gov/feed/) |
| Joseph Scott | https://josephscott.org/index.html | not a feed: HTML page (advertises feed: /feed.xml) |
| jsfree.org RSS Feed | https://jsfree.org/index.rss | not a feed: HTML page (advertises feed: https://api.cryptoguiding.com/v1/rss) |
| Kreislauf | https://kreislauf.org/feed/ | not a feed: HTML page |
| MindsDB | https://mindsdb.com/feed | not a feed: HTML page |
| Nanobot Rock | https://nanobotrock.com/feed | empty response |
| nextpit | https://www.nextpit.com/feed/main.xml | not a feed: HTML page (advertises feed: https://www.inside-digital.de/feed) |
| noupe | https://www.noupe.com/feed | not a feed: HTML page (advertises feed: https://www.noupe.com/magazine/feed) |
| PerezBox | https://perezbox.com/feed/ | not a feed: HTML page |
| Phpflow.com | https://www.phpflow.com/feed/ | not a feed: HTML page |
| ReactScript | http://feeds.feedburner.com/ReactjsComponents | not a feed: HTML page |
| reframe[Tech] | https://algorithmenethik.de/feed/ | not a feed: HTML page |
| REGGAE STEADY SKA | https://reggae-steady-ska.com/feed/ | unrecognized feed format (root: <status>) |
| Sad and Useless Humor | https://www.sadanduseless.com/feed/ | not a feed: HTML page |
| Scientists For Future – Kassel | https://s4f-kassel.de/feed/ | not a feed: HTML page |
| Scotch | https://www.digitalocean.com/community | not a feed: HTML page |
| Serious Eats | https://www.seriouseats.com/feeds/google-news | unrecognized feed format (root: <urlset>) |
| South River Technologies | https://southrivertech.com/ | not a feed: HTML page |
| SPOT media & film | https://the-spot-mediafilm.com/feed/ | not a feed: HTML page |
| Strava | https://stories.strava.com/ | not a feed: HTML page |
| The Life-Sized City Blog | https://copenhagenize.com/feeds/posts/default | not a feed: HTML page |
| The ReadMe Blog | https://blog.readme.com/rss/ | not a feed: HTML page |
| thenewcode.com | https://thenewcode.com/feed.html | empty response |
| theunderground.blog | https://theunderground.blog/feed.xml | not a feed: HTML page |
| toscho.design | https://toscho.de/ | not a feed: HTML page |
| UpRide.cc – Make Cycling Safer | https://upride.cc/feed/ | not a feed: HTML page |
| WordPress.com News | https://wordpress.com/blog/2007/07/09/feed-oddities/ | not a feed: HTML page (advertises feed: https://wordpress.com/blog/feed/) |
| {'rendered': 'Home'} | https://sumikai.com/wp-json/wp/v2/pages/49349 | not a feed: JSON (JSON Feed is not supported) |

## Not reachable (198)

No usable answer: HTTP error status, DNS/connect/TLS failure or timeout.

| Feed | URL | Reason |
|---|---|---|
| - EAT CLUB | https://www.eatclub.de/feed/ | WinHttpSendRequest failed (error 12175) |
| /r/ReactJS - The Front Page of React | https://www.reddit.com/r/reactjs/.rss | HTTP 429 |
| 2ality – JavaScript and more | http://feeds.feedburner.com/2ality | HTTP 404 |
| 34-magazin.de | https://34-magazin.de/feed/ | HTTP 500 |
| [Untitled] | https://jamescalbraith.com/feed/ | WinHttpSendRequest failed (error 12029) |
| [Untitled] | https://www.laverna.net/rss.php | HTTP 500 |
| AIPornhub | https://www.reddit.com/r/AIpornhub/.rss | HTTP 429 |
| Alan Cross' A Journal of Musical Things | https://www.ajournalofmusicalthings.com/feed/ | HTTP 403 |
| Alles Rund um Kassel! | https://www.reddit.com/r/Kassel/.rss | HTTP 429 |
| Analytics Platform – Matomo | https://matomo.org/feed/ | WinHttpSendRequest failed (error 12007) |
| Anna’s Blog | https://annas-archive.li/blog/rss.xml | WinHttpSendRequest failed (error 12007) |
| Ardamis | http://www.ardamis.com/feed/ | WinHttpSendRequest failed (error 12007) |
| Articles on Marcus Kober | https://marcuskober.com/blog/index.xml | HTTP 404 |
| Austin Passy | https://austin.passy.co/feed/ | HTTP 403 |
| Avada Nutritionist | http://frische-zitronen.de/feed/ | HTTP 404 |
| Balsamiq Company News | https://balsamiq.com/company/news/feed/ | HTTP 403 |
| Banner Blog | https://bannerblog.dev/feed/?type=rss | WinHttpSendRequest failed (error 12007) |
| Barn2 Plugins | https://barn2.com/feed/ | HTTP 403 |
| berlin-fahrrad.city | https://berlin-fahrrad.city/feed/ | WinHttpSendRequest failed (error 12007) |
| BetaNews | https://betanews.com/feed/ | WinHttpSendRequest failed (error 12175) |
| bicycling | https://www.reddit.com/r/bicycling/.rss | HTTP 429 |
| Bike Citizens | https://www.bikecitizens.net/de/feed/ | HTTP 404 |
| bike-a-razzi | http://bikearazzi.de/feed/ | WinHttpSendRequest failed (error 12007) |
| Blog - TechMagic | https://blog.techmagic.co/rss/ | WinHttpSendRequest failed (error 12002) |
| Blog by Fauna Inc | https://fauna.com/blog/feed | WinHttpSendRequest failed (error 12002) |
| BloggingPro | https://www.bloggingpro.com/feed/ | HTTP 403 |
| Bored Eyes | https://www.boredeyes.com/feed/ | HTTP 404 |
| breadNET | https://breadnet.co.uk/rss/ | HTTP 404 |
| Bretz Wohnträume GmbH | https://bretz.de/feed | HTTP 404 |
| Brice Wilson | https://www.bricewilson.net/feed.xml | WinHttpSendRequest failed (error 12002) |
| buecher-magazin.de | https://buecher-magazin.de/rss/feed.xml | WinHttpSendRequest failed (error 12175) |
| Camba Bavaria | https://www.camba-bavaria.de/blog-feed.xml | HTTP 404 |
| Charles Stricklin's Personal Blog | https://charlesstricklin.com/feed/ | HTTP 404 |
| Chillhop Music - Your Daily Chilled Vibes | https://www.reddit.com/r/chillhop/.rss | HTTP 429 |
| Chris Biscardi's Digital Garden | https://www.christopherbiscardi.com/rss.xml | HTTP 404 |
| Chris Wallace | https://chriswallace.net/feed/ | WinHttpSendRequest failed (error 12007) |
| Chrome Extensions Enthusiasts | https://www.reddit.com/r/chrome_extensions/.rss | HTTP 429 |
| Chronisch Fabelhaft | http://chronisch-fabelhaft.de/feed/ | HTTP 500 |
| Codrops | https://tympanus.net/codrops/feed/ | HTTP 403 |
| Cold Spring - Bandcamp Band | http://192.168.26:9004/?action=display&band=coldspring&bridge=BandcampBridge&context=By+band&format=Mrss&limit=5&type=changes | WinHttpSendRequest failed (error 12007) |
| College Music Records | https://collegemusic.co.uk/feed/ | WinHttpSendRequest failed (error 12175) |
| Comments for Acid Jazz Records | https://www.acidjazz.co.uk/comments/feed/ | HTTP 404 |
| Comments on: Blog | https://www.kadencewp.com/blog/feed/ | HTTP 410 |
| Commits for tt-rss.git | https://tt-rss.org/feeds/tt-rss.xml | HTTP 404 |
| critical mass berlin | http://criticalmass-berlin.org/feed/ | HTTP 404 |
| CyclingClaude | https://cycling.claude.de/feed/ | WinHttpSendRequest failed (error 12175) |
| Dark Ambient | https://www.reddit.com/r/DarkAmbient/.rss | HTTP 429 |
| Darkwave Music | https://www.reddit.com/r/darkwave/.rss | HTTP 429 |
| Daughter \| Official Website | https://ohdaughter.com/feed/ | HTTP 404 |
| DAVID TENNANT UPDATES | http://www.david-tennant.co.uk/feeds/posts/default?alt=rss | HTTP 404 |
| DeskSituation - Curated showcase of the best desk setups and home offices | https://blog.desksituation.com/rss/ | WinHttpSendRequest failed (error 12007) |
| Die Brotschafterin | https://brotschafterin.com/feed/atom/ | HTTP 403 |
| DIFFUS NEWS – Musik & Popkultur | https://diffus.podigee.io/feed/mp3 | HTTP 404 |
| Digma | https://digma.ai/feed/ | HTTP 404 |
| dnlytras.com RSS | https://dnlytras.com/rss.xml | HTTP 404 |
| DonationCoder.com Forum | https://www.donationcoder.com/forum/index.php?action=.xml;limit=10;sa=blogs;type=rss2 | HTTP 403 |
| dotdev | https://dotdev.co/feed/ | HTTP 404 |
| ECF | https://www.ecf.com/rss.xml | HTTP 404 |
| Electronic Body Music | https://www.reddit.com/r/EBM/.rss | HTTP 429 |
| Electronic Music | https://www.reddit.com/r/Electronic/.rss | HTTP 429 |
| eleventy | https://www.reddit.com/r/eleventy/.rss | HTTP 429 |
| F-LOG-GE | http://grochtdreis.de/weblog/feed/ | HTTP 404 |
| Falschparkende | https://www.reddit.com/r/Falschparker/.rss | HTTP 429 |
| Faradies Bielefeld | http://blogging.faradies-bielefeld.de/feeds/posts/default | WinHttpSendRequest failed (error 12007) |
| fastWP | https://fastwp.de/feed/ | HTTP 500 |
| fd : reddit.com | https://www.reddit.com/r/reddit.com/comments/index/fd/.rss | HTTP 429 |
| Fefes Blog | http://blog.fefe.de/rss.xml?html | WinHttpReceiveResponse failed (error 12030) |
| Flatties | https://www.reddit.com/r/Flatties.rss | HTTP 429 |
| For the identification of mysterious objects | https://www.reddit.com/r/whatisthisthing/.rss | HTTP 429 |
| fuck cars | https://www.reddit.com/r/fuckcars/.rss | HTTP 429 |
| GlückPress | https://glueckpress.com/feed/ | HTTP 410 |
| GoodTimes - News | https://goodtimes-magazin.de/blogs/goodtimes-blog.atom | HTTP 404 |
| Google Alert - solidjs | https://www.google.com/alerts/feeds/10163575288016237659/16716507667622340250 | HTTP 400 |
| Google Workspace Updates | https://gsuiteupdates.googleblog.com/feeds/posts/default | HTTP 302 |
| Heroes and Generals | https://heroesandgenerals.com/feed/ | WinHttpSendRequest failed (error 12175) |
| Hopfenhelden \| Das Biermagazin | https://www.hopfenhelden.de/feed/ | WinHttpSendRequest failed (error 12175) |
| Hydrogeit Verlag \| HZwei Blog & Magazin | https://hydrogeit.de/feed/ | HTTP 500 |
| Industrial Music | https://www.reddit.com/r/industrialmusic/.rss | HTTP 429 |
| KANAL30 Netlabel | http://netlabel.kanaltigapuluh.info/feed/ | WinHttpSendRequest failed (error 12007) |
| Kark Post | https://karkpost.com/feed/ | HTTP 404 |
| Kdenlive | https://kdenlive.org/en/feed/ | HTTP 404 |
| Knoldus Blogs | https://blog.knoldus.com/feed/ | WinHttpSendRequest failed (error 12007) |
| Kommentare zu: | https://www.schlager.de/startseite-2-2-2-2-2-2-2-2-2-2-2/feed/ | HTTP 404 |
| Kotzendes Einhorn | https://www.kotzendes-einhorn.de/blog/feed/ | WinHttpSendRequest failed (error 12007) |
| Kubuntu | https://kubuntu.org/feed/ | HTTP 404 |
| Lambda the Ultimate - Programming Languages Weblog | http://lambda-the-ultimate.org/rss.xml | WinHttpReceiveResponse failed (error 12002) |
| Latest from Louder Sound | https://www.loudersound.com/feeds/all | HTTP 301 |
| Latest from What To Watch | https://www.whattowatch.com/rss.xml | HTTP 301 |
| Laura Kalbag | https://laurakalbag.com/posts/index.xml | WinHttpSendRequest failed (error 12175) |
| Learn With Jason Episodes RSS Feed | https://www.learnwithjason.dev/episodes/rss.xml | HTTP 400 |
| Like Geeks | https://likegeeks.com/feed/ | HTTP 404 |
| Linux – Like Geeks | https://likegeeks.com/linux/feed/ | HTTP 404 |
| Listen To This | https://www.reddit.com/r/listentothis/.rss | HTTP 429 |
| lokalo24.de - Kassel | https://www.lokalo24.de/lokales/kassel/rssfeed.rdf | HTTP 404 |
| Mario Peshev | https://devwp.eu/feed/ | WinHttpSendRequest failed (error 12029) |
| Matt Blodgett | https://www.mattblodgett.com/feeds/posts/default?alt=rss | HTTP 302 |
| MEDevel.com \| Open-source Apps for Healthcare and Enterprise | https://medevel.com/rss/ | HTTP 400 |
| Mediasteak | https://www.mediasteak.com/feed/ | WinHttpSendRequest failed (error 12007) |
| Meet Franz - Medium | https://blog.meetfranz.com/feed | WinHttpSendRequest failed (error 12007) |
| Mikka liest das Leben | https://wordpress.mikkaliest.de/feed/ | WinHttpSendRequest failed (error 12007) |
| Minimal Wave Releases | https://minimalwave.com/syndication/rss2-new-releases | HTTP 403 |
| Minimal Wave Releases | https://www.minimalwave.com/syndication/rss2-new-releases | HTTP 403 |
| minimalelectronic | https://www.reddit.com/r/coldwave/.rss | HTTP 429 |
| Multiple Sclerosis research by Gregory MS by Bruno Amaral | https://gregory-ms.com/index.xml | HTTP 403 |
| Mycroft | https://community.openconversational.ai/feed/ | HTTP 404 |
| NathanLowell.com | https://nathanlowell.com/feed/ | HTTP 403 |
| Netlabels | https://www.reddit.com/r/netlabels/.rss | HTTP 429 |
| news | https://www.group.one/en/news.xml | HTTP 404 |
| News Photo – Fotojournalismus | https://news-photo.de/feed/ | WinHttpSendRequest failed (error 12175) |
| Nihon Ska Dansu | http://nihonskadansu.com/?feed=rss2 | WinHttpSendRequest failed (error 12007) |
| Onextrapixel | https://onextrapixel.com/feed/ | WinHttpSendRequest failed (error 12175) |
| OpenReplay Blog - Resources for Frontend Developers | https://blog.openreplay.com/rss.xml | HTTP 404 |
| overview for livever74 | https://www.reddit.com/user/livever74/.rss | HTTP 404 |
| phpquickfix - get your fix now! | http://phpquickfix.me/feed | WinHttpSendRequest failed (error 12007) |
| pixolin | https://pixolin.de/feed/ | WinHttpSendRequest failed (error 12007) |
| Planet MySQL | https://planet.mysql.com/rss20.xml | HTTP 403 |
| Professional WordPress Developers and Designers | https://www.reddit.com/r/ProWordPress/.rss | HTTP 429 |
| ProgrammableWeb.com - Feed | http://feeds.feedburner.com/ProgrammableWeb | HTTP 530 |
| Python | https://www.reddit.com/r/Python/.rss | HTTP 429 |
| Python – Like Geeks | https://likegeeks.com/python/feed/ | HTTP 404 |
| QuestDB Blog | https://questdb.com/blog/rss.xml | HTTP 404 |
| r/ChromeApps - Chrome Extension and App Development Discussion | https://www.reddit.com/r/chromeapps.rss | HTTP 429 |
| r/PixelArt | https://www.reddit.com/r/PixelArt/.rss | HTTP 429 |
| rad[irr]wege | http://www.radirrwege.de/feed/ | WinHttpSendRequest failed (error 12007) |
| RARE CULT CINEMA | https://rarecultcinema.com/rss | HTTP 404 |
| Reactive Extensions for Javascript | https://www.reddit.com/r/rxjs/.rss | HTTP 429 |
| Retrospace | https://www.retrospace.org/feeds/posts/default | HTTP 302 |
| Riders – UNU Cycling | https://www.unucycling.com/category/riders/feed/ | WinHttpSendRequest failed (error 12007) |
| Rock Hard News | https://www.rockhard.de/news/rss.xml | HTTP 404 |
| Royal Society: Royal Society Open Science: Table of Contents | https://royalsocietypublishing.org/action/showFeed?feed=rss&jc=rsos&type=etoc | HTTP 403 |
| RSS - Really Simple Syndication | https://www.reddit.com/r/rss/.rss | HTTP 429 |
| RudeMaker | https://rudemaker.com/feed/ | WinHttpSendRequest failed (error 12175) |
| Rundradeln | https://rundradeln.de/feed/ | WinHttpSendRequest failed (error 12007) |
| Scott Taylor | https://scotty-t.com/feed/ | HTTP 404 |
| Self-Hosted Alternatives to Popular Services | https://www.reddit.com/r/selfhosted/.rss | HTTP 429 |
| Selfhosted Heaven | https://selfhostedheaven.com/feed.xml | HTTP 404 |
| Ska | https://www.reddit.com/r/Ska/.rss | HTTP 429 |
| Ska - GetRockMusic | https://getrockmusic.net/ska/rss.xml | HTTP 403 |
| ska – BrooklynVegan | https://www.brooklynvegan.com/tags/ska/feed/ | HTTP 403 |
| Skablog.de: Ska, Rocksteady, Reggae - Medium | https://skablog.de/feed | WinHttpSendRequest failed (error 12002) |
| Skyler Lemay Blog RSS Feed | https://www.skylerlemay.com/feed.xml | HTTP 404 |
| SmashingApps.com | https://www.smashingapps.com/feed/ | HTTP 403 |
| Solar Clipper Diary | https://solarclipper.com/feed/ | HTTP 500 |
| Solid.js - The Deceptively Simple User Interface Library | https://www.reddit.com/r/solidjs/.rss | HTTP 429 |
| sonicsuirrel.net - Latest Releases | http://sonicsquirrel.net/atom/release | HTTP 504 |
| SoulTracks | https://soultracks.com/feed/ | WinHttpSendRequest failed (error 12175) |
| Soup.io | https://www.soup.io/feed | WinHttpSendRequest failed (error 12007) |
| Spotify | https://www.reddit.com/r/spotify/.rss | HTTP 429 |
| Stable Diffusion Uncensored | https://www.reddit.com/r/sdnsfw/.rss | HTTP 429 |
| Standardlösung RSS-Newsfeed | https://www.lebensmittelwarnung.de/DE/Aktuelles/RSSNewsfeed/Functions/rssnewsfeed.xml | HTTP 404 |
| Streetfilms | https://www.streetfilms.org/feed/ | HTTP 404 |
| Streifis Bücherkiste | https://streifisbuecherkiste.wordpress.com/feed/ | HTTP 301 |
| Stuffs.dev | https://www.stuffs.dev/index.xml | WinHttpSendRequest failed (error 12007) |
| Sultry Redheads | https://sultry-redheads.tumblr.com/rss | HTTP 404 |
| Surf the New Retro Wave and live the 80's dream! | https://www.reddit.com/r/newretrowave/.rss | HTTP 429 |
| surma.dev | https://dassur.ma/index.xml | WinHttpSendRequest failed (error 12029) |
| Svelte the JavaScript Non-Framework | https://www.reddit.com/r/sveltejs/.rss | HTTP 429 |
| Syde | https://syde.com/feed/ | WinHttpSendRequest failed (error 12175) |
| Synth Wave | https://www.reddit.com/r/synthwave/.rss | HTTP 429 |
| Tabnine | https://www.tabnine.com/feed/ | HTTP 502 |
| The Bike Comes First | http://www.thebikecomesfirst.com/feed/ | WinHttpSendRequest failed (error 12007) |
| The Keyword Deutschland | https://germany.googleblog.com/feeds/posts/default | HTTP 302 |
| The Metal Observer | http://www.metal-observer.com/3.o/feed/ | WinHttpSendRequest failed (error 12007) |
| The Mighty Mighty BossToneS | http://www.bosstonesmusic.com/feed/ | HTTP 403 |
| The Music Man | https://www.themusicman.uk/feed/ | HTTP 500 |
| The Oracle MySQL Blog | https://blogs.oracle.com/mysql/rss.xml | HTTP 403 |
| The TechSmith Blog | https://www.techsmith.de/blog/feed/ | HTTP 403 |
| This Dot Labs RSS feed | https://www.thisdot.co/rss.xml | HTTP 404 |
| Tiny Tiny RSS: Community - Latest topics | https://community.tt-rss.org/latest.rss | HTTP 522 |
| Today I Learned (TIL) | https://www.reddit.com/r/todayilearned/.rss | HTTP 429 |
| Toms Touché | http://192.168.0.26:8282/rssbridge/?action=display&bridge=TomsToucheBridge&format=Mrss | WinHttpSendRequest failed (error 12029) |
| Top News: US & International Top News Stories Today \| AP News | https://rsshub.app/apnews/topics/apf-topnews | HTTP 403 |
| Torry's Delphi Pages News: Code Samples | http://www.torry.net/samples.rss | HTTP 301 |
| Torry's Delphi Pages News: Components | http://www.torry.net/vcl.rss | HTTP 301 |
| Transportation – Science & Space | https://science.time.com/category/transportation/feed/ | WinHttpSendRequest failed (error 12175) |
| trip-hop | https://www.reddit.com/r/triphop/.rss | HTTP 429 |
| TVMovie | https://www.tvmovie.de/rss.xml | HTTP 404 |
| Ubuntu blog | https://ubuntu.com/blog/feed | WinHttpSendRequest failed (error 12002) |
| Untitled RSS Feed | https://javascriptjeep.com/rss | WinHttpSendRequest failed (error 12007) |
| USS Defender | https://uss-defender.com/feed/ | WinHttpSendRequest failed (error 12007) |
| Viertausendhertz – Das Podcastlabel \| Podcastproduktion | https://viertausendhertz.de/feed/ | HTTP 500 |
| Vintage Everyday | https://www.vintag.es/feeds/posts/default | HTTP 302 |
| VS Code Can Do That?!? | https://vscodecandothat.com/feed.xml | WinHttpSendRequest failed (error 12175) |
| Vue.js Feed | https://vuejsfeed.com/feed | HTTP 500 |
| Vue.js News | https://www.getrevue.co/profile/vuenewsletter?format=rss | WinHttpSendRequest failed (error 12007) |
| Web Code Flow | https://webcodeflow.com/feed/ | WinHttpSendRequest failed (error 12007) |
| Web Designer Depot | https://www.webdesignerdepot.com/feed.rss | HTTP 404 |
| Webkrauts - für mehr Qualität im Web | https://webkrauts.de/feed | HTTP 404 |
| WerdsWords | http://werdswords.com/feed/ | HTTP 404 |
| Women with Hair in all Places | https://www.reddit.com/r/hairywomenaresexy/.rss | HTTP 429 |
| WordPress | https://www.reddit.com/r/Wordpress/.rss | HTTP 429 |
| Wordpress – www.fubarblog.de | https://www.websitewerker.de/category/wordpress/feed/ | HTTP 404 |
| WPDE.org Forum | https://forum.wpde.org/forums/-/index.rss | HTTP 404 |
| Writing - rachelbythebay | http://rachelbythebay.com/w/atom.xml | WinHttpSendRequest failed (error 12002) |
| WWW Snooker | https://node2.feed43.com/3646500336171735.xml | WinHttpSendRequest failed (error 12007) |
| Zocada | https://zocada.com/feed/ | HTTP 404 |
| Zugreiseblog | https://www.zugreiseblog.de/feed/ | HTTP 302 |
| 東京画 | http://tokyo-ga.org/atom.xml | WinHttpReceiveResponse failed (error 12152) |

